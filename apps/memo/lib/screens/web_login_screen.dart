import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:onehouse_core/onehouse_core.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../theme.dart';
import '../widgets/offline_banner.dart';

/// 웹(PC): 폰 앱 계정으로 로그인.
///   ① 화면의 QR을 폰 앱 "PC 로그인 → QR 찍기"로 찍고 폰에서 확인
///   ② 폰 앱 "PC 로그인 → 로그인 번호"에 나온 6자리를 여기에 입력
/// 로그인되면 true를 돌려준다 (부른 쪽이 목록을 새로 불러옴)
class WebLoginScreen extends StatefulWidget {
  const WebLoginScreen({super.key, required this.services});

  final AppServices services;

  @override
  State<WebLoginScreen> createState() => _WebLoginScreenState();
}

class _WebLoginScreenState extends State<WebLoginScreen> {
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
    } on ApiException catch (e) {
      if (mounted) showMessage(context, e.message);
    } catch (e) {
      if (mounted) showFailure(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _finish() {
    if (_done) return;
    _done = true;
    _poll?.cancel();
    if (mounted) Navigator.of(context).pop(true);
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
    return Scaffold(
      appBar: AppBar(title: const Text('폰 앱으로 로그인')),
      body: ReadableWidth(
        maxWidth: 820,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
          children: [
            const Text(
              '폰에서 쓰던 메모집을 이 브라우저에서 그대로 써요. 둘 중 편한 방법으로 로그인하세요.',
              style: TextStyle(fontSize: 15, color: AppColors.textSecondary, height: 1.5),
            ),
            const SizedBox(height: 20),
            LayoutBuilder(
              builder: (context, box) {
                final wide = box.maxWidth >= 640;
                final qr = _qrCard();
                final code = _codeCard();
                // (QR 위젯이 크기를 미리 잴 수 없어 IntrinsicHeight는 쓰지 않는다)
                return wide
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [Expanded(child: qr), const SizedBox(width: 16), Expanded(child: code)],
                      )
                    : Column(children: [qr, const SizedBox(height: 16), code]);
              },
            ),
            const SizedBox(height: 20),
            const Text(
              '· 로그인한 PC는 폰 앱의 "PC 로그인"에서 보고 로그아웃시킬 수 있어요.\n'
              '· 30일 동안 쓰지 않으면 자동으로 로그아웃돼요.\n'
              '· 공용 PC라면 다 쓴 뒤 메모집 목록 아래 "로그아웃"을 눌러 주세요.',
              style: TextStyle(fontSize: 13, color: AppColors.textSecondary, height: 1.7),
            ),
          ],
        ),
      ),
    );
  }

  Widget _card({required String step, required String title, required String desc, required Widget child}) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 24,
                height: 24,
                alignment: Alignment.center,
                decoration: const BoxDecoration(color: MemoColors.primary, shape: BoxShape.circle),
                child: Text(step, style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700)),
              ),
              const SizedBox(width: 8),
              Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            ],
          ),
          const SizedBox(height: 6),
          Text(desc, style: const TextStyle(fontSize: 14, color: AppColors.textSecondary, height: 1.5)),
          const SizedBox(height: 16),
          child,
        ],
      ),
    );
  }

  Widget _qrCard() {
    final qr = _qr;
    return _card(
      step: '1',
      title: 'QR 코드 찍기',
      desc: '폰 앱 → 메모집 목록 오른쪽 위 💻 "PC 로그인" → "QR 코드 찍기"로 아래 QR을 찍고 확인을 눌러요.',
      child: Center(
        child: _qrError != null
            ? Column(
                children: [
                  Text(_qrError!, style: const TextStyle(color: AppColors.danger)),
                  TextButton(onPressed: _newQr, child: const Text('다시 만들기')),
                ],
              )
            : qr == null
                ? const SizedBox(height: 220, child: Center(child: CircularProgressIndicator()))
                : Column(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        color: Colors.white,
                        child: QrImageView(data: qr, size: 200, backgroundColor: Colors.white),
                      ),
                      const SizedBox(height: 8),
                      Text('$_remaining 뒤 새 QR로 바뀌어요',
                          style: const TextStyle(fontSize: 13, color: AppColors.textSecondary)),
                    ],
                  ),
      ),
    );
  }

  Widget _codeCard() {
    return _card(
      step: '2',
      title: '로그인 번호 입력',
      desc: '폰 앱 → 💻 "PC 로그인" → "로그인 번호 받기"에 나온 6자리 번호를 입력해요. 카메라가 안 될 때 편해요.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _code,
            keyboardType: TextInputType.number,
            textAlign: TextAlign.center,
            maxLength: 6,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            style: const TextStyle(fontSize: 30, letterSpacing: 10, fontWeight: FontWeight.w700),
            decoration: const InputDecoration(
              hintText: '000000',
              hintStyle: TextStyle(color: Color(0xFFD5D9DE)),
              counterText: '',
            ),
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _submitCode(),
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _code.text.length == 6 && !_busy ? _submitCode : null,
            child: _busy
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('로그인'),
          ),
        ],
      ),
    );
  }
}
