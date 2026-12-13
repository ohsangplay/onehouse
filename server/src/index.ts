import { Hono } from 'hono';
import type { Context } from 'hono';
import { cors } from 'hono/cors';
import type { AppEnv, Env } from './types';
import { ApiError } from './lib/http';
import { cleanInviteCode, LANDING_HEADERS, renderLanding } from './pages/landing';
import { renderPrivacy } from './pages/privacy';
import { renderTerms } from './pages/terms';
import { inviteHeaders, renderInvite } from './pages/invite';
import { recurring } from './routes/recurring';
import { generateDue } from './lib/recurring';
import { purge } from './lib/purge';
import { devices } from './routes/devices';
import { BUDGET_WEB_HOST } from './lib/app';
import { spaceRoutes } from './routes/spaces';
import { memberRoutes } from './routes/members';
import { memos } from './routes/memos';
import { BUDGET, MEMO } from './kinds';
import { categories } from './routes/categories';
import { transactions } from './routes/transactions';
import { budgetStats, memoStats } from './routes/stats';

const app = new Hono<AppEnv>();

/**
 * 한지붕은 앱 전용이다. 운영 서버는 CORS 헤더를 내지 않아서 브라우저(다른 출처의 웹 페이지)에서는 API를 쓸 수 없다.
 * 네이티브 앱은 CORS의 영향을 받지 않는다.
 * 로컬 개발·CI의 웹 미리보기에서만 ALLOW_WEB_ORIGINS 로 허용한다. 예) --var "ALLOW_WEB_ORIGINS:*"
 */
app.use('*', async (c, next) => {
  const allowed = c.env.ALLOW_WEB_ORIGINS;
  if (!allowed) return next();
  const origin = allowed === '*' ? '*' : allowed.split(',').map((s) => s.trim());
  return cors({ origin, allowHeaders: ['Content-Type', 'Authorization', 'X-Onehouse-Web'] })(c, next);
});

const wantsHtml = (c: Context<AppEnv>) => (c.req.header('Accept') ?? '').includes('text/html');

/**
 * 운영 주소는 api.ohsangplay.com 아래 경로로 붙는다 (wrangler.toml routes).
 *   https://api.ohsangplay.com/onehouse/budget/...  → 한지붕 가계부 앱
 *   https://api.ohsangplay.com/onehouse/memo/...    → 한지붕 메모 앱
 * 두 앱이 같은 서버라서, fetch에서 이 접두 경로를 떼고 나머지(/ledgers, /notebooks …)로 처리한다.
 * workers.dev 주소와 로컬 개발은 접두 경로 없이 그대로 동작한다.
 * 뗀 경로는 내부 헤더로 넘겨서 안내 페이지 링크·이동 주소를 만들 때 쓴다 (밖에서 보낸 같은 헤더는 지운다).
 */
const BASE_PATH = /^\/onehouse(?:\/(?:budget|memo))?(?=\/|$)/;
const BASE_HEADER = 'x-onehouse-base';
const basePath = (c: Context<AppEnv>) => c.req.header(BASE_HEADER) ?? '';

function stripBasePath(request: Request): Request {
  const url = new URL(request.url);
  const match = url.pathname.match(BASE_PATH);
  if (match) url.pathname = url.pathname.slice(match[0].length) || '/';
  const next = new Request(url.toString(), request);
  next.headers.delete(BASE_HEADER);
  if (match) next.headers.set(BASE_HEADER, match[0]);
  return next;
}

// 브라우저 주소창으로 API 주소에 들어와도 안내 페이지로 보낸다 (앱 요청은 Accept: text/html 을 보내지 않음)
app.use('*', async (c, next) => {
  const path = c.req.path;
  const pages = ['/', '/robots.txt', '/privacy', '/terms', '/join'];
  if (c.req.method === 'GET' && wantsHtml(c) && !c.req.header('Authorization') && !pages.includes(path)) {
    return c.redirect(`${basePath(c)}/`, 302);
  }
  return next();
});

const landing = (c: Context<AppEnv>) => {
  for (const [key, value] of Object.entries(LANDING_HEADERS)) c.header(key, value);
  return c.html(
    renderLanding({
      appStoreUrl: c.env.APP_STORE_URL,
      playStoreUrl: c.env.PLAY_STORE_URL,
      memoAppStoreUrl: c.env.MEMO_APP_STORE_URL,
      memoPlayStoreUrl: c.env.MEMO_PLAY_STORE_URL,
      base: basePath(c),
      inviteCode: c.req.path === '/join' ? cleanInviteCode(c.req.query('code')) : undefined,
    }),
  );
};

// 브라우저로 들어오면 앱 설치 안내, 그 외(앱·헬스체크)는 JSON
app.get('/', (c) => (wantsHtml(c) ? landing(c) : c.json({ name: 'onehouse-api', ok: true })));
app.get('/health', (c) => c.json({ ok: true }));
app.get('/robots.txt', (c) => c.text('User-agent: *\nAllow: /$\nAllow: /privacy\nAllow: /terms\nDisallow: /\n'));
// 개인정보처리방침 (한지붕 시리즈 공통, 스토어에 등록하는 주소)
app.get('/privacy', (c) => {
  for (const [key, value] of Object.entries(LANDING_HEADERS)) c.header(key, value);
  return c.html(renderPrivacy(basePath(c)));
});
// 초대 링크: 앱에서 '초대코드 복사'로 보낸 링크.
//   가계부·메모: 앱이 있으면 "앱에서 참여하기"로 앱을 열어 참여 화면에 코드를 채우고, 없으면 스토어 안내 (pages/invite.ts)
app.get('/join', (c) => {
  const nonce = crypto.randomUUID().replace(/-/g, '');
  for (const [key, value] of Object.entries(inviteHeaders(nonce))) c.header(key, value);
  // 바깥에서 보이는 주소 (서버 안에서는 /onehouse/<앱> 경로가 잘려 있다)
  const url = new URL(c.req.url);
  const origin = url.hostname === 'localhost' || url.hostname === '127.0.0.1' ? url.origin : `https://${url.host}`;
  const info = basePath(c).endsWith('/budget') || url.hostname === BUDGET_WEB_HOST
    ? {
        name: '한지붕 가계부',
        scheme: 'onehouse-budget',
        packageName: 'com.ohsang.util.onehouse.budget',
        color: '#1F6F5C',
        colorDark: '#164F41',
        colorSoft: '#E3F0EB',
        appStoreUrl: c.env.APP_STORE_URL,
        playStoreUrl: c.env.PLAY_STORE_URL,
        // 웹 버전 (1h-budget.ohsangplay.com)
        webUrl: `https://${BUDGET_WEB_HOST}/`,
      }
    : {
        name: '한지붕 메모',
        scheme: 'onehouse-memo',
        packageName: 'com.ohsang.util.onehouse.memo',
        color: '#9A4A1C',
        colorDark: '#7A3A15',
        colorSoft: '#F6E9E1',
        appStoreUrl: c.env.MEMO_APP_STORE_URL,
        playStoreUrl: c.env.MEMO_PLAY_STORE_URL,
        // 웹 버전 (1h-memo.ohsangplay.com, 로컬·CI는 같은 서버의 /web/ 이 없어 운영 주소)
        webUrl: `https://${MEMO_WEB_HOST}/`,
      };
  const pageUrl = `${origin}${basePath(c)}/join${url.search}`;
  return c.html(renderInvite(info, c.req.query('code'), nonce, pageUrl));
});
// 이용약관 (한지붕 시리즈 공통)
app.get('/terms', (c) => {
  for (const [key, value] of Object.entries(LANDING_HEADERS)) c.header(key, value);
  return c.html(renderTerms(basePath(c)));
});

app.route('/devices', devices);
// 하위 경로를 먼저 등록해야 /ledgers/:ledgerId 와 겹치지 않는다
// 한지붕 가계부
app.route('/ledgers/:ledgerId/members', memberRoutes(BUDGET));
app.route('/ledgers/:ledgerId/categories', categories);
app.route('/ledgers/:ledgerId/transactions', transactions);
app.route('/ledgers/:ledgerId/recurring', recurring);
app.route('/ledgers', spaceRoutes(BUDGET));
// 한지붕 메모
app.route('/notebooks/:ledgerId/members', memberRoutes(MEMO));
app.route('/notebooks/:ledgerId/memos', memos);
app.route('/notebooks', spaceRoutes(MEMO));

app.notFound((c) => {
  // 브라우저로 없는 주소에 들어오면 안내 페이지로
  if (c.req.method === 'GET' && wantsHtml(c)) return c.redirect(`${basePath(c)}/`, 302);
  return c.json({ error: { code: 'not_found', message: '없는 경로예요.' } }, 404);
});

app.onError((err, c) => {
  if (err instanceof ApiError) {
    return c.json({ error: { code: err.code, message: err.message }, ...err.extra }, err.status);
  }
  console.error(err);
  return c.json({ error: { code: 'internal', message: '서버 오류가 발생했어요.' } }, 500);
});

/** wrangler.toml [triggers] crons와 같은 값 */
const RECURRING_CRON = '5 15 * * *';

/**
 * 웹 버전 주소. 화면은 public/_<앱>_web/ 파일, API는 같은 주소의 /api 아래 (앱 서버와 같은 코드, 쿠키·CORS 걱정 없음)
 *   한지붕 메모 1h-memo.ohsangplay.com, 한지붕 가계부 1h-budget.ohsangplay.com
 */
const MEMO_WEB_HOST = '1h-memo.ohsangplay.com';
const WEB_HOSTS: Record<string, string> = {
  [MEMO_WEB_HOST]: '/_memo_web',
  [BUDGET_WEB_HOST]: '/_budget_web',
};
const WEB_API = /^\/api(?=\/|$)/;

function webHost(request: Request, env: Env, ctx: ExecutionContext, files: string): Promise<Response> | Response {
  const url = new URL(request.url);
  const api = url.pathname.match(WEB_API);
  if (api) {
    // /api/... → 그 앱의 API. 쿠키 경로·안내 페이지 링크는 /api 기준 (어느 앱인지는 주소로 안다)
    url.pathname = url.pathname.slice(api[0].length) || '/';
    const next = new Request(url.toString(), request);
    next.headers.set(BASE_HEADER, api[0]);
    return app.fetch(next, env, ctx);
  }
  // 나머지는 웹 화면 파일 (/ → index.html)
  url.pathname = files + url.pathname;
  return env.ASSETS.fetch(new Request(url.toString(), request));
}

export default {
  fetch: (request: Request, env: Env, ctx: ExecutionContext) => {
    const url = new URL(request.url);
    // 한지붕 메모 사용 기록: 리포트 서버(report-api)가 서비스 바인딩으로 https://memo/api/stats 를 부른다.
    // 밖에서는 api.ohsangplay.com/onehouse/memo/stats (둘 다 MEMO_STATS_KEY 필요)
    if ((url.hostname === 'memo' && url.pathname === '/api/stats') || url.pathname === '/onehouse/memo/stats') {
      return memoStats(request, env);
    }
    // 한지붕 가계부 사용 기록: 서비스 바인딩 https://budget/api/stats, 밖에서는 api.ohsangplay.com/onehouse/budget/stats (BUDGET_STATS_KEY)
    if ((url.hostname === 'budget' && url.pathname === '/api/stats') || url.pathname === '/onehouse/budget/stats') {
      return budgetStats(request, env);
    }
    const files = WEB_HOSTS[url.hostname];
    if (files) return webHost(request, env, ctx, files);
    // 처음 열었던 웹 주소 → 새 주소로
    if (/^\/onehouse\/memo\/web(\/|$)/.test(url.pathname)) {
      return Response.redirect(`https://${MEMO_WEB_HOST}/${url.search}`, 301);
    }
    return app.fetch(stripBasePath(request), env, ctx);
  },
  /**
   * 매일 한국 시간 0시 5분: 고정 지출·수입·할부 내역 만들기 (src/lib/recurring.ts)
   * 매일 한국 시간 새벽 4시: 지운 지 30일 지난 데이터 완전 삭제
   */
  async scheduled(event: ScheduledController, env: Env, ctx: ExecutionContext) {
    if (event.cron === RECURRING_CRON) {
      ctx.waitUntil(generateDue(env.DB).then((n) => console.log('recurring', n)));
      return;
    }
    ctx.waitUntil(purge(env.DB).then((r) => console.log('purge', JSON.stringify(r))));
  },
} satisfies ExportedHandler<Env>;
