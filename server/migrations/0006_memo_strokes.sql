-- 한지붕 메모: 손글씨(펜) 선. 메모 본문의 "⟦손글씨:블록ID⟧" 줄 자리에 그려진다.
-- 선 하나가 한 줄이라 두 사람이 동시에 그려도 부딪히지 않는다 (지우개는 deleted_at, 되돌리기는 다시 살림).
-- data: 앱이 만든 JSON (도구·색·굵기·좌표). 좌표는 종이 폭을 1000으로 놓은 단위라 기기 크기와 무관하다.
CREATE TABLE memo_strokes (
  id                   TEXT PRIMARY KEY,
  memo_id              TEXT NOT NULL REFERENCES memos(id),
  block_id             TEXT NOT NULL,
  data                 TEXT NOT NULL,
  created_by_member_id TEXT NOT NULL,
  created_at           TEXT NOT NULL,
  updated_at           TEXT NOT NULL,
  deleted_at           TEXT
);
CREATE INDEX idx_strokes_memo ON memo_strokes(memo_id, updated_at);
