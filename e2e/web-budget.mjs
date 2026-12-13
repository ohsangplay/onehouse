// 가계부 웹 버전 화면 확인 (PC 크기 1440×900): 첫 화면(QR) → 폰이 QR 승인 → 폰 계정으로 로그인된 PC 화면 → 빠른 입력.
// web-preview-budget.yml (budget-web 브랜치). 결과: OUT 폴더에 b1~b5.png
// 웹 빌드는 E2E + WEB_UI (토큰으로 인증하면서 웹 화면을 쓴다)
import { chromium } from 'playwright';
import { execSync } from 'node:child_process';
import { mkdirSync } from 'node:fs';
import { randomBytes } from 'node:crypto';

const OUT = process.env.OUT ?? '../out';
const APP = process.env.APP ?? 'http://localhost:8080';
const API = process.env.API ?? 'http://127.0.0.1:8787';
mkdirSync(OUT, { recursive: true });

function sql(command) {
  const out = execSync(`npx wrangler d1 execute onehouse --local --json --command ${JSON.stringify(command)}`, {
    cwd: '../server',
    encoding: 'utf8',
    stdio: ['ignore', 'pipe', 'ignore'],
  });
  return JSON.parse(out)[0].results;
}

async function api(token, method, path, body) {
  const res = await fetch(API + path, {
    method,
    headers: { 'Content-Type': 'application/json', ...(token ? { Authorization: `Bearer ${token}` } : {}) },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const json = await res.json();
  if (res.status >= 400) throw new Error(`${method} ${path} → ${res.status} ${JSON.stringify(json)}`);
  return json;
}

const device = async () => api(null, 'POST', '/devices', { install_key: randomBytes(32).toString('hex') });

// 오늘(한국 시간) 기준 이번 달 날짜
const now = new Date(Date.now() + 9 * 3600_000);
const ym = now.toISOString().slice(0, 7);
const today = now.getUTCDate();
const day = (d) => `${ym}-${String(Math.min(d, today)).padStart(2, '0')}`;

const browser = await chromium.launch();
const context = await browser.newContext({
  viewport: { width: 1440, height: 900 },
  deviceScaleFactor: 1,
  locale: 'ko-KR',
  timezoneId: 'Asia/Seoul',
});
const page = await context.newPage();
page.on('pageerror', (e) => console.log('[pageerror]', e.message));

// 웹이 만든 QR 로그인 요청 id (화면의 QR 속 값과 같다)
let qrId = null;
page.on('response', async (res) => {
  if (res.request().method() === 'POST' && res.url().endsWith('/devices/web-login/qr') && res.status() === 201) {
    try {
      qrId = (await res.json()).id;
    } catch {}
  }
});

const text = (t) => page.getByText(t).filter({ visible: true }).first();

async function shot(name) {
  await page.mouse.move(5, 5);
  await page.waitForTimeout(1500);
  const file = `${OUT}/${name}.png`;
  await page.screenshot({ path: file });
  console.log('📸', file);
}

let failed = false;
try {
  // ── 폰(엄마)의 가계부: API로 만들고 아빠도 참여·승인, 내역 몇 개
  const mom = await device();
  const created = await api(mom.token, 'POST', '/ledgers', { name: '우리집 생활비', nickname: '엄마' });
  const L = `/ledgers/${created.ledger.id}`;
  const dad = await device();
  await api(dad.token, 'POST', '/ledgers/join', { code: created.ledger.invite_code, nickname: '아빠' });
  sql(
    `UPDATE ledger_members SET status = 'approved', decided_at = datetime('now') WHERE device_id = '${dad.device_id}'`,
  );
  const cats = (await api(mom.token, 'GET', `${L}/categories`)).categories;
  const cat = (name) => cats.find((c) => c.name === name)?.id ?? null;
  const rows = [
    [mom.token, 'income', 5200000, 1, '급여', '월급'],
    [mom.token, 'expense', 87400, today, '식비', '이마트 장보기'],
    [dad.token, 'expense', 12000, today, '식비', '점심'],
    [mom.token, 'expense', 250000, 3, '주거', '관리비'],
    [dad.token, 'expense', 60000, 5, '교통', '주유'],
    [mom.token, 'expense', 45200, 7, '생활', '다이소'],
    [dad.token, 'expense', 128000, 9, '경조사', '친구 결혼식'],
  ];
  for (const [token, type, amount, d, c, memo] of rows) {
    await api(token, 'POST', `${L}/transactions`, { type, amount, spent_at: day(d), category_id: cat(c), memo });
  }

  // ── PC 첫 화면: QR + 로그인 번호 + 초대코드·새 가계부
  await page.goto(APP);
  await text('PC에서 그대로 쓰세요').waitFor({ timeout: 90_000 });
  for (let i = 0; i < 30 && !qrId; i++) await page.waitForTimeout(500);
  if (!qrId) throw new Error('QR 로그인 요청을 못 찾았어요');
  await shot('b1-start');

  // ── 폰이 QR 확인 → PC가 폰 계정으로 로그인
  const info = await api(mom.token, 'GET', `/devices/web-login/qr/${qrId}/info`);
  console.log('폰이 본 PC:', info.label);
  await api(mom.token, 'POST', `/devices/web-login/qr/${qrId}/approve`);
  await text('우리집 생활비').waitFor({ timeout: 20_000 });
  await page.getByRole('textbox', { name: /금액/ }).first().waitFor({ timeout: 20_000 });
  await shot('b2-dashboard');

  // ── 빠른 입력: 금액·메모 → Enter
  const amount = page.getByRole('textbox', { name: /금액/ }).first();
  await amount.click();
  await page.waitForTimeout(400);
  await page.keyboard.insertText('8500');
  await page.waitForTimeout(400);
  const memo = page.getByRole('textbox', { name: /메모/ }).first();
  await memo.click();
  await page.waitForTimeout(400);
  await page.keyboard.insertText('약국');
  await page.waitForTimeout(400);
  await page.keyboard.press('Enter');
  await text('약국').waitFor({ timeout: 15_000 });
  const month = await api(mom.token, 'GET', `${L}/transactions?month=${ym}`);
  const saved = (month.transactions ?? []).find((t) => t.memo === '약국');
  if (!saved || saved.amount !== 8500) throw new Error('빠른 입력 내역이 서버에 없어요');
  console.log('빠른 입력 →', saved.member_nickname ?? '(이름 없음)', saved.amount);
  await shot('b3-quick-add');

  // ── 목록 보기
  await page.getByRole('button', { name: '목록 보기' }).first().click();
  await shot('b4-list');

  // ── 폰: 로그인된 PC 목록
  const links = await api(mom.token, 'GET', '/devices/web-links');
  console.log('폰의 로그인된 PC:', links.browsers.map((b) => b.label).join(', '));
  if (links.browsers.length !== 1) throw new Error('로그인된 PC가 1개가 아니에요');

  // ── 좁은 화면 (휴대폰 브라우저)
  await page.setViewportSize({ width: 390, height: 844 });
  await shot('b5-narrow');
} catch (e) {
  failed = true;
  console.error('실패:', e.message);
  await page.screenshot({ path: `${OUT}/error.png` }).catch(() => {});
  try {
    console.log((await page.locator('flt-semantics-host, body').first().ariaSnapshot()).slice(0, 4000));
  } catch {}
} finally {
  await browser.close();
}
if (failed) process.exit(1);
