// 가계부 폰 앱 새 화면 미리보기 (390×844): 새 기능 안내 카드(PC·AI 비서) → 자세히 → PC 로그인 → 로그인 번호.
// web-preview-budget.yml 이 PHONE_PREVIEW 웹 빌드(localhost:8081)로 돌린다. 결과: OUT 폴더에 p1~p5.png
import { chromium } from 'playwright';
import { mkdirSync } from 'node:fs';

const OUT = process.env.OUT ?? '../out';
const APP = process.env.APP ?? 'http://localhost:8081';
mkdirSync(OUT, { recursive: true });

const browser = await chromium.launch();
const context = await browser.newContext({
  viewport: { width: 390, height: 844 },
  deviceScaleFactor: 2,
  locale: 'ko-KR',
  timezoneId: 'Asia/Seoul',
});
const page = await context.newPage();
page.on('pageerror', (e) => console.log('[pageerror]', e.message));

const button = (name) => page.getByRole('button', { name }).first();
const text = (t) => page.getByText(t).filter({ visible: true }).first();

async function shot(name) {
  await page.waitForTimeout(1500);
  const file = `${OUT}/${name}.png`;
  await page.screenshot({ path: file });
  console.log('📸', file);
}

async function typeInto(index, value) {
  const box = page.getByRole('textbox').nth(index);
  await box.click();
  await page.waitForTimeout(300);
  await page.keyboard.insertText(value);
  await page.waitForTimeout(300);
}

let failed = false;
try {
  // 가계부 만들기 (화면에서)
  await page.goto(APP);
  await text('새 가계부 만들기').waitFor({ timeout: 90_000 });
  await button('새 가계부 만들기').click();
  await text('가계부 이름').waitFor();
  await typeInto(0, '우리집 생활비');
  await typeInto(1, '엄마');
  await button('만들기').click();
  await text('꼭 저장해 주세요').waitFor({ timeout: 15_000 });
  await page.getByRole('checkbox').click();
  await button('가계부 시작하기').click();
  await text('내 가계부').waitFor({ timeout: 15_000 });

  // ① 가계부 화면 맨 위 PC 안내 (기기마다 처음 한 번)
  await text('우리집 생활비').click();
  await page.getByRole('group', { name: /PC에서도 가계부를 써요/ }).first().waitFor({ timeout: 15_000 });
  await shot('p1-tip-pc');

  // ② 자세히 → 폰 말고도 이렇게 써요
  await button('자세히').click();
  await page.getByRole('button', { name: 'PC 로그인 열기' }).first().waitFor({ timeout: 10_000 });
  await shot('p2-tip-sheet');
  await page.keyboard.press('Escape');
  await page.waitForTimeout(800);

  // ③ 목록의 PC 로그인 → PC 로그인 화면
  await page.goBack().catch(() => {});
  await page.goto(APP);
  await text('내 가계부').waitFor({ timeout: 30_000 });
  await page.getByRole('button', { name: 'PC 로그인' }).first().click();
  await button('QR 코드 찍기').waitFor({ timeout: 10_000 });
  await shot('p3-pc-login');

  // ④ 로그인 번호 받기
  await button('로그인 번호 받기').click();
  await page.waitForTimeout(1500);
  await shot('p4-pc-code');

  // ⑤ 다른 날 → AI 비서 안내 (PC 안내를 어제 본 것으로)
  await page.evaluate(() => localStorage.setItem('flutter.tip_seen:pc', JSON.stringify('2000-01-01')));
  await page.goto(APP);
  await text('내 가계부').waitFor({ timeout: 30_000 });
  await text('우리집 생활비').click();
  await page.getByRole('group', { name: /AI 비서에게 말로/ }).first().waitFor({ timeout: 15_000 });
  await shot('p5-tip-ai');
} catch (e) {
  failed = true;
  console.error('폰 화면 실패:', e.message);
  await page.screenshot({ path: `${OUT}/phone-error.png` }).catch(() => {});
  try {
    console.log((await page.locator('body').ariaSnapshot()).slice(0, 3000));
  } catch {}
} finally {
  await browser.close();
}
if (failed) process.exit(1);
