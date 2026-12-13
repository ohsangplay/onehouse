import { getCookie } from 'hono/cookie';
import type { Context } from 'hono';
import { createMiddleware } from 'hono/factory';
import type { AppEnv, DeviceRow, LedgerRow, MemberRow, Role } from '../types';
import { sha256 } from '../lib/crypto';
import { appOf, fromApp } from '../lib/app';
import { ApiError, forbidden, notFound, now } from '../lib/http';
import { type KindConfig, at, obj } from '../kinds';

/** 폰 계정으로 로그인한 PC가 이 기간 동안 안 쓰이면 로그인이 풀린다 */
export const WEB_LOGIN_IDLE_DAYS = 30;

/** 웹 버전(한지붕 메모)의 기기 토큰 쿠키. 웹페이지 코드가 읽을 수 없게 httpOnly로 서버가 심는다 */
export const WEB_COOKIE = 'oh_memo_web';
/** 웹 요청 표시. 다른 사이트가 쿠키만 실어 보내는 요청(CSRF)은 이 머리글을 붙일 수 없어 막힌다 */
export const WEB_HEADER = 'x-onehouse-web';

/** 웹 쿠키로 온 기기 토큰 (웹 표시 머리글이 있을 때만) */
export function webToken(c: Context<AppEnv>): string {
  if (c.req.header(WEB_HEADER) !== '1') return '';
  return getCookie(c, WEB_COOKIE) ?? '';
}

/**
 * 앱·웹 요청이면 "오늘 이 기기가 그 앱을 썼다"를 한 줄 남긴다 (날짜별 사용자 수, src/routes/stats.ts).
 *   한지붕 메모: memo_active (api…/onehouse/memo, 웹 1h-memo…/api)
 *   한지붕 가계부: budget_active (api…/onehouse/budget, 웹 1h-budget…/api)
 */
function recordActive(c: Context<AppEnv>, deviceId: string) {
  if (!fromApp(c)) return;
  const table = appOf(c).kind === 'budget' ? 'budget_active' : 'memo_active';
  const day = new Date(Date.now() + 9 * 3600_000).toISOString().slice(0, 10);
  const web = c.req.header(WEB_HEADER) === '1' ? 1 : 0;
  c.executionCtx.waitUntil(
    c.env.DB.prepare(`INSERT OR IGNORE INTO ${table} (day, device_id, web) VALUES (?, ?, ?)`)
      .bind(day, deviceId, web)
      .run()
      .catch((err) => console.error(table, err)),
  );
}

/** Authorization: Bearer <기기 토큰> (앱) 또는 웹 쿠키 → c.var.device */
export const requireDevice = createMiddleware<AppEnv>(async (c, next) => {
  const header = c.req.header('Authorization') ?? '';
  const token = header.startsWith('Bearer ') ? header.slice(7).trim() : webToken(c);
  if (!token) throw new ApiError(401, 'no_token', '기기 토큰이 필요해요.');

  const device = await c.env.DB.prepare('SELECT * FROM devices WHERE token_hash = ?')
    .bind(await sha256(token))
    .first<DeviceRow>();
  // 다른 기기로 이전된 경우에도 여기로 온다 → 앱은 "다른 기기로 이전되었어요" 안내
  if (!device) throw new ApiError(401, 'invalid_token', '유효하지 않은 기기 토큰이에요.');

  c.executionCtx.waitUntil(
    c.env.DB.prepare('UPDATE devices SET last_seen_at = ? WHERE id = ?').bind(now(), device.id).run(),
  );
  c.set('self', device);

  // 폰 계정으로 로그인된 브라우저: 폰 계정으로 처리. 30일 넘게 안 쓰면 로그인이 풀린다
  if (device.parent_device_id) {
    const idle = Date.now() - Date.parse(device.last_seen_at);
    const parent = await c.env.DB.prepare('SELECT * FROM devices WHERE id = ?')
      .bind(device.parent_device_id)
      .first<DeviceRow>();
    if (!parent || idle > WEB_LOGIN_IDLE_DAYS * 24 * 60 * 60 * 1000) {
      await c.env.DB.prepare('UPDATE devices SET token_hash = ?, parent_device_id = NULL WHERE id = ?')
        .bind(await sha256(`expired:${crypto.randomUUID()}`), device.id)
        .run();
      throw new ApiError(401, 'web_login_expired', '오래 쓰지 않아 PC 로그인이 풀렸어요. 폰 앱으로 다시 로그인해 주세요.');
    }
    c.set('device', parent);
  } else {
    c.set('device', device);
  }
  // 사용 기록: 브라우저는 그 브라우저(웹)로 센다
  recordActive(c, device.id);
  await next();
});

/**
 * :ledgerId 공간(가계부·메모집)의 승인된 멤버만 통과. roles를 주면 해당 역할만 허용.
 * 다른 종류의 공간 ID로는 들어올 수 없다 (메모 API로 가계부를 열 수 없음).
 * → c.var.ledger, c.var.member
 */
export const requireMember = (kind: KindConfig, roles?: Role[]) =>
  createMiddleware<AppEnv>(async (c, next) => {
    const ledgerId = c.req.param('ledgerId');
    const missing = () => notFound('ledger_not_found', `${obj(kind)} 찾을 수 없어요.`);
    if (!ledgerId) throw missing();

    const ledger = await c.env.DB.prepare('SELECT * FROM ledgers WHERE id = ? AND kind = ? AND deleted_at IS NULL')
      .bind(ledgerId, kind.kind)
      .first<LedgerRow>();
    if (!ledger) throw missing();

    const member = await c.env.DB.prepare('SELECT * FROM ledger_members WHERE ledger_id = ? AND device_id = ?')
      .bind(ledgerId, c.var.device.id)
      .first<MemberRow>();
    if (!member || member.status !== 'approved') {
      throw forbidden('not_member', `이 ${at(kind)} 접근할 수 없어요.`);
    }
    if (roles && !roles.includes(member.role)) {
      throw forbidden('no_permission', '이 작업을 할 권한이 없어요.');
    }

    c.set('ledger', ledger);
    c.set('member', member);
    await next();
  });

export const MANAGERS: Role[] = ['owner', 'co_owner'];
export const OWNER: Role[] = ['owner'];
