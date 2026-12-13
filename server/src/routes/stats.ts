import type { Env } from '../types';
import { sha256 } from '../lib/crypto';

/**
 * 한지붕 메모 사용 기록 → 리포트 사이트(report.ohsangplay.com, osp-report 저장소 report-api)가 본다.
 * 리포트 서버가 서비스 바인딩으로 https://memo/api/stats?days= 를 부른다 (Authorization: Bearer MEMO_STATS_KEY).
 *
 * 모양은 리포트 사이트 공통(오늘도 당구와 같음):
 *   counts:  [{ day, ev, plat, ver, mode, game, k, n }]  날짜(한국 시간)별 횟수
 *   devices: [{ day, plat, ver, n }]                     날짜별 쓴 기기 수
 * 메모 내용·제목·닉네임은 내보내지 않는다. 숫자만.
 *
 * 앱이 따로 보내는 기록은 없다. 서버에 이미 있는 만든 날짜로 센다 (그래서 출시 때부터 거슬러 볼 수 있다).
 * 단, 지운 지 30일 지나 완전히 지워진 메모집·메모는 빠진다. 리포트 서버가 매일 백업해 두므로 그 뒤로는 남는다.
 *   open       그날 메모 앱·웹을 쓴 기기 (기기당 하루 1번, memo_active)  plat: ios / android / app(알림 꺼서 모름) / web
 *   user_new   처음 메모집에 들어온 기기 (만들기·참여 요청 중 첫 날)
 *   nb_new     새 메모집
 *   join_req   참여 요청,  join_ok  참여 승인
 *   game_start 새 메모 (k: text / checklist)
 *   game_end   메모 고침 (저장된 버전, 첫 버전 빼고)
 *   item_new   체크 항목 추가,  stroke  손글씨 선,  memo_del  휴지통으로
 * totals: 지금 이 순간 숫자 (메모집·사용자·메모 수, 인원별 메모집 등)
 */

const DAY_MS = 86_400_000;
/** 한국 시간 날짜 (YYYY-MM-DD) */
const kstDay = (ms: number) => new Date(ms + 9 * 3600_000).toISOString().slice(0, 10);
/** ISO(UTC) 시각 칸 → 한국 시간 날짜 SQL */
const KST = (col: string) => `date(datetime(${col}, '+9 hours'))`;

type Count = { day: string; ev: string; plat: string; ver: string; mode: string; game: string; k: string; n: number };

async function keyOk(request: Request, want: string | undefined): Promise<boolean> {
  if (!want) return false;
  const header = request.headers.get('Authorization') ?? '';
  const got = header.startsWith('Bearer ') ? header.slice(7).trim() : '';
  // 길이·내용 비교를 해시끼리 (시간 차로 비밀번호를 알아내지 못하게)
  return (await sha256(`stats:${got}`)) === (await sha256(`stats:${want}`));
}

export async function memoStats(request: Request, env: Env): Promise<Response> {
  const json = (body: unknown, status = 200) =>
    new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' } });
  if (!(await keyOk(request, env.MEMO_STATS_KEY))) return json({ error: 'unauthorized' }, 401);

  const url = new URL(request.url);
  const days = Math.min(400, Math.max(1, Number(url.searchParams.get('days')) || 14));
  const nowMs = Date.now();
  const to = kstDay(nowMs);
  const from = kstDay(nowMs - (days - 1) * DAY_MS);
  // 시각 칸 비교용 (한국 시간 from 0시 = UTC 전날 15시)
  const fromIso = new Date(Date.parse(`${from}T00:00:00Z`) - 9 * 3600_000).toISOString();
  const db = env.DB;

  const memoSpaces = "SELECT id FROM ledgers WHERE kind = 'memo'";
  const platSql = `CASE WHEN a.web = 1 THEN 'web'
    ELSE COALESCE((SELECT p.platform FROM push_tokens p WHERE p.device_id = a.device_id ORDER BY p.updated_at DESC LIMIT 1), 'app') END`;

  // 날짜별 횟수: [ev, SQL(day, k, n)]
  const daily: [string, string][] = [
    ['nb_new', `SELECT ${KST('created_at')} AS day, '' AS k, COUNT(*) AS n FROM ledgers
      WHERE kind = 'memo' AND created_at >= ?1 GROUP BY day`],
    ['user_new', `SELECT ${KST('first')} AS day, '' AS k, COUNT(*) AS n FROM (
        SELECT m.device_id, MIN(m.requested_at) AS first FROM ledger_members m
        WHERE m.ledger_id IN (${memoSpaces}) GROUP BY m.device_id
      ) WHERE first >= ?1 GROUP BY day`],
    ['join_req', `SELECT ${KST('m.requested_at')} AS day, '' AS k, COUNT(*) AS n FROM ledger_members m
      JOIN ledgers l ON l.id = m.ledger_id AND l.kind = 'memo'
      WHERE m.requested_at <> l.created_at AND m.requested_at >= ?1 GROUP BY day`],
    ['join_ok', `SELECT ${KST('created_at')} AS day, '' AS k, COUNT(*) AS n FROM ledger_events
      WHERE type = 'approve' AND ledger_id IN (${memoSpaces}) AND created_at >= ?1 GROUP BY day`],
    ['game_start', `SELECT ${KST('created_at')} AS day, kind AS k, COUNT(*) AS n FROM memos
      WHERE created_at >= ?1 GROUP BY day, kind`],
    ['game_end', `SELECT ${KST('created_at')} AS day, '' AS k, COUNT(*) AS n FROM memo_revisions
      WHERE version > 1 AND created_at >= ?1 GROUP BY day`],
    ['item_new', `SELECT ${KST('created_at')} AS day, '' AS k, COUNT(*) AS n FROM memo_items
      WHERE created_at >= ?1 GROUP BY day`],
    ['stroke', `SELECT ${KST('created_at')} AS day, '' AS k, COUNT(*) AS n FROM memo_strokes
      WHERE created_at >= ?1 GROUP BY day`],
    ['memo_del', `SELECT ${KST('deleted_at')} AS day, '' AS k, COUNT(*) AS n FROM memos
      WHERE deleted_at IS NOT NULL AND deleted_at >= ?1 GROUP BY day`],
  ];

  const alive = "SELECT id FROM ledgers WHERE kind = 'memo' AND deleted_at IS NULL";
  const statements = [
    ...daily.map(([, sql]) => db.prepare(sql).bind(fromIso)),
    // 쓴 기기 (날짜·플랫폼별)
    db.prepare(`SELECT day, plat, COUNT(*) AS n FROM (SELECT a.day, ${platSql} AS plat FROM memo_active a WHERE a.day >= ?1)
      GROUP BY day, plat`).bind(from),
    // 지금 숫자
    db.prepare(`SELECT
        (SELECT COUNT(*) FROM ledgers WHERE kind = 'memo' AND deleted_at IS NULL) AS notebooks,
        (SELECT COUNT(DISTINCT device_id) FROM ledger_members WHERE status = 'approved' AND ledger_id IN (${alive})) AS users,
        (SELECT COUNT(*) FROM ledger_members WHERE status = 'approved' AND ledger_id IN (${alive})) AS members,
        (SELECT COUNT(*) FROM ledger_members WHERE status = 'pending' AND ledger_id IN (${alive})) AS pending,
        (SELECT COUNT(*) FROM memos WHERE deleted_at IS NULL AND ledger_id IN (${alive})) AS memos,
        (SELECT COUNT(*) FROM memos WHERE deleted_at IS NULL AND kind = 'checklist' AND ledger_id IN (${alive})) AS checklists,
        (SELECT COUNT(*) FROM memos WHERE deleted_at IS NOT NULL AND ledger_id IN (${alive})) AS trashed,
        (SELECT COUNT(*) FROM memo_items WHERE deleted_at IS NULL) AS items,
        (SELECT COUNT(*) FROM memo_strokes WHERE deleted_at IS NULL) AS strokes,
        (SELECT COUNT(DISTINCT device_id) FROM memo_active WHERE day >= ?1) AS active7,
        (SELECT COUNT(DISTINCT device_id) FROM memo_active WHERE day >= ?2) AS active30,
        (SELECT COUNT(DISTINCT device_id) FROM memo_active WHERE web = 1 AND day >= ?2) AS web30,
        (SELECT MIN(day) FROM memo_active) AS active_since`).bind(kstDay(nowMs - 6 * DAY_MS), kstDay(nowMs - 29 * DAY_MS)),
    // 인원별 메모집 (승인된 멤버 수)
    db.prepare(`SELECT CASE WHEN n >= 5 THEN '5+' ELSE CAST(n AS TEXT) END AS k, COUNT(*) AS n FROM (
        SELECT l.id, (SELECT COUNT(*) FROM ledger_members m WHERE m.ledger_id = l.id AND m.status = 'approved') AS n
        FROM ledgers l WHERE l.kind = 'memo' AND l.deleted_at IS NULL) GROUP BY k`),
    // 메모 수별 메모집
    db.prepare(`SELECT CASE WHEN n = 0 THEN '0' WHEN n <= 5 THEN '1-5' WHEN n <= 20 THEN '6-20' WHEN n <= 50 THEN '21-50' ELSE '51+' END AS k,
        COUNT(*) AS n FROM (
        SELECT l.id, (SELECT COUNT(*) FROM memos m WHERE m.ledger_id = l.id AND m.deleted_at IS NULL) AS n
        FROM ledgers l WHERE l.kind = 'memo' AND l.deleted_at IS NULL) GROUP BY k`),
    // 사용자 한 명이 든 메모집 수
    db.prepare(`SELECT CASE WHEN n >= 4 THEN '4+' ELSE CAST(n AS TEXT) END AS k, COUNT(*) AS n FROM (
        SELECT device_id, COUNT(*) AS n FROM ledger_members WHERE status = 'approved' AND ledger_id IN (${alive})
        GROUP BY device_id) GROUP BY k`),
  ];
  const results = await db.batch(statements);

  const counts: Count[] = [];
  const row = (day: string, ev: string, k: string, n: number, plat = ''): Count => ({ day, ev, plat, ver: '', mode: '', game: '', k, n });
  daily.forEach(([ev], i) => {
    for (const r of results[i].results as { day: string; k: string; n: number }[]) {
      if (r.day >= from && r.day <= to) counts.push(row(r.day, ev, r.k ?? '', r.n));
    }
  });
  const active = results[daily.length].results as { day: string; plat: string; n: number }[];
  const devices = active.map((r) => ({ day: r.day, plat: r.plat, ver: '', n: r.n }));
  // 실행 대신: 그날 쓴 기기 수 (기기당 하루 한 번)
  for (const r of active) counts.push(row(r.day, 'open', '', r.n, r.plat));

  const totals = results[daily.length + 1].results[0] as Record<string, number | string | null>;
  const dist = (i: number) =>
    Object.fromEntries((results[daily.length + i].results as { k: string; n: number }[]).map((r) => [r.k, r.n]));

  return json({
    app: 'memo',
    from,
    to,
    counts,
    devices,
    totals: {
      ...totals,
      by_members: dist(2),
      by_memos: dist(3),
      notebooks_per_user: dist(4),
      at: new Date(nowMs).toISOString(),
    },
  });
}

/**
 * 한지붕 가계부 사용 기록 (메모와 같은 모양). 리포트 서버가 https://budget/api/stats?days= 를 부른다 (Bearer BUDGET_STATS_KEY).
 * 밖에서는 api.ohsangplay.com/onehouse/budget/stats. 금액·메모·가계부 이름·닉네임은 내보내지 않는다. 숫자만.
 *   open       그날 가계부 앱·웹을 쓴 기기 (budget_active)  plat: ios / android / app(알림 꺼서 모름) / web
 *   user_new   처음 가계부에 들어온 기기,  lg_new  새 가계부
 *   join_req   참여 요청,  join_ok  참여 승인
 *   txn_new    새 내역 (k: expense / income / auto = 고정·할부가 자동으로 만든 것)
 *   txn_del    내역 지움
 *   rule_new   고정·할부 등록 (k: fixed / installment)
 *   pc_login   폰 계정으로 PC 웹 로그인 (k: qr / code)
 */
export async function budgetStats(request: Request, env: Env): Promise<Response> {
  const json = (body: unknown, status = 200) =>
    new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' } });
  if (!(await keyOk(request, env.BUDGET_STATS_KEY))) return json({ error: 'unauthorized' }, 401);

  const url = new URL(request.url);
  const days = Math.min(400, Math.max(1, Number(url.searchParams.get('days')) || 14));
  const nowMs = Date.now();
  const to = kstDay(nowMs);
  const from = kstDay(nowMs - (days - 1) * DAY_MS);
  const fromIso = new Date(Date.parse(`${from}T00:00:00Z`) - 9 * 3600_000).toISOString();
  const thisMonth = to.slice(0, 7);
  const db = env.DB;

  const spaces = "SELECT id FROM ledgers WHERE kind = 'budget'";
  const users = `SELECT device_id FROM ledger_members WHERE ledger_id IN (${spaces})`;
  const platSql = `CASE WHEN a.web = 1 THEN 'web'
    ELSE COALESCE((SELECT p.platform FROM push_tokens p WHERE p.device_id = a.device_id ORDER BY p.updated_at DESC LIMIT 1), 'app') END`;

  const daily: [string, string][] = [
    ['lg_new', `SELECT ${KST('created_at')} AS day, '' AS k, COUNT(*) AS n FROM ledgers
      WHERE kind = 'budget' AND created_at >= ?1 GROUP BY day`],
    ['user_new', `SELECT ${KST('first')} AS day, '' AS k, COUNT(*) AS n FROM (
        SELECT m.device_id, MIN(m.requested_at) AS first FROM ledger_members m
        WHERE m.ledger_id IN (${spaces}) GROUP BY m.device_id
      ) WHERE first >= ?1 GROUP BY day`],
    ['join_req', `SELECT ${KST('m.requested_at')} AS day, '' AS k, COUNT(*) AS n FROM ledger_members m
      JOIN ledgers l ON l.id = m.ledger_id AND l.kind = 'budget'
      WHERE m.requested_at <> l.created_at AND m.requested_at >= ?1 GROUP BY day`],
    ['join_ok', `SELECT ${KST('created_at')} AS day, '' AS k, COUNT(*) AS n FROM ledger_events
      WHERE type = 'approve' AND ledger_id IN (${spaces}) AND created_at >= ?1 GROUP BY day`],
    ['txn_new', `SELECT ${KST('created_at')} AS day, CASE WHEN rule_id IS NOT NULL THEN 'auto' ELSE type END AS k, COUNT(*) AS n
      FROM transactions WHERE created_at >= ?1 GROUP BY day, k`],
    ['txn_del', `SELECT ${KST('deleted_at')} AS day, '' AS k, COUNT(*) AS n FROM transactions
      WHERE deleted_at IS NOT NULL AND deleted_at >= ?1 GROUP BY day`],
    ['rule_new', `SELECT ${KST('created_at')} AS day, kind AS k, COUNT(*) AS n FROM recurring_rules
      WHERE created_at >= ?1 GROUP BY day, kind`],
    ['pc_login', `SELECT ${KST('created_at')} AS day, kind AS k, COUNT(*) AS n FROM web_login_requests
      WHERE status = 'done' AND created_at >= ?1 AND phone_device_id IN (${users}) GROUP BY day, kind`],
  ];

  const alive = "SELECT id FROM ledgers WHERE kind = 'budget' AND deleted_at IS NULL";
  const statements = [
    ...daily.map(([, sql]) => db.prepare(sql).bind(fromIso)),
    db.prepare(`SELECT day, plat, COUNT(*) AS n FROM (SELECT a.day, ${platSql} AS plat FROM budget_active a WHERE a.day >= ?1)
      GROUP BY day, plat`).bind(from),
    db.prepare(`SELECT
        (SELECT COUNT(*) FROM ledgers WHERE kind = 'budget' AND deleted_at IS NULL) AS ledgers,
        (SELECT COUNT(DISTINCT device_id) FROM ledger_members WHERE status = 'approved' AND ledger_id IN (${alive})) AS users,
        (SELECT COUNT(*) FROM ledger_members WHERE status = 'approved' AND ledger_id IN (${alive})) AS members,
        (SELECT COUNT(*) FROM ledger_members WHERE status = 'pending' AND ledger_id IN (${alive})) AS pending,
        (SELECT COUNT(*) FROM transactions WHERE deleted_at IS NULL AND ledger_id IN (${alive})) AS txns,
        (SELECT COUNT(*) FROM transactions WHERE deleted_at IS NULL AND substr(spent_at, 1, 7) = ?3 AND ledger_id IN (${alive})) AS txns_month,
        (SELECT COUNT(*) FROM recurring_rules WHERE deleted_at IS NULL AND kind = 'fixed' AND ledger_id IN (${alive})) AS rules_fixed,
        (SELECT COUNT(*) FROM recurring_rules WHERE deleted_at IS NULL AND kind = 'installment' AND ledger_id IN (${alive})) AS rules_installment,
        (SELECT COUNT(DISTINCT device_id) FROM push_tokens WHERE device_id IN (${users})) AS push_users,
        (SELECT COUNT(*) FROM ledger_members WHERE status = 'approved' AND notify_records = 1 AND ledger_id IN (${alive})) AS record_alerts_on,
        (SELECT COUNT(*) FROM devices WHERE parent_device_id IN (${users})) AS pc_logins,
        (SELECT COUNT(DISTINCT device_id) FROM budget_active WHERE day >= ?1) AS active7,
        (SELECT COUNT(DISTINCT device_id) FROM budget_active WHERE day >= ?2) AS active30,
        (SELECT COUNT(DISTINCT device_id) FROM budget_active WHERE web = 1 AND day >= ?2) AS web30,
        (SELECT MIN(day) FROM budget_active) AS active_since`).bind(kstDay(nowMs - 6 * DAY_MS), kstDay(nowMs - 29 * DAY_MS), thisMonth),
    // 인원별 가계부
    db.prepare(`SELECT CASE WHEN n >= 5 THEN '5+' ELSE CAST(n AS TEXT) END AS k, COUNT(*) AS n FROM (
        SELECT l.id, (SELECT COUNT(*) FROM ledger_members m WHERE m.ledger_id = l.id AND m.status = 'approved') AS n
        FROM ledgers l WHERE l.kind = 'budget' AND l.deleted_at IS NULL) GROUP BY k`),
    // 이번 달 내역 수별 가계부
    db.prepare(`SELECT CASE WHEN n = 0 THEN '0' WHEN n <= 10 THEN '1-10' WHEN n <= 30 THEN '11-30' WHEN n <= 100 THEN '31-100' ELSE '101+' END AS k,
        COUNT(*) AS n FROM (
        SELECT l.id, (SELECT COUNT(*) FROM transactions t WHERE t.ledger_id = l.id AND t.deleted_at IS NULL AND substr(t.spent_at, 1, 7) = ?1) AS n
        FROM ledgers l WHERE l.kind = 'budget' AND l.deleted_at IS NULL) GROUP BY k`).bind(thisMonth),
    // 사용자 한 명이 든 가계부 수
    db.prepare(`SELECT CASE WHEN n >= 4 THEN '4+' ELSE CAST(n AS TEXT) END AS k, COUNT(*) AS n FROM (
        SELECT device_id, COUNT(*) AS n FROM ledger_members WHERE status = 'approved' AND ledger_id IN (${alive})
        GROUP BY device_id) GROUP BY k`),
  ];
  const results = await db.batch(statements);

  const counts: Count[] = [];
  const row = (day: string, ev: string, k: string, n: number, plat = ''): Count => ({ day, ev, plat, ver: '', mode: '', game: '', k, n });
  daily.forEach(([ev], i) => {
    for (const r of results[i].results as { day: string; k: string; n: number }[]) {
      if (r.day >= from && r.day <= to) counts.push(row(r.day, ev, r.k ?? '', r.n));
    }
  });
  const active = results[daily.length].results as { day: string; plat: string; n: number }[];
  const devices = active.map((r) => ({ day: r.day, plat: r.plat, ver: '', n: r.n }));
  for (const r of active) counts.push(row(r.day, 'open', '', r.n, r.plat));

  const totals = results[daily.length + 1].results[0] as Record<string, number | string | null>;
  const dist = (i: number) =>
    Object.fromEntries((results[daily.length + i].results as { k: string; n: number }[]).map((r) => [r.k, r.n]));

  return json({
    app: 'budget',
    from,
    to,
    counts,
    devices,
    totals: {
      ...totals,
      by_members: dist(2),
      by_txns_month: dist(3),
      ledgers_per_user: dist(4),
      at: new Date(nowMs).toISOString(),
    },
  });
}
