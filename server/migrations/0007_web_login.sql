-- 한지붕 메모 웹: 폰 앱 계정으로 PC 로그인 (QR 또는 로그인 번호).
-- 로그인된 브라우저는 자기 기기 계정에 parent_device_id(폰)를 달고, 서버는 그 브라우저 요청을 폰 계정으로 처리한다.
-- (웹에서 새 멤버로 참여하는 예전 방식은 parent_device_id 없이 그대로)
ALTER TABLE devices ADD COLUMN parent_device_id TEXT REFERENCES devices(id);
-- 로그인된 PC 목록에 보여줄 이름 (예: "Chrome · Windows")
ALTER TABLE devices ADD COLUMN label TEXT;
CREATE INDEX idx_devices_parent ON devices(parent_device_id);

-- 로그인 요청 (3분 유효, 한 번만)
--   kind 'qr'  : PC가 만들고(web_device_id) 폰이 QR을 찍어 승인(phone_device_id)
--   kind 'code': 폰이 만들고(phone_device_id) PC가 번호를 입력(web_device_id). code_hash = 6자리 번호의 해시
CREATE TABLE web_login_requests (
  id              TEXT PRIMARY KEY,
  kind            TEXT NOT NULL CHECK (kind IN ('qr', 'code')),
  code_hash       TEXT,
  web_device_id   TEXT,
  phone_device_id TEXT,
  status          TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'done')),
  attempts        INTEGER NOT NULL DEFAULT 0,
  created_at      TEXT NOT NULL,
  expires_at      TEXT NOT NULL
);
CREATE INDEX idx_web_login_code ON web_login_requests(code_hash);
