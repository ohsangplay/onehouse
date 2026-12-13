export type Env = {
  DB: D1Database;
  /** 정적 파일 (public/): 한지붕 메모 웹 버전 빌드가 public/_memo_web/ 에 들어 있다 */
  ASSETS: Fetcher;
  /** 비워두면 브라우저에서 API를 못 쓴다 (운영). 로컬·CI 웹 미리보기에서만 "*" 등으로 설정 */
  ALLOW_WEB_ORIGINS?: string;
  /** 스토어 출시 후 채우면 안내 페이지 버튼이 링크로 바뀐다 */
  APP_STORE_URL?: string;
  PLAY_STORE_URL?: string;
  /** 한지붕 메모 스토어 주소 */
  MEMO_APP_STORE_URL?: string;
  MEMO_PLAY_STORE_URL?: string;
  /** 푸시 알림: 앱별 Firebase 서비스 계정 JSON (wrangler secret). 없으면 그 앱은 알림을 보내지 않는다 */
  BUDGET_FCM_SERVICE_ACCOUNT?: string;
  MEMO_FCM_SERVICE_ACCOUNT?: string;
  /** 한지붕 메모 사용 기록 비밀번호 (wrangler secret). 리포트 서버(report-api)가 이 값으로 GET /api/stats 를 부른다. 없으면 기록 보기를 막는다 */
  MEMO_STATS_KEY?: string;
  /** 한지붕 가계부 사용 기록 비밀번호 (wrangler secret). 리포트 서버가 GET https://budget/api/stats 로 부른다. 없으면 기록 보기를 막는다 */
  BUDGET_STATS_KEY?: string;
};

/** 공간 종류: 한지붕 가계부(budget) / 한지붕 메모(memo). DB 테이블 이름은 처음 만든 가계부 기준(ledgers)을 그대로 쓴다 */
export type SpaceKind = 'budget' | 'memo';

export type Role = 'owner' | 'co_owner' | 'member';
export type MemberStatus = 'pending' | 'approved' | 'rejected' | 'revoked' | 'left';
export type CategoryType = 'common' | 'expense' | 'income';
export type TxType = 'income' | 'expense';

export type DeviceRow = {
  id: string;
  install_key_hash: string;
  token_hash: string;
  created_at: string;
  last_seen_at: string;
  /** 웹: 폰 계정으로 로그인된 브라우저면 그 폰의 기기 id */
  parent_device_id: string | null;
  label: string | null;
};

export type LedgerRow = {
  id: string;
  kind: SpaceKind;
  name: string;
  owner_member_id: string | null;
  invite_code: string;
  invite_code_updated_at: string;
  recovery_code_hash: string | null;
  recovery_code_updated_at: string | null;
  created_at: string;
  deleted_at: string | null;
};

export type MemberRow = {
  id: string;
  ledger_id: string;
  device_id: string;
  nickname: string;
  role: Role;
  status: MemberStatus;
  was_revoked: number;
  requested_at: string;
  decided_at: string | null;
  decided_by_member_id: string | null;
  notify_records: number;
};

export type Vars = {
  /** 요청한 계정 (폰으로 로그인된 브라우저면 그 폰의 기기) */
  device: DeviceRow;
  /** 실제로 요청한 기기 (브라우저 자신). 폰 로그인이 아니면 device와 같다 */
  self: DeviceRow;
  ledger: LedgerRow;
  member: MemberRow;
};

export type AppEnv = { Bindings: Env; Variables: Vars };
