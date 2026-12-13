import { Hono } from 'hono';
import { deleteCookie, setCookie } from 'hono/cookie';
import type { Context } from 'hono';
import type { AppEnv, DeviceRow, SpaceKind } from '../types';
import { newId, normalizeCode, randomCode, randomToken, sha256 } from '../lib/crypto';
import { ApiError, badRequest, conflict, notFound, now, readJson, reqStr } from '../lib/http';
import { rateLimit } from '../lib/rateLimit';
import { WEB_COOKIE, WEB_HEADER, WEB_LOGIN_IDLE_DAYS, requireDevice, webToken } from '../middleware/auth';
import { pushLater, sendPush } from '../lib/push';

const TRANSFER_CODE_MINUTES = 10;

/** 어느 앱의 요청인지: 가계부(api…/onehouse/budget, 1h-budget 웹) / 메모(그 밖) */
export const BUDGET_WEB_HOST = '1h-budget.ohsangplay.com';
function appOf(c: Context<AppEnv>): { kind: SpaceKind; name: string; noun: string; scheme: string } {
  const base = c.req.header('x-onehouse-base') ?? '';
  const host = new URL(c.req.url).hostname;
  return base.endsWith('/budget') || host === BUDGET_WEB_HOST
    ? { kind: 'budget', name: '한지붕 가계부', noun: '가계부', scheme: 'onehouse-budget' }
    : { kind: 'memo', name: '한지붕 메모', noun: '메모집', scheme: 'onehouse-memo' };
}

export const devices = new Hono<AppEnv>();

/** 최초 실행: 앱이 만든 설치 키로 기기 계정 생성 */
devices.post('/', async (c) => {
  const body = await readJson(c);
  const installKey = reqStr(body, 'install_key', { min: 32, max: 256 });
  const installKeyHash = await sha256(installKey);

  const existing = await c.env.DB.prepare('SELECT id FROM devices WHERE install_key_hash = ?')
    .bind(installKeyHash)
    .first();
  if (existing) throw conflict('device_exists', '이미 등록된 기기예요. /devices/restore 를 사용해 주세요.');

  const id = newId();
  const token = randomToken();
  const ts = now();
  await c.env.DB.prepare(
    'INSERT INTO devices (id, install_key_hash, token_hash, created_at, last_seen_at) VALUES (?, ?, ?, ?, ?)',
  )
    .bind(id, installKeyHash, await sha256(token), ts, ts)
    .run();

  return c.json({ device_id: id, token }, 201);
});

/** 같은 폰 재설치: Keychain/Block Store에 남아 있던 설치 키로 기존 계정에 다시 붙는다 */
devices.post('/restore', async (c) => {
  await rateLimit(c, 'restore', 20, 3600);
  const body = await readJson(c);
  const installKey = reqStr(body, 'install_key', { min: 32, max: 256 });

  const device = await c.env.DB.prepare('SELECT * FROM devices WHERE install_key_hash = ?')
    .bind(await sha256(installKey))
    .first<DeviceRow>();
  if (!device) throw notFound('device_not_found', '등록된 기기를 찾을 수 없어요.');

  const token = randomToken();
  await c.env.DB.prepare('UPDATE devices SET token_hash = ?, last_seen_at = ? WHERE id = ?')
    .bind(await sha256(token), now(), device.id)
    .run();

  return c.json({ device_id: device.id, token });
});

/** 이전 폰에서: 1회용 기기 이전 코드 발급 (10분) */
devices.post('/transfer-codes', requireDevice, async (c) => {
  const device = c.var.device;
  const code = randomCode(2);
  const expiresAt = new Date(Date.now() + TRANSFER_CODE_MINUTES * 60_000).toISOString();

  await c.env.DB.batch([
    // 아직 안 쓴 이전 코드는 하나만 유효하게
    c.env.DB.prepare('DELETE FROM device_transfer_codes WHERE device_id = ? AND used_at IS NULL').bind(device.id),
    c.env.DB.prepare(
      'INSERT INTO device_transfer_codes (id, device_id, code_hash, expires_at) VALUES (?, ?, ?, ?)',
    ).bind(newId(), device.id, await sha256(code), expiresAt),
  ]);

  return c.json({ code, expires_at: expiresAt }, 201);
});

/**
 * 새 폰에서: 이전 코드 + 새 폰의 설치 키 → 같은 기기 계정에 새 토큰.
 * 이전 폰 토큰은 즉시 무효가 되고, 모든 가계부·권한이 그대로 따라온다.
 */
devices.post('/transfer', async (c) => {
  await rateLimit(c, 'transfer', 10, 600);
  const body = await readJson(c);
  const code = normalizeCode(reqStr(body, 'code', { max: 20 }));
  const installKey = reqStr(body, 'install_key', { min: 32, max: 256 });

  const row = await c.env.DB.prepare(
    `SELECT * FROM device_transfer_codes
     WHERE code_hash = ? AND used_at IS NULL AND expires_at > ?`,
  )
    .bind(await sha256(code), now())
    .first<{ id: string; device_id: string }>();
  if (!row) throw notFound('invalid_transfer_code', '이전 코드가 맞지 않거나 만료됐어요.');

  const newInstallKeyHash = await sha256(installKey);
  const taken = await c.env.DB.prepare('SELECT id FROM devices WHERE install_key_hash = ? AND id != ?')
    .bind(newInstallKeyHash, row.device_id)
    .first<{ id: string }>();

  const token = randomToken();
  const ts = now();
  const stmts: D1PreparedStatement[] = [];
  if (taken) {
    // 새 폰에서 앱을 먼저 실행해 빈 기기 계정이 생긴 경우: 그 계정이 아무 가계부에도 없을 때만 정리
    const used = await c.env.DB.prepare('SELECT 1 FROM ledger_members WHERE device_id = ? LIMIT 1')
      .bind(taken.id)
      .first();
    if (used) throw conflict('device_in_use', '이 폰은 이미 다른 가계부를 쓰고 있어서 이전할 수 없어요.');
    stmts.push(c.env.DB.prepare('DELETE FROM device_transfer_codes WHERE device_id = ?').bind(taken.id));
    stmts.push(c.env.DB.prepare('DELETE FROM devices WHERE id = ?').bind(taken.id));
  }
  stmts.push(
    c.env.DB.prepare('UPDATE device_transfer_codes SET used_at = ? WHERE id = ?').bind(ts, row.id),
    c.env.DB.prepare(
      'UPDATE devices SET install_key_hash = ?, token_hash = ?, last_seen_at = ? WHERE id = ?',
    ).bind(newInstallKeyHash, await sha256(token), ts, row.device_id),
  );
  await c.env.DB.batch(stmts);

  return c.json({ device_id: row.device_id, token });
});

/** 푸시 알림 토큰 등록·갱신 (앱이 FCM 토큰을 받을 때마다) */
devices.put('/push-token', requireDevice, async (c) => {
  const body = await readJson(c);
  const token = reqStr(body, 'token', { min: 20, max: 4096 });
  const platform = body.platform === 'ios' ? 'ios' : body.platform === 'android' ? 'android' : null;
  if (!platform) throw badRequest('invalid_field', 'platform 값은 android 또는 ios여야 해요.');
  const db = c.env.DB;
  const deviceId = c.var.device.id;
  await db.batch([
    db.prepare(
      `INSERT INTO push_tokens (token, device_id, platform, updated_at) VALUES (?, ?, ?, ?)
       ON CONFLICT(token) DO UPDATE SET device_id = excluded.device_id, platform = excluded.platform, updated_at = excluded.updated_at`,
    ).bind(token, deviceId, platform, now()),
    // 한 기기에 오래된 토큰이 쌓이지 않게 최근 3개만 남긴다
    db.prepare(
      `DELETE FROM push_tokens WHERE device_id = ? AND token NOT IN
         (SELECT token FROM push_tokens WHERE device_id = ? ORDER BY updated_at DESC LIMIT 3)`,
    ).bind(deviceId, deviceId),
  ]);
  return c.json({ ok: true });
});

/** 알림 끄기·로그아웃 등: 토큰 지우기 */
devices.delete('/push-token', requireDevice, async (c) => {
  const body = await readJson(c);
  const token = reqStr(body, 'token', { max: 4096 });
  await c.env.DB.prepare('DELETE FROM push_tokens WHERE token = ? AND device_id = ?').bind(token, c.var.device.id).run();
  return c.json({ ok: true });
});

// ── 웹 버전 (한지붕 메모·가계부) ─────────────────────────────────
// 브라우저 하나 = 기기 계정 하나 = 메모집에서는 새 멤버 한 명 (폰과 따로, 초대코드 + 방장 승인으로 참여).
// 토큰은 응답 본문에 주지 않고 httpOnly 쿠키로만 심는다 (사파리가 7일 뒤 지우는 브라우저 저장소 대신,
// 웹페이지 코드가 읽을 수 없어 훔쳐 가기도 어렵다). 쿠키는 /onehouse/memo 아래에서만 오간다.

const WEB_COOKIE_DAYS = 400;

function cookiePath(c: Context<AppEnv>) {
  return c.req.header('x-onehouse-base') || '/';
}

function setWebCookie(c: Context<AppEnv>, token: string) {
  setCookie(c, WEB_COOKIE, token, {
    path: cookiePath(c),
    httpOnly: true,
    secure: true,
    sameSite: 'Lax',
    maxAge: WEB_COOKIE_DAYS * 24 * 60 * 60,
  });
}

function requireWebHeader(c: Context<AppEnv>) {
  if (c.req.header(WEB_HEADER) !== '1') throw badRequest('web_only', '웹 버전에서만 쓰는 주소예요.');
}

/** 웹을 열 때마다: 쿠키가 있으면 그 기기 계정을 이어 쓰고(쿠키 기한 연장), 없으면 새로 만든다 */
devices.post('/web-session', async (c) => {
  requireWebHeader(c);
  const token = webToken(c);
  if (token) {
    const device = await c.env.DB.prepare('SELECT * FROM devices WHERE token_hash = ?')
      .bind(await sha256(token))
      .first<DeviceRow>();
    const idle = device ? Date.now() - Date.parse(device.last_seen_at) : 0;
    const expired = device?.parent_device_id && idle > WEB_LOGIN_IDLE_DAYS * 24 * 60 * 60 * 1000;
    if (device && !expired) {
      await c.env.DB.prepare('UPDATE devices SET last_seen_at = ?, label = ? WHERE id = ?')
        .bind(now(), browserLabel(c), device.id)
        .run();
      setWebCookie(c, token);
      return c.json({ device_id: device.id, created: false, linked: !!device.parent_device_id });
    }
  }
  await rateLimit(c, 'web-session', 30, 3600);
  const id = newId();
  const fresh = randomToken();
  const ts = now();
  // 웹에는 설치 키가 없다 → 아무도 모르는 무작위 값 (설치 키로 되살리기 불가)
  await c.env.DB.prepare(
    'INSERT INTO devices (id, install_key_hash, token_hash, created_at, last_seen_at, label) VALUES (?, ?, ?, ?, ?, ?)',
  )
    .bind(id, await sha256(`web:${randomToken()}`), await sha256(fresh), ts, ts, browserLabel(c))
    .run();
  setWebCookie(c, fresh);
  return c.json({ device_id: id, created: true, linked: false }, 201);
});

/**
 * 이 브라우저 연결 끊기: 참여한 메모집(참여 요청 포함)에서 모두 나가고, 토큰을 무효로 하고, 쿠키를 지운다.
 * 방장인 메모집이 있으면 막는다 (방장을 넘기거나 메모집을 삭제한 뒤에).
 */
devices.post('/web-logout', requireDevice, async (c) => {
  requireWebHeader(c);
  const self = c.var.self;
  if (self.parent_device_id) {
    // 폰 계정으로 로그인한 PC: 로그아웃만 (메모집은 폰 계정 그대로)
    await unlinkBrowser(c.env.DB, self.id);
    deleteCookie(c, WEB_COOKIE, { path: cookiePath(c), secure: true });
    return c.json({ ok: true, logged_out: true });
  }
  const device = c.var.device;
  const { results: owned } = await c.env.DB.prepare(
    `SELECT l.name FROM ledger_members m JOIN ledgers l ON l.id = m.ledger_id
     WHERE m.device_id = ? AND m.role = 'owner' AND m.status = 'approved' AND l.deleted_at IS NULL`,
  )
    .bind(device.id)
    .all<{ name: string }>();
  if (owned.length > 0) {
    const names = owned.map((r) => `'${r.name}'`).join(', ');
    const noun = appOf(c).noun;
    throw new ApiError(
      409,
      'owner_cannot_disconnect',
      `${names} ${noun}의 방장이라 연결을 끊을 수 없어요. 방장을 넘기거나 ${noun}을(를) 삭제한 뒤 다시 시도해 주세요.`,
      { owned: owned.map((r) => r.name) },
    );
  }
  await c.env.DB.batch([
    c.env.DB.prepare(
      "UPDATE ledger_members SET status = 'left', role = 'member' WHERE device_id = ? AND status IN ('approved', 'pending')",
    ).bind(device.id),
    c.env.DB.prepare('DELETE FROM push_tokens WHERE device_id = ?').bind(device.id),
    c.env.DB.prepare('DELETE FROM device_transfer_codes WHERE device_id = ?').bind(device.id),
    // 토큰을 아무도 모르는 값으로 바꿔서 이 쿠키로는 다시 들어올 수 없게
    c.env.DB.prepare('UPDATE devices SET token_hash = ? WHERE id = ?').bind(await sha256(`gone:${randomToken()}`), device.id),
  ]);
  deleteCookie(c, WEB_COOKIE, { path: cookiePath(c), secure: true });
  return c.json({ ok: true });
});

// ── 폰 앱 계정으로 PC 로그인 (QR · 로그인 번호) ─────────────────
// 로그인된 브라우저는 parent_device_id = 폰 기기 → 서버는 그 브라우저 요청을 폰 계정으로 처리한다 (middleware/auth.ts).
// 요청은 3분 유효, 한 번만. 로그인 번호는 해시로만 저장하고 IP당 시도 횟수를 제한한다.

const LOGIN_TTL_MS = 3 * 60 * 1000;

function browserLabel(c: Context<AppEnv>): string {
  const ua = c.req.header('User-Agent') ?? '';
  const browser = /Edg\//.test(ua)
    ? 'Edge'
    : /Whale\//.test(ua)
      ? '웨일'
      : /SamsungBrowser\//.test(ua)
        ? '삼성 인터넷'
        : /Chrome\//.test(ua)
          ? 'Chrome'
          : /Firefox\//.test(ua)
            ? 'Firefox'
            : /Safari\//.test(ua)
              ? 'Safari'
              : '브라우저';
  const os = /Windows/.test(ua)
    ? 'Windows'
    : /iPad|Macintosh.*Mobile/.test(ua)
      ? 'iPad'
      : /Mac OS X|Macintosh/.test(ua)
        ? 'Mac'
        : /Android/.test(ua)
          ? 'Android'
          : /iPhone/.test(ua)
            ? 'iPhone'
            : /Linux|CrOS/.test(ua)
              ? 'Linux'
              : '';
  return os ? `${browser} · ${os}` : browser;
}

async function unlinkBrowser(db: D1Database, deviceId: string) {
  await db
    .prepare('UPDATE devices SET token_hash = ?, parent_device_id = NULL WHERE id = ?')
    .bind(await sha256(`logout:${randomToken()}`), deviceId)
    .run();
}

/** 폰(앱)에서 온 요청만: 웹이거나 이미 다른 폰에 로그인된 기기는 안 됨 */
function requirePhone(c: Context<AppEnv>) {
  if (c.req.header(WEB_HEADER) === '1' || c.var.self.parent_device_id) {
    throw badRequest('phone_only', '폰 앱에서만 할 수 있어요.');
  }
}

async function linkBrowser(c: Context<AppEnv>, webDeviceId: string, phone: DeviceRow) {
  if (webDeviceId === phone.id) throw badRequest('same_device', '같은 기기예요.');
  await c.env.DB.prepare('UPDATE devices SET parent_device_id = ?, last_seen_at = ? WHERE id = ?')
    .bind(phone.id, now(), webDeviceId)
    .run();
}

function expiresAt() {
  return new Date(Date.now() + LOGIN_TTL_MS).toISOString();
}

function sixDigits(): string {
  const n = crypto.getRandomValues(new Uint32Array(1))[0] % 1_000_000;
  return n.toString().padStart(6, '0');
}

type LoginRow = {
  id: string;
  kind: 'qr' | 'code';
  web_device_id: string | null;
  phone_device_id: string | null;
  status: 'pending' | 'done';
  expires_at: string;
};

async function loadLogin(c: Context<AppEnv>, id: string): Promise<LoginRow> {
  const row = await c.env.DB.prepare('SELECT * FROM web_login_requests WHERE id = ?').bind(id).first<LoginRow>();
  if (!row) throw notFound('login_not_found', '로그인 요청을 찾지 못했어요. 새로 만들어 주세요.');
  return row;
}

const loginStatus = (r: LoginRow) => (r.status === 'done' ? 'done' : Date.parse(r.expires_at) < Date.now() ? 'expired' : 'pending');

// ① QR: PC가 요청을 만들어 QR로 보여주고, 폰이 찍어서 승인한다

devices.post('/web-login/qr', requireDevice, async (c) => {
  requireWebHeader(c);
  await rateLimit(c, 'web-login-qr', 60, 3600);
  const id = randomToken();
  const exp = expiresAt();
  await c.env.DB.prepare(
    "INSERT INTO web_login_requests (id, kind, web_device_id, created_at, expires_at) VALUES (?, 'qr', ?, ?, ?)",
  )
    .bind(id, c.var.self.id, now(), exp)
    .run();
  return c.json({ id, expires_at: exp, qr: `${appOf(c).scheme}://pc-login?r=${id}` }, 201);
});

/** PC가 몇 초마다: 폰에서 승인됐는지 */
devices.get('/web-login/qr/:id', requireDevice, async (c) => {
  const row = await loadLogin(c, c.req.param('id'));
  if (row.kind !== 'qr' || row.web_device_id !== c.var.self.id) throw notFound('login_not_found', '로그인 요청을 찾지 못했어요.');
  return c.json({ status: loginStatus(row) });
});

/** 폰이 QR을 찍으면: 어떤 PC인지 보여주고 확인받는다 */
devices.get('/web-login/qr/:id/info', requireDevice, async (c) => {
  requirePhone(c);
  const row = await loadLogin(c, c.req.param('id'));
  if (row.kind !== 'qr') throw notFound('login_not_found', '로그인 요청을 찾지 못했어요.');
  const web = await c.env.DB.prepare('SELECT label FROM devices WHERE id = ?').bind(row.web_device_id).first<{ label: string | null }>();
  return c.json({ status: loginStatus(row), label: web?.label ?? '브라우저', expires_at: row.expires_at });
});

devices.post('/web-login/qr/:id/approve', requireDevice, async (c) => {
  requirePhone(c);
  const row = await loadLogin(c, c.req.param('id'));
  if (row.kind !== 'qr' || !row.web_device_id) throw notFound('login_not_found', '로그인 요청을 찾지 못했어요.');
  const status = loginStatus(row);
  if (status === 'done') throw conflict('already_used', '이미 로그인에 쓴 QR이에요. PC에서 새 QR을 띄워 주세요.');
  if (status === 'expired') throw conflict('expired', 'QR 유효 시간(3분)이 지났어요. PC에서 새 QR을 띄워 주세요.');
  await linkBrowser(c, row.web_device_id, c.var.device);
  await c.env.DB.prepare("UPDATE web_login_requests SET status = 'done', phone_device_id = ? WHERE id = ?")
    .bind(c.var.device.id, row.id)
    .run();
  return c.json({ ok: true });
});

// ② 로그인 번호: 폰이 6자리 번호를 만들고, PC에 입력한다

devices.post('/web-login/code', requireDevice, async (c) => {
  requirePhone(c);
  const phone = c.var.device;
  await rateLimit(c, 'web-login-code', 30, 3600);
  // 한 폰에 살아 있는 번호는 하나만
  await c.env.DB.prepare("DELETE FROM web_login_requests WHERE phone_device_id = ? AND kind = 'code' AND status = 'pending'")
    .bind(phone.id)
    .run();
  const id = newId();
  const code = sixDigits();
  const exp = expiresAt();
  await c.env.DB.prepare(
    "INSERT INTO web_login_requests (id, kind, code_hash, phone_device_id, created_at, expires_at) VALUES (?, 'code', ?, ?, ?, ?)",
  )
    .bind(id, await sha256(`login:${code}`), phone.id, now(), exp)
    .run();
  return c.json({ id, code, expires_at: exp }, 201);
});

/** 폰이 몇 초마다: PC에서 번호를 입력했는지 */
devices.get('/web-login/code/:id', requireDevice, async (c) => {
  requirePhone(c);
  const row = await loadLogin(c, c.req.param('id'));
  if (row.kind !== 'code' || row.phone_device_id !== c.var.device.id) throw notFound('login_not_found', '로그인 요청을 찾지 못했어요.');
  const web = row.web_device_id
    ? await c.env.DB.prepare('SELECT label FROM devices WHERE id = ?').bind(row.web_device_id).first<{ label: string | null }>()
    : null;
  return c.json({ status: loginStatus(row), label: web?.label ?? null });
});

devices.post('/web-login/code/claim', requireDevice, async (c) => {
  requireWebHeader(c);
  // 번호 맞히기 막기: IP당 10분에 10번
  await rateLimit(c, 'web-login-claim', 10, 600);
  const body = await readJson(c);
  const code = String(body.code ?? '').replace(/\D/g, '');
  if (code.length !== 6) throw badRequest('invalid_code', '폰 앱에 나온 6자리 번호를 입력해 주세요.');
  const row = await c.env.DB.prepare(
    "SELECT * FROM web_login_requests WHERE code_hash = ? AND kind = 'code' AND status = 'pending' AND expires_at > ?",
  )
    .bind(await sha256(`login:${code}`), now())
    .first<LoginRow>();
  if (!row || !row.phone_device_id) {
    throw badRequest('wrong_code', '번호가 맞지 않거나 시간이 지났어요. 폰 앱에서 새 번호를 받아 주세요.');
  }
  const phone = await c.env.DB.prepare('SELECT * FROM devices WHERE id = ?').bind(row.phone_device_id).first<DeviceRow>();
  if (!phone) throw badRequest('wrong_code', '번호가 맞지 않거나 시간이 지났어요.');
  const self = c.var.self;
  await linkBrowser(c, self.id, phone);
  await c.env.DB.prepare("UPDATE web_login_requests SET status = 'done', web_device_id = ? WHERE id = ?")
    .bind(self.id, row.id)
    .run();
  // 폰에 알림: 다른 사람이 번호를 엿봤을 수도 있으니 알려 준다
  const label = browserLabel(c);
  const app = appOf(c);
  pushLater(c, async (env) => {
    const { results } = await env.DB.prepare('SELECT token FROM push_tokens WHERE device_id = ?').bind(phone.id).all<{ token: string }>();
    await sendPush(env, app.kind, results.map((r) => r.token), {
      title: '새 PC에서 로그인했어요',
      body: `${label}에서 ${app.name}에 로그인했어요. 본인이 아니면 앱의 'PC 로그인'에서 로그아웃해 주세요.`,
      data: { type: 'web_login' },
    });
  });
  return c.json({ ok: true });
});

// ③ 폰에서 로그인된 PC 보기·로그아웃시키기

devices.get('/web-links', requireDevice, async (c) => {
  requirePhone(c);
  const { results } = await c.env.DB.prepare(
    'SELECT id, label, last_seen_at FROM devices WHERE parent_device_id = ? ORDER BY last_seen_at DESC',
  )
    .bind(c.var.device.id)
    .all<{ id: string; label: string | null; last_seen_at: string }>();
  return c.json({
    browsers: results.map((r) => ({ id: r.id, label: r.label ?? '브라우저', last_seen_at: r.last_seen_at })),
    idle_days: WEB_LOGIN_IDLE_DAYS,
  });
});

devices.delete('/web-links/:id', requireDevice, async (c) => {
  requirePhone(c);
  const row = await c.env.DB.prepare('SELECT id FROM devices WHERE id = ? AND parent_device_id = ?')
    .bind(c.req.param('id'), c.var.device.id)
    .first<{ id: string }>();
  if (!row) throw notFound('login_not_found', '로그인된 PC를 찾지 못했어요.');
  await unlinkBrowser(c.env.DB, row.id);
  return c.json({ ok: true });
});
