import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:onehouse_core/onehouse_core.dart';

import '../config.dart';
import 'pc_login_screen.dart';
import 'web_login_screen.dart';
import '../widgets/ad_banner.dart';
import '../services/memo_services.dart';
import '../services/push.dart';
import '../utils/time.dart';
import '../widgets/offline_banner.dart';
import 'notebook_screen.dart';

/// 내 메모집 목록. 없으면 시작 화면.
class NotebookListScreen extends StatefulWidget {
  const NotebookListScreen({super.key, required this.services});

  final MemoServices services;

  @override
  State<NotebookListScreen> createState() => _NotebookListScreenState();
}

class _NotebookListScreenState extends State<NotebookListScreen> {
  List<SpaceSummary>? _notebooks;
  String? _error;
  bool _pushRegistered = false;
  StreamSubscription<Map<String, dynamic>>? _pushSub;
  StreamSubscription<Uri>? _linkSub;

  /// 웹: 초대 페이지의 "PC·웹 브라우저에서 참여하기"로 들어온 코드 (?code=). 처음 한 번만 참여 화면을 연다
  String? _webInviteCode;
  String? _lastLinkCode;
  DateTime? _lastLinkAt;

  MemoServices get _s => widget.services;

  @override
  void initState() {
    super.initState();
    // 마지막으로 받은 목록을 먼저 보여주고 서버에서 새로 받는다
    final cached = _s.store.notebooks();
    if (cached != null) _notebooks = cached.map(SpaceSummary.fromJson).toList();
    _load();
    // 참여 요청·승인 알림이 오면 목록(참여 요청 수, 승인 대기)을 새로 받는다
    _pushSub = Push.events.listen((data) {
      if (!mounted) return;
      if (data['opened'] == 'true') {
        Push.takePendingOpen(); // 같은 알림으로 두 번 열지 않게
        _openFromPush(data);
      } else {
        _load();
      }
    });
    _listenInviteLinks();
    _webInviteCode = kIsWeb ? Uri.base.queryParameters['code'] : null;
  }

  @override
  void dispose() {
    _pushSub?.cancel();
    _linkSub?.cancel();
    super.dispose();
  }

  /// 초대 링크(onehouse-memo://join?code=…)로 열리면 참여 화면에 코드를 채워서 띄운다.
  /// 앱이 꺼져 있다가 링크로 켜진 경우(처음 링크)와 켜져 있을 때 받은 링크 모두.
  void _listenInviteLinks() {
    if (kIsWeb) return;
    try {
      final links = AppLinks();
      _linkSub = links.uriLinkStream.listen(_onLink, onError: (_) {});
      links.getInitialLink().then((uri) {
        if (uri != null) _onLink(uri);
      }).catchError((_) {});
    } catch (_) {
      // 링크 플러그인이 없는 환경(테스트 등)에서는 무시
    }
  }

  void _onLink(Uri uri) {
    // 폰 카메라로 PC 화면의 QR을 찍어 앱이 열린 경우: onehouse-memo://pc-login?r=…
    if (uri.scheme == inviteScheme && uri.host == 'pc-login' && !kIsWeb) {
      final id = uri.queryParameters['r'];
      if (id == null || id.isEmpty) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        Navigator.of(context).popUntil((route) => route.isFirst);
        _open(PcLoginScreen(services: _s, approveId: id));
      });
      return;
    }
    if (uri.scheme != inviteScheme || uri.host != 'join') return;
    final code = uri.queryParameters['code']?.trim();
    if (code == null || code.isEmpty) return;
    // 처음 링크가 스트림과 getInitialLink 양쪽으로 들어올 수 있어 한 번만 연다
    final now = DateTime.now();
    if (code == _lastLinkCode && _lastLinkAt != null && now.difference(_lastLinkAt!) < const Duration(seconds: 5)) {
      return;
    }
    _lastLinkCode = code;
    _lastLinkAt = now;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // 다른 화면이 열려 있으면 목록으로 돌아온 뒤 참여 화면을 연다
      Navigator.of(context).popUntil((route) => route.isFirst);
      _open(JoinScreen(services: _s.app, initialCode: code));
    });
  }

  /// 알림을 눌렀을 때: 참여 요청 → 그 메모집의 멤버 관리(방장·부방장), 승인 등 → 그 메모집
  Future<void> _openFromPush(Map<String, dynamic> data) async {
    if (data['type'] == 'web_login') {
      if (mounted) _open(PcLoginScreen(services: _s));
      return;
    }
    final spaceId = data['space_id'] as String?;
    if (spaceId == null) return;
    await _load();
    if (!mounted) return;
    final nb = _notebooks?.where((n) => n.id == spaceId).firstOrNull;
    if (nb == null || nb.isPending) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
    final role = nb.role ?? SpaceRole.member;
    if (data['type'] == 'join_request' && isManager(role)) {
      await _open(MembersScreen(services: _s.app, spaceId: nb.id, myMemberId: nb.memberId, myRole: role));
    } else {
      await _open(NotebookScreen(services: _s, notebook: nb));
    }
  }

  Future<void> _load({bool retried = false}) async {
    try {
      final res = await _s.api.get('/notebooks');
      final raw = (res['notebooks'] as List<dynamic>).cast<Map<String, dynamic>>();
      await _s.store.saveNotebooks(raw);
      if (!mounted) return;
      setState(() {
        _notebooks = raw.map(SpaceSummary.fromJson).toList();
        _error = null;
      });
      final webCode = _webInviteCode;
      if (webCode != null && webCode.isNotEmpty) {
        _webInviteCode = null;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _open(JoinScreen(services: _s.app, initialCode: webCode));
        });
      }
      // 앱이 꺼져 있다가 알림을 눌러 켜진 경우
      final pending = Push.takePendingOpen();
      if (pending != null) WidgetsBinding.instance.addPostFrameCallback((_) => _openFromPush(pending));
      // 메모집이 생긴 뒤(만들었거나 참여를 요청했을 때) 알림 권한을 묻고 토큰을 등록한다
      if (raw.isNotEmpty && !_pushRegistered) {
        _pushRegistered = true;
        Push.register(_s.api);
      }
    } on ApiException catch (e) {
      // 다른 기기로 이전된 토큰이면 새 기기 계정으로 다시 시작
      if (e.isUnauthorized && !retried) {
        await _s.app.session.reset();
        return _load(retried: true);
      }
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = errorMessage(e));
    }
  }

  Future<void> _open(Widget screen) async {
    await Navigator.of(context).push<Object?>(MaterialPageRoute(builder: (_) => screen));
    await _load();
  }

  Future<void> _cancelRequest(SpaceSummary nb) async {
    try {
      await _s.api.post('/notebooks/${nb.id}/cancel-request');
      await _load();
    } catch (e) {
      if (mounted) showFailure(context, e);
    }
  }

  /// 웹: 이 브라우저 연결 끊기 → 참여한 메모집에서 모두 나가고, 브라우저에 남은 메모·초안도 지운다
  /// 웹: 폰 앱 계정으로 로그인 (QR·로그인 번호)
  Future<void> _webLogin() async {
    if (!requireOnline(context, _s.network)) return;
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => WebLoginScreen(services: _s.app)),
    );
    if (ok != true || !mounted) return;
    await _afterWebLogin();
  }

  /// 웹: 폰 앱 계정으로 로그인된 뒤 — 이 브라우저가 따로 참여했던 메모집 캐시는 지우고 폰 계정으로 다시 불러온다
  Future<void> _afterWebLogin() async {
    await _s.store.clearAll();
    await _s.app.session.ensure();
    if (!mounted) return;
    setState(() => _notebooks = null);
    showMessage(context, '폰 앱 계정으로 로그인했어요.');
    await _load();
  }

  Future<void> _disconnectWeb() async {
    final linked = _s.app.session.webLinked;
    final ok = await confirmDialog(
      context,
      title: linked ? '이 PC에서 로그아웃할까요?' : '이 브라우저 연결을 끊을까요?',
      message: linked
          ? '메모집은 폰 앱에 그대로 있어요. 브라우저에 남은 메모는 지워요.\n다시 쓰려면 폰 앱으로 로그인하면 돼요.'
          : '이 브라우저로 참여한 메모집에서 모두 나가고, 브라우저에 남은 메모도 지워요.\n'
              '다시 쓰려면 초대코드로 참여를 요청하고 방장 승인을 받아야 해요.\n'
              '(폰 앱에서 쓰는 메모집은 그대로예요)',
      action: linked ? '로그아웃' : '연결 끊기',
      danger: true,
    );
    if (!ok || !mounted) return;
    if (!requireOnline(context, _s.network)) return;
    try {
      await _s.app.session.disconnectWeb();
      await _s.store.clearAll();
      await _s.app.session.ensure();
      if (!mounted) return;
      Navigator.of(context).popUntil((route) => route.isFirst);
      setState(() => _notebooks = null);
      showMessage(context, linked ? '이 PC에서 로그아웃했어요.' : '이 브라우저 연결을 끊었어요.');
      await _load();
    } on ApiException catch (e) {
      if (mounted) showMessage(context, e.message);
    } catch (e) {
      if (mounted) showFailure(context, e);
    }
  }

  void _guarded(Widget screen) {
    if (requireOnline(context, _s.network)) _open(screen);
  }

  @override
  Widget build(BuildContext context) {
    final notebooks = _notebooks;
    final app = _s.app;

    if (notebooks == null) {
      return Scaffold(
        body: Column(
          children: [
            SafeArea(bottom: false, child: OfflineBanner(network: _s.network, message: '오프라인이에요')),
            Expanded(
              child: Center(
                child: _error == null
                    ? const CircularProgressIndicator()
                    : TextButton(onPressed: _load, child: Text('$_error\n다시 시도', textAlign: TextAlign.center)),
              ),
            ),
          ],
        ),
      );
    }

    // 웹(PC) 첫 화면: 한지붕 가계부 웹과 같은 모양 (왼쪽 폰 앱으로 로그인 QR·번호, 오른쪽 앱 없이 쓰기)
    if (notebooks.isEmpty && kIsWeb && AppConfig.webPcLogin) {
      return WebStartView(
        services: app,
        privacyUrl: privacyUrl(app.api),
        onLoggedIn: _afterWebLogin,
        onJoin: () => _guarded(JoinScreen(services: app)),
        onCreate: () => _guarded(CreateSpaceScreen(services: app)),
      );
    }

    if (notebooks.isEmpty) {
      return StartView(
        space: app.space,
        privacyUrl: privacyUrl(app.api),
        onCreate: () => _guarded(CreateSpaceScreen(services: app)),
        onJoin: () => _guarded(JoinScreen(services: app)),
        // 웹은 브라우저마다 새 멤버로 참여한다 (기기 이전 없음)
        onTransfer: kIsWeb ? null : () => _guarded(TransferInScreen(services: app)),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('내 메모집'),
        centerTitle: false,
        actions: [
          // 폰: PC(웹)를 이 폰 계정으로 로그인시키기
          if (!kIsWeb)
            IconButton(
              tooltip: 'PC 로그인',
              icon: const Icon(Icons.computer_outlined),
              onPressed: () => _open(PcLoginScreen(services: _s)),
            ),
        ],
      ),
      body: ReadableWidth(child: Column(
        children: [
          OfflineBanner(network: _s.network),
          Expanded(
            child: RefreshIndicator(
              onRefresh: _load,
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                // 웹: 목록 맨 아래에 "이 브라우저 연결 끊기"
                itemCount: notebooks.length + (kIsWeb ? 1 : 0),
                separatorBuilder: (_, __) => const SizedBox(height: 12),
                itemBuilder: (context, i) {
                  if (i == notebooks.length) {
                    return _WebBrowserCard(
                      linked: app.session.webLinked,
                      onDisconnect: _disconnectWeb,
                      onPhoneLogin: _webLogin,
                    );
                  }
                  final nb = notebooks[i];
                  return nb.isPending
                      ? PendingCard(summary: nb, onRefresh: _load, onCancel: () => _cancelRequest(nb))
                      : _NotebookCard(
                          notebook: nb,
                          onTap: () => _open(NotebookScreen(services: _s, notebook: nb)),
                        );
                },
              ),
            ),
          ),
        ],
      )),
      bottomNavigationBar: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ReadableWidth(child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: OnlineBuilder(
            network: _s.network,
            builder: (context, online) => Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: online ? () => _open(JoinScreen(services: app)) : null,
                    child: const Text('코드로 참여'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton(
                    onPressed: online ? () => _open(CreateSpaceScreen(services: app)) : null,
                    child: const Text('새 메모집'),
                  ),
                ),
              ],
            ),
          ),
            )),
            // 광고가 없으면 아래 안전 영역만 차지한다
            const AdBanner(),
          ],
        ),
    );
  }
}

class _NotebookCard extends StatelessWidget {
  const _NotebookCard({required this.notebook, required this.onTap});

  final SpaceSummary notebook;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final role = notebook.role;
    final pending = notebook.pendingCount ?? 0;
    final memoCount = (notebook.raw['memo_count'] as num?)?.toInt() ?? 0;
    final last = DateTime.tryParse(notebook.raw['last_updated_at'] as String? ?? '');
    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      notebook.name,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                    ),
                  ),
                  if (role != null) ...[const SizedBox(width: 8), RoleBadge(role)],
                ],
              ),
              const SizedBox(height: 14),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Text(
                      '멤버 ${notebook.memberCount ?? 0}명${pending > 0 ? ' · 요청 $pending건' : ''}',
                      style: const TextStyle(fontSize: 14, color: AppColors.textSecondary),
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text('메모 $memoCount개', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                      if (last != null)
                        Text('${relativeTime(last)} 수정',
                            style: const TextStyle(fontSize: 13, color: AppColors.textSecondary)),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 웹: 이 브라우저로 쓰고 있다는 안내 + 연결 끊기 버튼 (메모집 목록 맨 아래)
class _WebBrowserCard extends StatelessWidget {
  const _WebBrowserCard({required this.linked, required this.onDisconnect, required this.onPhoneLogin});

  /// 폰 앱 계정으로 로그인된 브라우저
  final bool linked;
  final VoidCallback onDisconnect;
  final VoidCallback onPhoneLogin;

  @override
  Widget build(BuildContext context) {
    final small = ButtonStyle(
      // 앱 테마의 버튼은 꽉 찬 폭이라 여기서는 글자 폭만큼
      minimumSize: const WidgetStatePropertyAll(Size(0, 40)),
      padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 14, vertical: 10)),
      shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
    );
    final logout = OutlinedButton.icon(
      onPressed: onDisconnect,
      icon: const Icon(Icons.logout, size: 18),
      label: Text(linked ? '로그아웃' : '연결 끊기'),
      style: small.merge(OutlinedButton.styleFrom(
        foregroundColor: AppColors.danger,
        side: const BorderSide(color: AppColors.danger),
      )),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Container(
        padding: const EdgeInsets.fromLTRB(18, 16, 16, 16),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.divider),
        ),
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          runSpacing: 12,
          spacing: 12,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(linked ? Icons.phonelink_lock_outlined : Icons.computer_outlined, color: AppColors.textSecondary),
                const SizedBox(width: 12),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      linked ? '폰 앱 계정으로 로그인됨' : '이 브라우저에서 쓰는 중',
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      linked
                          ? '공용 PC라면 다 쓴 뒤 로그아웃해 주세요'
                          : AppConfig.webPcLogin
                              ? '폰에서 쓰던 메모집은 "폰 앱으로 로그인"으로 열어요'
                              : '공용 PC라면 다 쓴 뒤 연결을 끊어 주세요',
                      style: const TextStyle(fontSize: 13, color: AppColors.textSecondary),
                    ),
                  ],
                ),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!linked && AppConfig.webPcLogin) ...[
                  FilledButton.icon(
                    onPressed: onPhoneLogin,
                    icon: const Icon(Icons.qr_code_2, size: 18),
                    label: const Text('폰 앱으로 로그인'),
                    style: small,
                  ),
                  const SizedBox(width: 8),
                ],
                logout,
              ],
            ),
          ],
        ),
      ),
    );
  }
}
