import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:onehouse_core/onehouse_core.dart';

import '../services/memo_services.dart';
import '../theme.dart';
import '../utils/time.dart';
import '../widgets/offline_banner.dart';

/// 폰: PC(웹 1h-memo.ohsangplay.com)를 이 폰 계정으로 로그인시키기.
///   ① PC 화면의 QR 찍기 → 어떤 PC인지 확인 → 로그인
///   ② 6자리 로그인 번호 받기 → PC에 입력
///   ③ 로그인된 PC 목록 · 로그아웃시키기
/// [approveId]: 폰 카메라로 QR을 찍어 앱이 열렸을 때(onehouse-memo://pc-login?r=…) 바로 확인 창을 띄운다
class PcLoginScreen extends StatefulWidget {
  const PcLoginScreen({super.key, required this.services, this.approveId});

  final MemoServices services;
  final String? approveId;

  @override
  State<PcLoginScreen> createState() => _PcLoginScreenState();
}

class _PcLoginScreenState extends State<PcLoginScreen> {
  ApiClient get _api => widget.services.app.api;

  List<Map<String, dynamic>>? _browsers;
  String? _code;
  String? _codeId;
  DateTime? _codeExpires;
  Timer? _tick;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _loadBrowsers();
    final id = widget.approveId;
    if (id != null) WidgetsBinding.instance.addPostFrameCallback((_) => _approve(id));
  }

  @override
  void dispose() {
    _tick?.cancel();
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _loadBrowsers() async {
    try {
      final res = await _api.get('/devices/web-links');
      if (!mounted) return;
      setState(() => _browsers = (res['browsers'] as List<dynamic>).cast<Map<String, dynamic>>());
    } catch (_) {
      if (mounted) setState(() => _browsers ??= []);
    }
  }

  // ① QR

  Future<void> _scan() async {
    final raw = await Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => const _QrScanScreen()));
    if (raw == null || !mounted) return;
    final uri = Uri.tryParse(raw);
    final id = uri != null && uri.scheme == 'onehouse-memo' && uri.host == 'pc-login' ? uri.queryParameters['r'] : null;
    if (id == null || id.isEmpty) {
      showMessage(context, '한지붕 메모 PC 로그인 QR이 아니에요. 1h-memo.ohsangplay.com 화면의 QR을 찍어 주세요.');
      return;
    }
    await _approve(id);
  }

  Future<void> _approve(String id) async {
    if (!requireOnline(context, widget.services.network)) return;
    try {
      final info = await _api.get('/devices/web-login/qr/$id/info');
      if (!mounted) return;
      if (info['status'] != 'pending') {
        showMessage(context, info['status'] == 'done' ? '이미 로그인에 쓴 QR이에요.' : 'QR 유효 시간이 지났어요. PC에서 새 QR을 띄워 주세요.');
        return;
      }
      final ok = await confirmDialog(
        context,
        title: '이 PC에서 로그인할까요?',
        message: '${info['label']}\n\n이 폰의 메모집을 그 PC에서 그대로 보고 고칠 수 있게 돼요. 본인이 띄운 QR이 맞는지 확인해 주세요.',
        action: '로그인',
      );
      if (!ok || !mounted) return;
      await _api.post('/devices/web-login/qr/$id/approve');
      if (!mounted) return;
      showMessage(context, 'PC에서 로그인했어요.');
      _loadBrowsers();
    } on ApiException catch (e) {
      if (mounted) showMessage(context, e.message);
    } catch (e) {
      if (mounted) showFailure(context, e);
    }
  }

  // ② 로그인 번호

  Future<void> _newCode() async {
    if (!requireOnline(context, widget.services.network)) return;
    try {
      final res = await _api.post('/devices/web-login/code');
      if (!mounted) return;
      setState(() {
        _code = res['code'] as String;
        _codeId = res['id'] as String;
        _codeExpires = DateTime.parse(res['expires_at'] as String).toLocal();
      });
      _tick?.cancel();
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        final exp = _codeExpires;
        if (exp != null && DateTime.now().isAfter(exp)) {
          _stopCode();
        } else {
          setState(() {});
        }
      });
      _poll?.cancel();
      _poll = Timer.periodic(const Duration(seconds: 3), (_) => _checkCode());
    } on ApiException catch (e) {
      if (mounted) showMessage(context, e.message);
    } catch (e) {
      if (mounted) showFailure(context, e);
    }
  }

  Future<void> _checkCode() async {
    final id = _codeId;
    if (id == null) return;
    try {
      final res = await _api.get('/devices/web-login/code/$id');
      if (res['status'] == 'done' && mounted) {
        _stopCode();
        showMessage(context, '${res['label'] ?? 'PC'}에서 로그인했어요.');
        _loadBrowsers();
      }
    } catch (_) {}
  }

  void _stopCode() {
    _tick?.cancel();
    _poll?.cancel();
    if (mounted) {
      setState(() {
        _code = null;
        _codeId = null;
        _codeExpires = null;
      });
    }
  }

  String get _remaining {
    final exp = _codeExpires;
    if (exp == null) return '';
    final left = exp.difference(DateTime.now());
    if (left.isNegative) return '0:00';
    return '${left.inMinutes}:${(left.inSeconds % 60).toString().padLeft(2, '0')}';
  }

  // ③ 로그인된 PC

  Future<void> _logout(Map<String, dynamic> b) async {
    final ok = await confirmDialog(
      context,
      title: '이 PC를 로그아웃시킬까요?',
      message: '${b['label']}\n그 PC에서는 다시 로그인해야 메모를 볼 수 있어요.',
      action: '로그아웃',
      danger: true,
    );
    if (!ok || !mounted) return;
    try {
      await _api.delete('/devices/web-links/${b['id']}');
      _loadBrowsers();
    } on ApiException catch (e) {
      if (mounted) showMessage(context, e.message);
    } catch (e) {
      if (mounted) showFailure(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final code = _code;
    final browsers = _browsers;
    return Scaffold(
      appBar: AppBar(title: const Text('PC 로그인')),
      body: ReadableWidth(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
          children: [
            const Text(
              'PC 브라우저에서 1h-memo.ohsangplay.com 을 열고 "폰 앱으로 로그인"을 누르면, 이 폰의 메모집을 PC에서 그대로 쓸 수 있어요.',
              style: TextStyle(fontSize: 14, color: AppColors.textSecondary, height: 1.6),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: _scan,
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('QR 코드 찍기'),
            ),
            const SizedBox(height: 12),
            if (code == null)
              OutlinedButton.icon(
                onPressed: _newCode,
                icon: const Icon(Icons.pin_outlined),
                label: const Text('로그인 번호 받기'),
              )
            else
              Container(
                padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
                decoration: BoxDecoration(
                  color: MemoColors.soft,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Column(
                  children: [
                    const Text('PC에 이 번호를 입력하세요', style: TextStyle(fontSize: 14, color: AppColors.textSecondary)),
                    const SizedBox(height: 8),
                    SelectableText(
                      '${code.substring(0, 3)} ${code.substring(3)}',
                      style: const TextStyle(
                        fontSize: 40,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 6,
                        color: MemoColors.primary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text('$_remaining 남음 · 한 번만 쓸 수 있어요',
                        style: const TextStyle(fontSize: 13, color: AppColors.textSecondary)),
                    TextButton(onPressed: _stopCode, child: const Text('닫기')),
                  ],
                ),
              ),
            const SizedBox(height: 28),
            Row(
              children: [
                const Text('로그인된 PC', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                const Spacer(),
                IconButton(tooltip: '새로고침', onPressed: _loadBrowsers, icon: const Icon(Icons.refresh, size: 20)),
              ],
            ),
            const SizedBox(height: 4),
            if (browsers == null)
              const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()))
            else if (browsers.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text('아직 없어요.', style: TextStyle(color: AppColors.textSecondary)),
              )
            else
              for (final b in browsers)
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.divider),
                  ),
                  child: ListTile(
                    leading: const Icon(Icons.computer_outlined),
                    title: Text(b['label'] as String),
                    subtitle: Text('마지막 사용 ${relativeTime(DateTime.parse(b['last_seen_at'] as String))}'),
                    trailing: TextButton(
                      onPressed: () => _logout(b),
                      style: TextButton.styleFrom(foregroundColor: AppColors.danger, minimumSize: const Size(0, 36)),
                      child: const Text('로그아웃'),
                    ),
                  ),
                ),
            const SizedBox(height: 8),
            const Text(
              '30일 동안 쓰지 않은 PC는 자동으로 로그아웃돼요. 모르는 PC가 있으면 바로 로그아웃시켜 주세요.',
              style: TextStyle(fontSize: 13, color: AppColors.textSecondary, height: 1.5),
            ),
          ],
        ),
      ),
    );
  }
}

/// QR 찍기 화면 (찍히면 그 글자를 돌려준다)
class _QrScanScreen extends StatefulWidget {
  const _QrScanScreen();

  @override
  State<_QrScanScreen> createState() => _QrScanScreenState();
}

class _QrScanScreenState extends State<_QrScanScreen> {
  final _controller = MobileScannerController(formats: const [BarcodeFormat.qrCode]);
  bool _found = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: const Text('PC 화면의 QR 찍기'),
      ),
      body: Stack(
        children: [
          MobileScanner(
            controller: _controller,
            onDetect: (capture) {
              if (_found) return;
              final value = capture.barcodes.map((b) => b.rawValue).whereType<String>().firstOrNull;
              if (value == null) return;
              _found = true;
              Navigator.of(context).pop(value);
            },
          ),
          Center(
            child: Container(
              width: 240,
              height: 240,
              decoration: BoxDecoration(
                border: Border.all(color: Colors.white, width: 3),
                borderRadius: BorderRadius.circular(20),
              ),
            ),
          ),
          const Positioned(
            left: 24,
            right: 24,
            bottom: 48,
            child: Text(
              'PC 화면의 QR이 네모 안에 들어오게 비춰 주세요\n카메라가 안 켜지면 설정에서 카메라 권한을 켜거나 "로그인 번호 받기"를 써 주세요',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white, fontSize: 15),
            ),
          ),
        ],
      ),
    );
  }
}
