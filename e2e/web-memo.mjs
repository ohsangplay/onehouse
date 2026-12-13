// 메모 웹 버전 화면 확인 (PC 크기 1280×800). tablet-preview.yml, memo-web 브랜치
// 결과: OUT 폴더에 w1~w5.png
import { chromium } from 'playwright';
import { execSync } from 'node:child_process';
import { mkdirSync } from 'node:fs';
import { randomBytes } from 'node:crypto';

const OUT = process.env.OUT ?? '../store-assets/memo/raw';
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

const browser = await chromium.launch();
const context = await browser.newContext({
  viewport: { width: 1280, height: 800 },
  deviceScaleFactor: 1,
  locale: 'ko-KR',
  timezoneId: 'Asia/Seoul',
});
const page = await context.newPage();
page.on('pageerror', (e) => console.log('[pageerror]', e.message));

// 넓은 화면에서는 같은 글자가 화면 밖 경로에도 남아 있을 수 있어 보이는 것만 고른다
const text = (t) => page.getByText(t).filter({ visible: true }).first();
const button = (name) => page.getByRole('button', { name });

async function shot(name) {
  // 툴팁·hover 표시가 찍히지 않게 마우스를 제목 쪽으로 치운다
  await page.mouse.move(5, 5);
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

async function back() {
  await page.getByRole('button', { name: /Back|뒤로/ }).first().click();
  await page.waitForTimeout(800);
}

let failed = false;
try {
  // ── 엄마(이 화면)가 메모집을 만든다
  await page.goto(APP);
  await text('새 메모집 만들기').waitFor({ timeout: 60_000 });
  await button('새 메모집 만들기').click();
  await text('메모집 이름').waitFor();
  await typeInto(0, '우리집 메모');
  await typeInto(1, '엄마');
  await button('만들기').click();
  await text('꼭 저장해 주세요').waitFor({ timeout: 15_000 });
  await page.getByRole('checkbox').click();
  await button('메모집 시작하기').click();
  await text('내 메모집').waitFor({ timeout: 15_000 });

  // ── 아빠·딸은 API로 참여, 승인은 DB로
  const [nb] = sql(
    "SELECT id, invite_code, owner_member_id FROM ledgers WHERE kind = 'memo' AND deleted_at IS NULL AND name = '우리집 메모' ORDER BY created_at DESC LIMIT 1",
  );
  const N = `/notebooks/${nb.id}`;
  const people = {};
  for (const nickname of ['아빠', '딸']) {
    const d = await device();
    await api(d.token, 'POST', '/notebooks/join', { code: nb.invite_code, nickname });
    sql(
      `UPDATE ledger_members SET status = 'approved', decided_at = datetime('now'), decided_by_member_id = '${nb.owner_member_id}' WHERE device_id = '${d.device_id}'`,
    );
    people[nickname] = d.token;
  }
  const dad = people['아빠'];
  const daughter = people['딸'];
  // 승인 대기 1건 (멤버 관리 화면용)
  const grandma = await device();
  await api(grandma.token, 'POST', '/notebooks/join', { code: nb.invite_code, nickname: '할머니' });

  // ── 메모 (오래된 것부터 만들어서 목록 순서가 자연스럽게)
  await api(dad, 'POST', `${N}/memos`, {
    kind: 'text',
    title: '관리비·공과금 날짜',
    body: '관리비 25일 자동이체\n도시가스 말일\n인터넷 요금 매달 10일',
  });
  await api(daughter, 'POST', `${N}/memos`, {
    kind: 'text',
    title: '학원 일정',
    body: '월·수 영어 4시\n화·목 수학 5시\n금요일은 쉬는 날',
  });
  const trip = await api(dad, 'POST', `${N}/memos`, {
    kind: 'checklist',
    title: '제주 여행 준비물',
    items: ['신분증', '충전기', '선크림', '상비약', '수영복'],
  });
  for (const i of [0, 1]) await api(dad, 'POST', `${N}/memos/${trip.id}/items/${trip.items[i].id}/check`, { checked: true });
  const dinner = await api(dad, 'POST', `${N}/memos`, {
    kind: 'text',
    title: '이번 주 저녁 메뉴',
    body: '월 김치찌개\n화 닭갈비\n수 카레\n목 된장찌개\n금 외식',
  });
  const grocery = await api(daughter, 'POST', `${N}/memos`, {
    kind: 'checklist',
    title: '주말 장보기',
    items: ['우유 2개', '계란 한 판', '두부', '대파', '사과', '휴지'],
  });
  await api(dad, 'POST', `${N}/memos/${grocery.id}/items/${grocery.items[0].id}/check`, { checked: true });
  await api(daughter, 'POST', `${N}/memos/${grocery.id}/items/${grocery.items[1].id}/check`, { checked: true });
  await api(daughter, 'PATCH', `${N}/memos/${grocery.id}/pin`, { pinned: true });

  // ── 글·체크 항목·손글씨를 섞은 메모 (손글씨는 약도)
  const plan = await api(dad, 'POST', `${N}/memos`, {
    kind: 'text',
    title: '토요일 계획',
    body: '오전\n☑ 세탁소 맡기기\n☐ 은행 들르기\n☐ 꽃집에서 화분 사기\n⟦손글씨:mapsketch1⟧\n오후엔 할머니댁 (위 약도 참고)\n주차는 아파트 뒤편',
  });
  const line = (pts, color = 0xff1f2328, w = 4, tool = 'pen') => ({ t: tool, c: color, w, p: pts.flatMap(([x, y]) => [Math.round(x * 10), Math.round(y * 10), 50]) });
  const seg = (a, b, n = 12) => Array.from({ length: n + 1 }, (_, i) => [a[0] + ((b[0] - a[0]) * i) / n, a[1] + ((b[1] - a[1]) * i) / n]);
  const wave = Array.from({ length: 60 }, (_, i) => [60 + i * 14, 300 + Math.sin(i / 5) * 18]);
  const circle = (cx, cy, r) => Array.from({ length: 40 }, (_, i) => [cx + Math.cos((i / 39) * Math.PI * 2) * r, cy + Math.sin((i / 39) * Math.PI * 2) * r]);
  const strokes = [
    line([...seg([120, 260], [120, 170]), ...seg([120, 170], [260, 170]), ...seg([260, 170], [260, 260]), ...seg([260, 260], [120, 260])]),
    line([...seg([100, 175], [190, 100]), ...seg([190, 100], [280, 175])]),
    line(wave, 0xff2f6bd8, 7),
    line(circle(760, 170, 70), 0xffd93b3b, 5),
    line([...seg([700, 175], [820, 175], 6)], 0xffd93b3b, 5),
    line([...seg([330, 220], [660, 190])], 0xff1f2328, 3),
    line([...seg([630, 170], [660, 190], 3), ...seg([660, 190], [628, 212], 3)], 0xff1f2328, 3),
    line(seg([80, 380], [520, 380]), 0xfff5d90a, 22, 'marker'),
  ];
  await api(dad, 'POST', `${N}/memos/${plan.id}/strokes`, {
    strokes: strokes.map((d, i) => ({ id: `seedstroke${i}x`, block_id: 'mapsketch1', data: JSON.stringify(d) })),
  });

  const step = async (name, fn) => {
    try {
      await fn();
      await shot(name);
    } catch (e) {
      failed = true;
      console.log('✗', name, e.message.split('\n')[0]);
      await page.screenshot({ path: `${OUT}/${name}-error.png` }).catch(() => {});
    }
  };
  await page.goto(APP);
  await step('w1-목록-연결끊기버튼', async () => {
    await text('우리집 메모').waitFor({ timeout: 20_000 });
    await page.waitForTimeout(800);
  });
  await step('w2-연결끊기-확인', async () => {
    await page.getByRole('button', { name: /연결 끊기/ }).first().click();
    await page.waitForTimeout(800);
  });
  await step('w3-메모집-두칸', async () => {
    await page.getByRole('button', { name: '취소' }).click({ timeout: 5000 }).catch(() => page.keyboard.press('Escape'));
    await page.waitForTimeout(500);
    await text('우리집 메모').click();
    await page.waitForTimeout(2500);
    await text('토요일 계획').click();
    await page.waitForTimeout(3000);
  });
  await step('w4-초대페이지', async () => {
    await page.goto(`${API}/join?code=${encodeURIComponent(nb.invite_code)}`);
    await page.waitForTimeout(1500);
  });
  // 처음 여는 브라우저: 기기 이전 버튼 없이 만들기·참여만
  try {
    const fresh = await browser.newContext({ viewport: { width: 1280, height: 800 }, locale: 'ko-KR' });
    const p2 = await fresh.newPage();
    await p2.goto(APP);
    await p2.waitForTimeout(6000);
    await p2.screenshot({ path: `${OUT}/w5-새브라우저-시작화면.png` });
    console.log('📸 w5');

    await fresh.close();
  } catch (e) {
    failed = true;
    console.log('✗ w5', e.message.split('\n')[0]);
  }
  // 이미 이 브라우저로 쓰는 메모집이 있을 때: 목록 카드의 "폰 앱으로 로그인"
  await step('w6-폰앱으로로그인', async () => {
    await page.goto(APP);
    await text('우리집 메모').waitFor({ timeout: 20_000 });
    await page.getByRole('button', { name: /폰 앱으로 로그인/ }).first().click();
    await page.waitForTimeout(4000);
  });
} catch (e) {
  failed = true;
  console.log('✗ 촬영 실패:', e.message.split('\n')[0]);
  await page.screenshot({ path: `${OUT}/error.png` }).catch(() => {});
}
await browser.close();
process.exit(failed ? 1 : 0);
