import 'package:flutter/material.dart';
import 'package:onehouse_core/onehouse_core.dart';

/// 빌드할 때 API 주소를 바꿀 수 있다.
/// 로컬 서버로 테스트: flutter run --dart-define=API_BASE_URL=http://10.0.2.2:8787
class AppConfig {
  static const apiBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    // 운영 서버 (Cloudflare Workers, 한지붕 가계부·메모 공용)
    defaultValue: 'https://api.ohsangplay.com/onehouse/memo',
  );

  /// 웹(PC)에서 "폰 앱으로 로그인"(QR·로그인 번호)을 보여 줄지.
  /// 폰 앱 1.0.4(💻 PC 로그인)가 스토어에 나오기 전까지 운영 웹 빌드는 false로 둔다 (deploy.yml).
  /// false면 웹은 예전처럼 초대코드 참여·새 메모집만 보인다. 서버 기능은 켜져 있어 TestFlight 앱으로 시험할 수 있다
  static const _webPcLoginBuild = bool.fromEnvironment('WEB_PC_LOGIN', defaultValue: true);

  /// 꺼 둔 동안에도 주소에 ?pc=1 을 붙이면 보인다 (TestFlight 시험·앱 심사용: https://1h-memo.ohsangplay.com/?pc=1)
  static final webPcLogin = _webPcLoginBuild || Uri.base.queryParameters['pc'] == '1';

  /// 고치는 걸 멈추고 이만큼 지나면 자동 저장
  static const autosaveDelay = Duration(milliseconds: 2500);

  /// 메모를 연 동안 "보고 있어요" 신호·새 내용 확인 주기
  static const presenceInterval = Duration(seconds: 15);
}

/// 한지붕 메모의 공간 설정 (공통 화면 문구·API 주소)
const memoSpace = SpaceConfig(
  appName: '한지붕 메모',
  noun: '메모집',
  apiPath: '/notebooks',
  listKey: 'notebooks',
  tagline: '초대코드 하나로 가족과 함께 쓰는 메모장.',
  icon: Icons.sticky_note_2_outlined,
  nameHint: '예) 우리집 메모',
  ownerNicknameHint: '예) 아빠',
  memberNicknameHint: '예) 엄마',
  authorshipNote: '메모마다 누가 쓰고 고쳤는지 이 이름으로 표시돼요',
  // 초대 문구에 링크를 넣는다 → 서버 /join 페이지가 앱(onehouse-memo://join?code=…)을 열거나 스토어로 안내
  inviteLinkPath: '/join',
);

/// 초대 링크가 앱을 여는 주소: onehouse-memo://join?code=XXXX-XXXX
const inviteScheme = 'onehouse-memo';
