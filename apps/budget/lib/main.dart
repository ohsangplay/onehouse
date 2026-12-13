import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:onehouse_core/onehouse_core.dart';

import 'config.dart';
import 'screens/ledger_list_screen.dart';
import 'services/push.dart';
import 'theme.dart';
import 'widgets/ad_banner.dart';

/// CI 스크린샷용: 웹에서 버튼·입력창을 접근성 트리로 찾을 수 있게 켠다.
const _e2e = bool.fromEnvironment('E2E');

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // 웹: 접근성 트리를 항상 켠다. 화면 읽기 프로그램, 브라우저를 쓰는 AI 비서(에이전트)가
  // 버튼·입력칸을 글자로 읽고 누를 수 있다 (앱 E2E 테스트도 이것으로 버튼을 찾는다)
  if (kIsWeb) WidgetsBinding.instance.ensureSemantics();
  // 광고 SDK는 기다리지 않고 뒤에서 초기화 (첫 화면을 늦추지 않게)
  Ads.init();
  // 푸시 알림 (Firebase 설정이 들어간 빌드에서만)
  Push.init();
  // 웹 버전(운영 1h-budget.ohsangplay.com): 같은 주소의 /api 에서 서버가 심은 쿠키로 인증.
  // CI·로컬 웹 미리보기(E2E)는 서버 주소가 달라 쿠키를 못 쓰니 앱처럼 토큰을 쓴다
  const webCookie = kIsWeb && !_e2e;
  // 웹 화면 미리보기(E2E + WEB_UI)는 토큰을 쓰면서 웹 표시 머리글만 붙인다 (PC 로그인 QR 만들기 등)
  final api = ApiClient(baseUrl: AppConfig.apiBaseUrl, webCookie: webCookie || webUi);
  final services = AppServices(api: api, session: DeviceSession(api, webCookie: webCookie), space: budgetSpace);
  runApp(BudgetApp(services: services));
}

class BudgetApp extends StatelessWidget {
  const BudgetApp({super.key, required this.services});

  final AppServices services;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '한지붕 가계부',
      debugShowCheckedModeBanner: false,
      scaffoldMessengerKey: Push.messengerKey,
      theme: buildTheme(BudgetColors.primary),
      // 날짜 고르기 등 기본 위젯을 한국어로
      locale: const Locale('ko', 'KR'),
      supportedLocales: const [Locale('ko', 'KR')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: BootstrapScreen(
        services: services,
        home: (_) => LedgerListScreen(services: services),
      ),
    );
  }
}
