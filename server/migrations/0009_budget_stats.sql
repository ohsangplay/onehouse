-- 한지붕 가계부 사용 기록 (리포트 사이트 report.ohsangplay.com 에서 본다). memo_active 와 같은 모양
-- 날짜(한국 시간)마다 가계부 앱·웹을 쓴 기기 하나에 한 줄. 무엇을 했는지·금액은 남기지 않는다 (날짜별 사용자 수만 셈).
-- web: 1이면 웹 브라우저(1h-budget.ohsangplay.com)
-- 400일 지난 줄은 매일 지운다 (src/lib/purge.ts)
CREATE TABLE budget_active (
  day       TEXT NOT NULL,
  device_id TEXT NOT NULL,
  web       INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (day, device_id)
);
