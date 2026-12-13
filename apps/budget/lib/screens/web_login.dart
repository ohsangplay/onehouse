import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:onehouse_core/onehouse_core.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../config.dart';
import '../theme.dart';

/// 웹(PC): 폰 앱 계정으로 로그인하는 칸.
///   ① 화면의 QR을 폰 앱 "PC 로그인 → QR 코드 찍기"로 찍고 폰에서 확인
///   ② 폰 앱 "PC 로그인 → 로그인 번호 받기"에 나온 6자리를 여기에 입력
/// 로그인되면 [onDone]
class WebLoginPanel extends StatefulWidget {
  const WebLoginPanel({super.key, required this.services, required this.onDone});

  final AppServices services;
  final VoidCallback onDone;

  @override
  State<WebLoginPanel> createState() => _WebLoginPanelState();
}

class _WebLoginPanelState extends State<WebLoginPanel> {
  ApiClient get _api => widget.services.api;

  String? _qr;
  String? _qrId;
  DateTime? _expires;
  String? _qrError;
  Timer? _poll;
  Timer? _tick;
  final _code = TextEditingController();
  bool _busy = false;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _newQr();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final exp = _expires;
      // 3분이 지나면 새 QR
      if (exp != null && DateTime.now().isAfter(exp) && !_done) {
        _newQr();
      } else {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    _tick?.cancel();
    _code.dispose();
    super.dispose();
  }

  Future<void> _newQr() async {
    _poll?.cancel();
    _expires = null;
    try {
      final res = await _api.post('/devices/web-login/qr');
      if (!mounted) return;
      setState(() {
        _qr = res['qr'] as String;
        _qrId = res['id'] as String;
        _expires = DateTime.parse(res['expires_at'] as String).toLocal();
        _qrError = null;
      });
      _poll = Timer.periodic(const Duration(seconds: 2), (_) => _check());
    } catch (e) {
      if (mounted) setState(() => _qrError = e is ApiException ? e.message : 'QR을 만들지 못했어요. 연결을 확인해 주세요.');
    }
  }

  Future<void> _check() async {
    final id = _qrId;
    if (id == null || _done) return;
    try {
      final res = await _api.get('/devices/web-login/qr/$id');
      if (res['status'] == 'done') _finish();
    } catch (_) {
      // 잠깐 끊겨도 다음 번에 다시
    }
  }

  Future<void> _submitCode() async {
    final code = _code.text.replaceAll(RegExp(r'\D'), '');
    if (code.length != 6 || _busy) return;
    setState(() => _busy = true);
    try {
      await _api.post('/devices/web-login/code/claim', {'code': code});
      _finish();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _finish() {
    if (_done) return;
    _done = true;
    _poll?.cancel();
    _tick?.cancel();
    widget.onDone();
  }

  String get _remaining {
    final exp = _expires;
    if (exp == null) return '';
    final left = exp.difference(DateTime.now());
    if (left.isNegative) return '0:00';
    return '${left.inMinutes}:${(left.inSeconds % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth >= 560;
      final steps = _steps();
      final qr = _qrBox();
      return wide
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [Expanded(child: steps), const SizedBox(width: 32), qr],
            )
          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [steps, const SizedBox(height: 24), qr]);
    });
  }

  Widget _steps() {
    Widget step(String n, String text) => Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Row(
            children: [
              Container(
                width: 26,
                height: 26,
                alignment: Alignment.center,
                decoration: const BoxDecoration(color: BudgetColors.primarySoft, shape: BoxShape.circle),
                child: Text(n,
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: BudgetColors.primary)),
              ),
              const SizedBox(width: 12),
              Expanded(child: Text(text, style: const TextStyle(fontSize: 15, height: 1.4))),
            ],
          ),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('폰 앱으로 로그인하고\nPC에서 그대로 쓰세요',
            style: TextStyle(fontSize: 28, height: 1.35, fontWeight: FontWeight.w800)),
        const SizedBox(height: 12),
        const Text(
          '폰 앱의 가계부가 모두 보이고, 여기서 쓴 내역은 가족 앱에도 바로 보여요. 회원가입은 필요 없어요.',
          style: TextStyle(fontSize: 15, height: 1.6, color: AppColors.textSecondary),
        ),
        const SizedBox(height: 20),
        step('1', '폰에서 한지붕 가계부 열기'),
        step('2', '내 가계부 화면 오른쪽 위 💻 "PC 로그인"'),
        step('3', '"QR 코드 찍기"로 오른쪽 QR을 찍기'),
        const SizedBox(height: 8),
        const Text('카메라가 안 되면 "로그인 번호 받기"를 눌러 나온 6자리를 입력하세요',
            style: TextStyle(fontSize: 13, color: AppColors.textSecondary)),
        const SizedBox(height: 8),
        Row(
          children: [
            SizedBox(
              width: 180,
              child: TextField(
                controller: _code,
                keyboardType: TextInputType.number,
                textAlign: TextAlign.center,
                maxLength: 6,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                style: const TextStyle(fontSize: 22, letterSpacing: 6, fontWeight: FontWeight.w700),
                decoration: const InputDecoration(hintText: '로그인 번호', counterText: '', hintStyle: TextStyle(letterSpacing: 0, fontSize: 15)),
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _submitCode(),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: _code.text.length == 6 && !_busy ? _submitCode : null,
              style: FilledButton.styleFrom(minimumSize: const Size(88, 52)),
              child: _busy
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('로그인'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _qrBox() {
    final qr = _qr;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 232,
          height: 232,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: AppColors.divider),
          ),
          child: _qrError != null
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_qrError!, textAlign: TextAlign.center, style: const TextStyle(color: AppColors.danger)),
                      TextButton(onPressed: _newQr, child: const Text('다시 만들기')),
                    ],
                  ),
                )
              : qr == null
                  ? const Center(child: CircularProgressIndicator())
                  : Semantics(
                      label: '로그인 QR 코드',
                      image: true,
                      child: QrImageView(data: qr, size: 200, backgroundColor: Colors.white, padding: EdgeInsets.zero),
                    ),
        ),
        const SizedBox(height: 10),
        Text(
          _expires == null ? ' ' : '$_remaining 뒤 새 QR로 바뀌어요',
          style: const TextStyle(fontSize: 13, color: AppColors.textSecondary),
        ),
      ],
    );
  }
}

/// 웹(PC) 첫 화면: 왼쪽 큰 칸에 폰 앱으로 로그인, 오른쪽에 앱 없이 쓰기(초대코드·새 가계부)
class WebStartView extends StatelessWidget {
  const WebStartView({
    super.key,
    required this.services,
    required this.onLoggedIn,
    required this.onJoin,
    required this.onCreate,
    this.privacyUrl,
  });

  final AppServices services;
  final VoidCallback onLoggedIn;
  final VoidCallback onJoin;
  final VoidCallback onCreate;
  final String? privacyUrl;

  @override
  Widget build(BuildContext context) {
    final side = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(24)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('앱이 없어도 괜찮아요', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              const Text(
                '가족에게 받은 초대코드로 참여하거나, 새 가계부를 만들어 이 브라우저에서만 쓸 수도 있어요.',
                style: TextStyle(fontSize: 14, height: 1.6, color: AppColors.textSecondary),
              ),
              const SizedBox(height: 16),
              FilledButton(onPressed: onJoin, child: const Text('초대코드로 참여하기')),
              const SizedBox(height: 10),
              OutlinedButton(onPressed: onCreate, child: const Text('새 가계부 만들기')),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(color: BudgetColors.primarySoft, borderRadius: BorderRadius.circular(20)),
          child: const Text(
            webPcLogin
                ? '공용 PC라면 다 쓰고 나서 꼭 로그아웃해 주세요. 폰 앱의 "PC 로그인"에서 로그인된 PC를 언제든 로그아웃시킬 수 있어요.'
                : '공용 PC라면 다 쓴 뒤 목록 아래 "연결 끊기"를 눌러 주세요.',
            style: TextStyle(fontSize: 13, height: 1.6, color: BudgetColors.primaryDark),
          ),
        ),
      ],
    );
    // 폰 앱 PC 로그인이 아직 스토어에 없으면 왼쪽 칸은 소개만
    final main = Container(
      padding: const EdgeInsets.all(36),
      decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(24)),
      child: webPcLogin
          ? WebLoginPanel(services: services, onDone: onLoggedIn)
          : const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('가족과 같이 쓰는 가계부,\nPC에서도 쓰세요',
                    style: TextStyle(fontSize: 28, height: 1.35, fontWeight: FontWeight.w800)),
                SizedBox(height: 12),
                Text(
                  '가족에게 받은 초대코드로 참여하면 같은 가계부를 PC에서 보고 쓸 수 있어요. 회원가입은 필요 없어요.',
                  style: TextStyle(fontSize: 15, height: 1.6, color: AppColors.textSecondary),
                ),
              ],
            ),
    );

    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(builder: (context, box) {
          final wide = box.maxWidth >= 960;
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 40),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1040),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(color: BudgetColors.primary, borderRadius: BorderRadius.circular(9)),
                          child: const Icon(Icons.house_outlined, color: Colors.white, size: 20),
                        ),
                        const SizedBox(width: 10),
                        const Text('한지붕 가계부', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(color: BudgetColors.primarySoft, borderRadius: BorderRadius.circular(999)),
                          child: const Text('PC 웹',
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: BudgetColors.primary)),
                        ),
                        const Spacer(),
                        if (privacyUrl != null)
                          TextButton(
                            onPressed: () => openExternal(context, privacyUrl!),
                            style: TextButton.styleFrom(minimumSize: const Size(0, 40)),
                            child: const Text('개인정보처리방침'),
                          ),
                      ],
                    ),
                    SizedBox(height: wide ? 56 : 24),
                    if (wide)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(flex: 13, child: main),
                          const SizedBox(width: 24),
                          Expanded(flex: 7, child: side),
                        ],
                      )
                    else ...[
                      main,
                      const SizedBox(height: 16),
                      side,
                    ],
                  ],
                ),
              ),
            ),
          );
        }),
      ),
    );
  }
}

/// 웹: 이미 이 브라우저로 쓰는 가계부가 있을 때 "폰 앱으로 로그인"을 누르면 여는 화면. 로그인되면 true
class WebLoginScreen extends StatelessWidget {
  const WebLoginScreen({super.key, required this.services});

  final AppServices services;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('폰 앱으로 로그인')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 40),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: Container(
              padding: const EdgeInsets.all(32),
              decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(24)),
              child: WebLoginPanel(services: services, onDone: () => Navigator.of(context).pop(true)),
            ),
          ),
        ),
      ),
    );
  }
}
