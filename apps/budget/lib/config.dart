import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:onehouse_core/onehouse_core.dart';

/// 빌드할 때 API 주소를 바꿀 수 있다.
/// 로컬 서버로 테스트: flutter run --dart-define=API_BASE_URL=http://10.0.2.2:8787
class AppConfig {
  static const apiBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    // 운영 서버 (Cloudflare Workers, 한지붕 가계부·메모 공용)
    defaultValue: 'https://api.ohsangplay.com/onehouse/budget',
  );
}

/// 한지붕 가계부의 공간 설정 (공통 화면 문구·API 주소)
const budgetSpace = SpaceConfig(
  appName: '한지붕 가계부',
  noun: '가계부',
  apiPath: '/ledgers',
  listKey: 'ledgers',
  tagline: '초대코드 하나로 가족과 함께 쓰는 가계부.',
  icon: Icons.house_outlined,
  nameHint: '예) 우리집 생활비',
  ownerNicknameHint: '예) 아빠',
  memberNicknameHint: '예) 엄마',
  authorshipNote: '내역마다 누가 썼는지 이 이름으로 표시돼요',
  // 초대 문구에 링크를 넣는다 → 서버 /join 페이지가 앱(onehouse-budget://join?code=…)을 열거나 스토어로 안내
  inviteLinkPath: '/join',
);

/// 초대 링크가 앱을 여는 주소: onehouse-budget://join?code=XXXX-XXXX (scripts/flutter_platforms.sh가 등록)
const inviteScheme = 'onehouse-budget';

/// 웹 버전 화면(PC 첫 화면·왼쪽 목록·로그인/로그아웃)을 쓰는지.
/// CI 앱 화면 테스트·스토어 스크린샷(E2E)은 웹으로 돌려도 폰 앱 화면 그대로, WEB_UI를 켜면 웹 화면
const webUi = kIsWeb && (!bool.fromEnvironment('E2E') || bool.fromEnvironment('WEB_UI'));
