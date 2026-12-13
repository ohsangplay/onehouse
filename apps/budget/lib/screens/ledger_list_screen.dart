import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import 'package:onehouse_core/onehouse_core.dart';

import '../models/ledger_summary.dart';
import '../utils/format.dart';
import '../config.dart';
import '../services/push.dart';
import '../widgets/ad_banner.dart';
import 'ledger_home_screen.dart';
import 'pc_login_screen.dart';
import 'web_login.dart';

class LedgerListScreen extends StatefulWidget {
  const LedgerListScreen({super.key, required this.services});

  final AppServices services;

  @override
  State<LedgerListScreen> createState() => _LedgerListScreenState();
}

class _LedgerListScreenState extends State<LedgerListScreen> {
  List<LedgerSummary>? _ledgers;
  String? _error;
  bool _pushRegistered = false;
  StreamSubscription<Map<String, dynamic>>? _pushSub;
  StreamSubscription<Uri>? _linkSub;
  String? _lastLinkCode;
  DateTime? _lastLinkAt;
  /// 링크로 받은 초대 코드: 목록을 처음 불러온 뒤(첫 화면이 자리 잡은 뒤)에 참여 화면을 연다
  String? _pendingInviteCode;

  /// 넓은 화면(PC 웹)에서 오른쪽에 열어 둔 가계부
  String? _selectedId;

  @override
  void initState() {
    super.initState();
    _load();
    // 참여 요청·승인 알림이 오면 목록(대기 수·새 가계부)을 새로 고친다
    _pushSub = Push.events.listen((data) {
      if (!mounted) return;
      if (data['opened'] == 'true') {
        _openFromPush(data);
      } else {
        _load();
      }
    });
    _listenInviteLinks();
    // 웹: 초대 페이지의 "PC·웹 브라우저에서 참여하기" → 1h-budget.ohsangplay.com/?code=…
    final webCode = webUi ? Uri.base.queryParameters['code']?.trim() : null;
    if (webCode != null && webCode.isNotEmpty) _pendingInviteCode = webCode;
  }

  @override
  void dispose() {
    _pushSub?.cancel();
    _linkSub?.cancel();
    super.dispose();
  }

  /// 알림을 눌렀을 때: 참여 요청 → 그 가계부의 멤버 관리, 그 밖(승인·내역) → 그 가계부, 새 PC 로그인 → PC 로그인
  Future<void> _openFromPush(Map<String, dynamic> data) async {
    if (data['type'] == 'web_login') {
      if (mounted) _open(PcLoginScreen(services: widget.services));
      return;
    }
    final spaceId = data['space_id'] as String?;
    if (spaceId == null) return;
    await _load();
    if (!mounted) return;
    final ledger = _ledgers?.where((l) => l.id == spaceId).firstOrNull;
    if (ledger == null || ledger.isPending) return;
    // 이미 다른 화면이 열려 있으면 목록으로 돌아온 뒤 연다
    Navigator.of(context).popUntil((route) => route.isFirst);
    final role = ledger.role ?? SpaceRole.member;
    if (data['type'] == 'join_request' && isManager(role)) {
      await _open(MembersScreen(
        services: widget.services,
        spaceId: ledger.id,
        myMemberId: ledger.memberId,
        myRole: role,
      ));
    } else {
      await _open(LedgerHomeScreen(services: widget.services, ledger: ledger));
    }
  }

  /// 초대 링크(onehouse-budget://join?code=…)로 열리면 참여 화면에 코드를 채워서 띄운다.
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
    // 폰 카메라로 PC 화면의 QR을 찍어 앱이 열린 경우: onehouse-budget://pc-login?r=…
    if (uri.scheme == inviteScheme && uri.host == 'pc-login' && !kIsWeb) {
      final id = uri.queryParameters['r'];
      if (id == null || id.isEmpty) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        Navigator.of(context).popUntil((route) => route.isFirst);
        _open(PcLoginScreen(services: widget.services, approveId: id));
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
    _pendingInviteCode = code;
    // 앱이 막 켜진 경우엔 목록을 불러온 뒤 _load에서 연다
    if (_ledgers != null || _error != null) _openPendingInvite();
  }

  void _openPendingInvite() {
    final code = _pendingInviteCode;
    if (code == null) return;
    _pendingInviteCode = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // 다른 화면이 열려 있으면 목록으로 돌아온 뒤 연다
      Navigator.of(context).popUntil((route) => route.isFirst);
      _open(JoinScreen(services: widget.services, initialCode: code));
    });
  }

  Future<void> _load({bool retried = false}) async {
    try {
      final res = await widget.services.api.get('/ledgers');
      final items = (res['ledgers'] as List<dynamic>)
          .map((e) => LedgerSummary.fromJson(e as Map<String, dynamic>))
          .toList();
      if (!mounted) return;
      setState(() {
        _ledgers = items;
        _error = null;
      });
      // 앱이 꺼져 있다가 알림을 눌러 켜진 경우
      final pending = Push.takePendingOpen();
      if (pending != null) WidgetsBinding.instance.addPostFrameCallback((_) => _openFromPush(pending));
      // 앱이 꺼져 있다가 초대 링크로 켜진 경우
      _openPendingInvite();
      // 가계부가 생긴 뒤에 알림 권한을 묻는다 (처음 켜자마자 묻지 않게)
      if (items.isNotEmpty && !_pushRegistered) {
        _pushRegistered = true;
        Push.register(widget.services.api);
      }
    } on ApiException catch (e) {
      // 다른 기기로 이전된 토큰이면 새 기기 계정으로 다시 시작
      if (e.isUnauthorized && !retried) {
        await widget.services.session.reset();
        return _load(retried: true);
      }
      if (!mounted) return;
      setState(() => _error = e.message);
      _openPendingInvite();
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e is OfflineException ? e.message : '목록을 불러오지 못했어요.');
      _openPendingInvite();
    }
  }

  Future<void> _open(Widget screen) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(builder: (_) => screen),
    );
    if (changed == true) await _load();
  }

  /// 웹: 폰 앱 계정으로 로그인됐을 때 → 폰 계정의 가계부로 다시 불러온다
  Future<void> _afterWebLogin() async {
    await widget.services.session.ensure();
    if (!mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
    setState(() {
      _ledgers = null;
      _selectedId = null;
    });
    showMessage(context, '폰 앱 계정으로 로그인했어요.');
    await _load();
  }

  /// 웹: 이 브라우저로 가계부가 있을 때 "폰 앱으로 로그인"
  Future<void> _webLogin() async {
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => WebLoginScreen(services: widget.services)),
    );
    if (ok == true) await _afterWebLogin();
  }

  /// 웹: 폰 계정으로 로그인한 PC면 로그아웃, 따로 참여한 브라우저면 참여한 가계부에서 모두 나가기
  Future<void> _disconnectWeb() async {
    final linked = widget.services.session.webLinked;
    final ok = await confirmDialog(
      context,
      title: linked ? '이 PC에서 로그아웃할까요?' : '이 브라우저 연결을 끊을까요?',
      message: linked
          ? '가계부는 폰 앱에 그대로 있어요. 다시 쓰려면 폰 앱으로 로그인하면 돼요.'
          : '이 브라우저로 참여한 가계부에서 모두 나가요.\n'
              '다시 쓰려면 초대코드로 참여를 요청하고 방장 승인을 받아야 해요.\n'
              '(폰 앱에서 쓰는 가계부는 그대로예요)',
      action: linked ? '로그아웃' : '연결 끊기',
      danger: true,
    );
    if (!ok || !mounted) return;
    try {
      await widget.services.session.disconnectWeb();
      await widget.services.session.ensure();
      if (!mounted) return;
      Navigator.of(context).popUntil((route) => route.isFirst);
      setState(() {
        _ledgers = null;
        _selectedId = null;
      });
      showMessage(context, linked ? '이 PC에서 로그아웃했어요.' : '이 브라우저 연결을 끊었어요.');
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _cancelRequest(LedgerSummary ledger) async {
    try {
      await widget.services.api.post('/ledgers/${ledger.id}/cancel-request');
      await _load();
    } catch (e) {
      if (!mounted) return;
      showError(context, e);
    }
  }

  /// PC 웹 넓은 화면: 왼쪽 가계부 목록, 오른쪽 고른 가계부
  Widget _wide(List<LedgerSummary> ledgers) {
    final services = widget.services;
    final open = ledgers.where((l) => !l.isPending).toList();
    var selected = open.where((l) => l.id == _selectedId).firstOrNull;
    selected ??= open.firstOrNull;
    return Scaffold(
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            width: 280,
            decoration: const BoxDecoration(
              color: AppColors.surface,
              border: Border(right: BorderSide(color: AppColors.divider)),
            ),
            child: SafeArea(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Padding(
                    padding: EdgeInsets.fromLTRB(20, 20, 20, 12),
                    child: Text('내 가계부', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
                  ),
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      children: [
                        for (final l in ledgers)
                          l.isPending
                              ? Padding(
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: PendingCard(
                                    summary: l.toSpaceSummary(),
                                    onRefresh: _load,
                                    onCancel: () => _cancelRequest(l),
                                  ),
                                )
                              : _SideItem(
                                  ledger: l,
                                  selected: l.id == selected?.id,
                                  onTap: () => setState(() => _selectedId = l.id),
                                ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => _open(JoinScreen(services: services)),
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(0, 44),
                              padding: const EdgeInsets.symmetric(horizontal: 8),
                              textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
                            ),
                            child: const Text('코드로 참여', maxLines: 1),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => _open(CreateSpaceScreen(services: services)),
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(0, 44),
                              padding: const EdgeInsets.symmetric(horizontal: 8),
                              textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
                            ),
                            child: const Text('새 가계부', maxLines: 1),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1, color: AppColors.divider),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              services.session.webLinked ? Icons.phonelink_lock_outlined : Icons.computer_outlined,
                              size: 18,
                              color: AppColors.textSecondary,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              services.session.webLinked ? '폰 앱 계정으로 로그인됨' : '이 브라우저에서 쓰는 중',
                              style: const TextStyle(fontSize: 13, color: AppColors.textSecondary),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            if (!services.session.webLinked && webPcLogin)
                              TextButton.icon(
                                onPressed: _webLogin,
                                icon: const Icon(Icons.qr_code_2, size: 18),
                                label: const Text('폰 앱으로 로그인'),
                                style: TextButton.styleFrom(minimumSize: const Size(0, 40)),
                              ),
                            const Spacer(),
                            TextButton(
                              onPressed: _disconnectWeb,
                              style: TextButton.styleFrom(foregroundColor: AppColors.danger, minimumSize: const Size(0, 40)),
                              child: Text(services.session.webLinked ? '로그아웃' : '연결 끊기'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: selected == null
                ? const Center(
                    child: Text('참여 승인을 기다리는 중이에요',
                        style: TextStyle(fontSize: 15, color: AppColors.textSecondary)),
                  )
                : LedgerHomeScreen(
                    key: ValueKey(selected.id),
                    services: services,
                    ledger: selected,
                    embedded: true,
                    onChanged: _load,
                  ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ledgers = _ledgers;
    final services = widget.services;

    if (ledgers == null) {
      return Scaffold(
        body: Center(
          child: _error == null
              ? const CircularProgressIndicator()
              : TextButton(onPressed: _load, child: Text('$_error\n다시 시도', textAlign: TextAlign.center)),
        ),
      );
    }

    if (ledgers.isEmpty && webUi) {
      return WebStartView(
        services: services,
        privacyUrl: privacyUrl(services.api),
        onLoggedIn: _afterWebLogin,
        onJoin: () => _open(JoinScreen(services: services)),
        onCreate: () => _open(CreateSpaceScreen(services: services)),
      );
    }

    if (ledgers.isEmpty) {
      return StartView(
        space: services.space,
        privacyUrl: privacyUrl(services.api),
        onCreate: () => _open(CreateSpaceScreen(services: services)),
        onJoin: () => _open(JoinScreen(services: services)),
        onTransfer: () => _open(TransferInScreen(services: services)),
      );
    }

    if (webUi && MediaQuery.sizeOf(context).width >= 1000) return _wide(ledgers);

    return Scaffold(
      appBar: AppBar(
        title: const Text('내 가계부'),
        centerTitle: false,
        actions: [
          // 폰: PC(웹)를 이 폰 계정으로 로그인시키기
          if (!kIsWeb || phonePreview)
            IconButton(
              tooltip: 'PC 로그인',
              icon: const Icon(Icons.computer_outlined),
              onPressed: () => _open(PcLoginScreen(services: services)),
            ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView.separated(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          itemCount: ledgers.length + (webUi ? 1 : 0),
          separatorBuilder: (_, __) => const SizedBox(height: 12),
          itemBuilder: (context, i) {
            if (i == ledgers.length) {
              return _WebBrowserCard(
                linked: services.session.webLinked,
                onDisconnect: _disconnectWeb,
                onPhoneLogin: webPcLogin ? _webLogin : null,
              );
            }
            final ledger = ledgers[i];
            return ledger.isPending
                ? PendingCard(
                    summary: ledger.toSpaceSummary(),
                    onRefresh: _load,
                    onCancel: () => _cancelRequest(ledger),
                  )
                : _LedgerCard(
                    ledger: ledger,
                    onTap: () => _open(LedgerHomeScreen(services: services, ledger: ledger)),
                  );
          },
        ),
      ),
      // 버튼 아래에 광고 배너 (아래 안전 영역은 배너가 챙긴다)
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => _open(JoinScreen(services: services)),
                    child: const Text('코드로 참여'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton(
                    onPressed: () => _open(CreateSpaceScreen(services: services)),
                    child: const Text('새 가계부'),
                  ),
                ),
              ],
            ),
          ),
          const AdBanner(),
        ],
      ),
    );
  }
}

/// PC 웹 왼쪽 목록의 가계부 한 줄
class _SideItem extends StatelessWidget {
  const _SideItem({required this.ledger, required this.selected, required this.onTap});

  final LedgerSummary ledger;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final pending = ledger.pendingCount ?? 0;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: selected ? softOf(primary) : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  ledger.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 15, fontWeight: selected ? FontWeight.w700 : FontWeight.w500),
                ),
                const SizedBox(height: 2),
                Text(
                  '이번 달 지출 ${won(ledger.monthExpense ?? 0)}${pending > 0 ? ' · 요청 $pending건' : ''}',
                  style: TextStyle(fontSize: 12, color: selected ? primary : AppColors.textSecondary),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 웹(좁은 화면): 목록 맨 아래 안내 + 폰 앱으로 로그인·로그아웃
class _WebBrowserCard extends StatelessWidget {
  const _WebBrowserCard({required this.linked, required this.onDisconnect, required this.onPhoneLogin});

  final bool linked;
  final VoidCallback onDisconnect;
  final VoidCallback? onPhoneLogin;

  @override
  Widget build(BuildContext context) {
    final small = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size(0, 40)),
      padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 14, vertical: 10)),
      shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
    );
    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(16),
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
          Text(
            linked ? '폰 앱 계정으로 로그인됨 · 공용 PC라면 다 쓴 뒤 로그아웃해 주세요' : '이 브라우저에서 쓰는 중',
            style: const TextStyle(fontSize: 14, color: AppColors.textSecondary),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!linked && onPhoneLogin != null) ...[
                FilledButton.icon(
                  onPressed: onPhoneLogin,
                  icon: const Icon(Icons.qr_code_2, size: 18),
                  label: const Text('폰 앱으로 로그인'),
                  style: small,
                ),
                const SizedBox(width: 8),
              ],
              OutlinedButton.icon(
                onPressed: onDisconnect,
                icon: const Icon(Icons.logout, size: 18),
                label: Text(linked ? '로그아웃' : '연결 끊기'),
                style: small.merge(OutlinedButton.styleFrom(
                  foregroundColor: AppColors.danger,
                  side: const BorderSide(color: AppColors.danger),
                )),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _LedgerCard extends StatelessWidget {
  const _LedgerCard({required this.ledger, required this.onTap});

  final LedgerSummary ledger;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final role = ledger.role;
    final pending = ledger.pendingCount ?? 0;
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
                      ledger.name,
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
                      '멤버 ${ledger.memberCount ?? 0}명${pending > 0 ? ' · 요청 $pending건' : ''}',
                      style: const TextStyle(fontSize: 14, color: AppColors.textSecondary),
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      const Text('이번 달 지출', style: TextStyle(fontSize: 13, color: AppColors.textSecondary)),
                      Text(
                        won(ledger.monthExpense ?? 0),
                        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                      ),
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
