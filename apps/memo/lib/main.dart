import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:onehouse_core/onehouse_core.dart';

import 'config.dart';
import 'screens/notebook_list_screen.dart';
import 'services/memo_services.dart';
import 'services/memo_store.dart';
import 'services/push.dart';
import 'theme.dart';
import 'widgets/ad_banner.dart';

/// CI 스크린샷용 빌드 (로컬 서버·토큰 인증)
const _e2e = bool.fromEnvironment('E2E');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 웹: 접근성 트리를 항상 켠다. 화면 읽기 프로그램, 브라우저를 쓰는 AI 비서(에이전트)가
  // 버튼·입력칸을 글자로 읽고 누를 수 있다 (Flutter 웹은 화면을 그림으로 그려서, 끄면 HTML에 글자가 없다)
  if (kIsWeb) WidgetsBinding.instance.ensureSemantics();
  // 웹 버전(운영): 같은 주소(api.ohsangplay.com/onehouse/memo/web)에서 열려서 서버가 심은 쿠키로 인증.
  // CI·로컬 웹 미리보기(E2E)는 서버 주소가 달라 쿠키를 못 쓰니 지금처럼 토큰을 쓴다
  const webCookie = kIsWeb && !_e2e;
  // 웹 표시 머리글은 미리보기에서도 붙인다 (PC 로그인 QR 등 웹 전용 기능 확인용. 인증은 토큰이 먼저)
  final api = ApiClient(baseUrl: AppConfig.apiBaseUrl, webCookie: kIsWeb);
  final app = AppServices(api: api, session: DeviceSession(api, webCookie: webCookie), space: memoSpace);
  final services = MemoServices(app: app, store: await MemoStore.open());
  // 푸시 알림 준비 (Firebase 설정이 없는 빌드·웹·테스트에서는 아무것도 안 함)
  Push.init();
  runApp(MemoApp(services: services));
}

class MemoApp extends StatefulWidget {
  const MemoApp({super.key, required this.services});

  final MemoServices services;

  @override
  State<MemoApp> createState() => _MemoAppState();
}

class _MemoAppState extends State<MemoApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 광고 SDK 준비 (웹·테스트에서는 아무것도 안 함)
    Ads.init();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 앱으로 돌아오면 연결을 바로 확인하고, 오프라인 체크가 남아 있으면 보낸다
    if (state == AppLifecycleState.resumed) {
      widget.services.network.check().then((online) {
        if (online) widget.services.flushChecks();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final services = widget.services;
    return MaterialApp(
      title: '한지붕 메모',
      debugShowCheckedModeBanner: false,
      scaffoldMessengerKey: Push.messengerKey,
      theme: buildTheme(MemoColors.primary),
      // 복사·붙여넣기 같은 기본 메뉴를 한국어로 (한지붕 가계부와 같음)
      locale: const Locale('ko', 'KR'),
      supportedLocales: const [Locale('ko', 'KR')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: BootstrapScreen(
        services: services.app,
        home: (_) {
          services.flushChecks();
          return NotebookListScreen(services: services);
        },
      ),
    );
  }
}
