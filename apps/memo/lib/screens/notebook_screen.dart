import 'package:flutter/material.dart';
import 'package:onehouse_core/onehouse_core.dart';

import '../widgets/ad_banner.dart';
import '../models/memo.dart';
import '../models/memo_doc.dart';
import '../services/memo_services.dart';
import '../theme.dart';
import '../utils/time.dart';
import '../widgets/adaptive.dart';
import '../widgets/memo_links.dart';
import '../widgets/offline_banner.dart';
import '../widgets/report_memo.dart';
import '../widgets/swipe_actions.dart';
import 'checklist_screen.dart';
import 'text_memo_screen.dart';
import 'trash_screen.dart';

/// 메모집 안의 메모 목록: 고정한 메모 먼저, 그다음 최근에 바뀐 순
class NotebookScreen extends StatefulWidget {
  const NotebookScreen({super.key, required this.services, required this.notebook});

  final MemoServices services;
  final SpaceSummary notebook;

  @override
  State<NotebookScreen> createState() => _NotebookScreenState();
}

class _NotebookScreenState extends State<NotebookScreen> {
  List<MemoSummary>? _memos;
  Set<String> _drafts = const {};
  String? _error;
  late String _name = widget.notebook.name;

  /// 밀어서 버튼이 열린 카드 (한 번에 하나만)
  final _swipeOpen = ValueNotifier<Object?>(null);

  // ── 태블릿 두 칸 화면: 오른쪽 칸에 메모를 띄우는 안쪽 Navigator
  final _detailNav = GlobalKey<NavigatorState>();
  bool _wide = false;

  /// 오른쪽 칸에 열린 메모 화면 (닫히면 결과가 온다)
  Future<Object?>? _detailRoute;

  /// 오른쪽 칸에 열린 메모 id (새 글 메모는 'new')
  String? _selectedId;
  bool _switching = false;

  MemoServices get _s => widget.services;
  String get _id => widget.notebook.id;
  String get _base => '/notebooks/$_id';

  @override
  void initState() {
    super.initState();
    final cached = _s.store.memos(_id);
    if (cached != null) _memos = cached.map(MemoSummary.fromJson).toList();
    _drafts = _s.store.draftMemoIds(_id);
    _s.syncTick.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    _s.syncTick.removeListener(_load);
    _swipeOpen.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final res = await _s.api.get('$_base/memos');
      final raw = (res['memos'] as List<dynamic>).cast<Map<String, dynamic>>();
      await _s.store.saveMemos(_id, raw);
      if (!mounted) return;
      setState(() {
        _memos = raw.map(MemoSummary.fromJson).toList();
        _drafts = _s.store.draftMemoIds(_id);
        _error = null;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.isForbidden || e.status == 404) {
        showMessage(context, '이 메모집에 더 이상 들어갈 수 없어요.');
        Navigator.of(context).pop();
        return;
      }
      setState(() => _error = e.message);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _drafts = _s.store.draftMemoIds(_id);
        _error = _memos == null ? errorMessage(e) : null;
      });
    }
  }

  bool _canDelete(MemoSummary m) => m.createdBy.id == widget.notebook.memberId || isManager(widget.notebook.role);

  Future<void> _openMemo(String? memoId, MemoKind kind, {bool startDrawing = false}) async {
    final screen = kind == MemoKind.checklist
        ? ChecklistScreen(services: _s, notebook: widget.notebook, memoId: memoId!)
        : TextMemoScreen(services: _s, notebook: widget.notebook, memoId: memoId, startDrawing: startDrawing);
    final Object? saved;
    final detail = _wide ? _detailNav.currentState : null;
    if (detail != null) {
      // 태블릿: 오른쪽 칸에 연다. 열려 있던 메모는 뒤로 가기와 똑같이 저장을 마치고 닫은 뒤 바꾼다
      if (_switching || (memoId != null && memoId == _selectedId)) return;
      final prev = _detailRoute;
      if (prev != null) {
        _switching = true;
        detail.maybePop();
        try {
          await prev.timeout(const Duration(seconds: 20));
        } catch (_) {
          detail.popUntil((route) => route.isFirst);
        }
        _switching = false;
        if (!mounted) return;
      }
      final route = detail.push<Object?>(MaterialPageRoute(builder: (_) => screen));
      setState(() {
        _detailRoute = route;
        _selectedId = memoId ?? 'new';
      });
      saved = await route;
      if (mounted && _detailRoute == route) {
        setState(() {
          _detailRoute = null;
          _selectedId = null;
        });
      }
    } else {
      saved = await Navigator.of(context).push<Object?>(MaterialPageRoute(builder: (_) => screen));
    }
    if (saved is Memo && mounted) _upsert(saved);
    if (saved is MemoDeleted && mounted) {
      _applyLocal([for (final x in _memos ?? const <MemoSummary>[]) if (x.id != saved.id) x]);
      showMessage(context, '휴지통으로 옮겼어요. 30일 안에 되살릴 수 있어요.');
    }
    await _load();
  }

  /// 방금 저장한 메모를 목록에 먼저 반영 (서버 목록은 _load가 이어서 맞춘다)
  void _upsert(Memo memo) {
    final list = [...?_memos];
    final summary = MemoSummary(
      id: memo.id,
      kind: memo.kind,
      title: memo.title,
      preview: memo.body.length > 200 ? memo.body.substring(0, 200) : memo.body,
      pinned: memo.pinned,
      itemCount: memo.items.length,
      checkedCount: memo.items.where((i) => i.checked).length,
      createdBy: memo.createdBy,
      updatedBy: memo.updatedBy,
      updatedAt: memo.updatedAt,
    );
    list.removeWhere((m) => m.id == memo.id);
    list.add(summary);
    // 서버와 같은 순서: 고정한 메모 먼저, 그다음 최근에 바뀐 순
    list.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      return b.updatedAt.compareTo(a.updatedAt);
    });
    setState(() {
      _memos = list;
      _drafts = _s.store.draftMemoIds(_id);
    });
  }

  Future<void> _newMemo() async {
    if (!requireOnline(context, _s.network)) return;
    final kind = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.notes),
              title: const Text('메모'),
              subtitle: const Text('글 사이에 체크 항목·손글씨도 넣을 수 있어요'),
              onTap: () => Navigator.of(context).pop('text'),
            ),
            ListTile(
              leading: const Icon(Icons.draw_outlined),
              title: const Text('손글씨'),
              subtitle: const Text('펜이나 손가락으로 바로 쓰기'),
              onTap: () => Navigator.of(context).pop('draw'),
            ),
            ListTile(
              leading: const Icon(Icons.checklist),
              title: const Text('체크리스트'),
              subtitle: const Text('장보기처럼 체크만 · 오프라인에서도 체크'),
              onTap: () => Navigator.of(context).pop('checklist'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (kind == null || !mounted) return;
    if (kind == 'text') return _openMemo(null, MemoKind.text);
    if (kind == 'draw') return _openMemo(null, MemoKind.text, startDrawing: true);

    final title = await promptText(context, title: '새 체크리스트', hint: '예) 장보기', maxLength: 100, action: '만들기');
    if (title == null || !mounted) return;
    try {
      final res = await _s.api.post('$_base/memos', {'kind': 'checklist', 'title': title});
      if (mounted) await _openMemo(res['id'] as String, MemoKind.checklist);
    } catch (e) {
      if (mounted) showFailure(context, e);
    }
  }

  Future<void> _actions(MemoSummary m) async {
    if (!requireOnline(context, _s.network)) return;
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Text(m.displayTitle,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            ),
            ListTile(
              leading: Icon(m.pinned ? Icons.push_pin_outlined : Icons.push_pin),
              title: Text(m.pinned ? '고정 해제' : '맨 위에 고정'),
              onTap: () => Navigator.of(context).pop('pin'),
            ),
            if (_canDelete(m))
              ListTile(
                leading: const Icon(Icons.delete_outline, color: AppColors.danger),
                title: const Text('휴지통으로', style: TextStyle(color: AppColors.danger)),
                onTap: () => Navigator.of(context).pop('delete'),
              ),
            if (canReportMemo(widget.notebook, m.createdBy.id))
              ListTile(
                leading: const Icon(Icons.flag_outlined),
                title: const Text('신고하기'),
                onTap: () => Navigator.of(context).pop('report'),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (action == null || !mounted) return;
    await _run(m, action);
  }

  /// 길게 누르기 메뉴와 밀어서 나오는 버튼이 같이 쓴다
  Future<void> _run(MemoSummary m, String action) async {
    if (!requireOnline(context, _s.network)) return;
    if (action == 'report') {
      await reportMemo(context,
          services: _s,
          notebook: widget.notebook,
          memoId: m.id,
          title: m.displayTitle,
          authorId: m.createdBy.id,
          authorNickname: m.createdBy.nickname);
      return;
    }
    // 서버 응답을 기다리지 않고 목록에 먼저 반영한다 (실패하면 서버 목록으로 되돌림)
    final before = _memos;
    if (action == 'pin') {
      _applyLocal([for (final x in before ?? const <MemoSummary>[]) x.id == m.id ? x.copyWith(pinned: !m.pinned) : x]);
    } else if (action == 'delete') {
      _applyLocal([for (final x in before ?? const <MemoSummary>[]) if (x.id != m.id) x]);
    }
    try {
      if (action == 'pin') {
        await _s.api.patch('$_base/memos/${m.id}/pin', {'pinned': !m.pinned});
      } else if (action == 'delete') {
        await _s.api.delete('$_base/memos/${m.id}');
        if (mounted) showMessage(context, '휴지통으로 옮겼어요. 30일 안에 되살릴 수 있어요.');
      }
      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() => _memos = before);
      showFailure(context, e);
      await _load();
    }
  }

  /// 고정한 메모 먼저, 그다음 최근에 바뀐 순 (서버와 같은 순서)
  void _applyLocal(List<MemoSummary> list) {
    list.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      return b.updatedAt.compareTo(a.updatedAt);
    });
    setState(() => _memos = list);
  }

  Future<void> _settings() async {
    final result = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => SpaceSettingsScreen(services: _s.app, spaceId: _id)),
    );
    if (!mounted) return;
    if (result == true) {
      Navigator.of(context).pop();
      return;
    }
    // 이름이 바뀌었을 수 있다
    try {
      final detail = await _s.api.get(_base);
      if (mounted) setState(() => _name = detail['name'] as String);
    } catch (_) {}
  }

  /// 오른쪽 칸 닫기 (뒤로 가기·밀어서 뒤로 가기를 하면 메모집을 나가기 전에 메모부터 닫는다)
  void _closeDetail() {
    _detailNav.currentState?.maybePop();
  }

  Widget _newMemoButton() => OnlineBuilder(
        network: _s.network,
        builder: (context, online) => FloatingActionButton.extended(
          heroTag: null,
          onPressed: online ? _newMemo : () => showOfflineNotice(context),
          backgroundColor: online ? Theme.of(context).colorScheme.primary : const Color(0xFFB9BEC5),
          foregroundColor: Colors.white,
          icon: const Icon(Icons.edit_outlined),
          label: const Text('새 메모'),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= kWideLayout;
    if (_wide && !wide) {
      // 화면이 좁아지면(분할 화면 등) 오른쪽 칸이 사라진다
      _detailRoute = null;
      _selectedId = null;
    }
    _wide = wide;
    if (!wide) return _phone(context);

    return PopScope(
      canPop: _detailRoute == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _closeDetail();
      },
      child: Scaffold(
        appBar: _appBar(),
        body: Column(
          children: [
            OfflineBanner(network: _s.network),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: kListPaneWidth,
                    child: Column(
                      children: [
                        Expanded(
                          child: Stack(
                            children: [
                              Positioned.fill(child: _list()),
                              Positioned(right: 16, bottom: 16, child: _newMemoButton()),
                            ],
                          ),
                        ),
                        // 광고는 목록 칸 아래에만 (메모 쓰는 칸 옆에서 잘못 누르지 않게)
                        const AdBanner(width: kListPaneWidth),
                      ],
                    ),
                  ),
                  const VerticalDivider(width: 1, thickness: 1, color: AppColors.divider),
                  Expanded(
                    // 안쪽 Navigator의 화면 가림막이 왼쪽 목록의 접근성 정보(VoiceOver)까지 가리지 않게 따로 묶는다
                    child: Semantics(
                     container: true,
                     explicitChildNodes: true,
                     child: ClipRect(
                      child: Navigator(
                        key: _detailNav,
                        onGenerateInitialRoutes: (_, __) => [
                          PageRouteBuilder<void>(pageBuilder: (_, __, ___) => const _EmptyDetail()),
                        ],
                      ),
                     ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  PreferredSizeWidget _appBar() => AppBar(
        title: Text(_name),
        actions: [
          IconButton(
            tooltip: '휴지통',
            icon: const Icon(Icons.delete_outline),
            onPressed: () async {
              await Navigator.of(context).push<void>(MaterialPageRoute(
                builder: (_) => TrashScreen(services: _s, notebookId: _id),
              ));
              await _load();
            },
          ),
          IconButton(tooltip: '메모집 설정', icon: const Icon(Icons.settings_outlined), onPressed: _settings),
        ],
      );

  /// 폰: 지금까지처럼 목록 한 칸, 메모는 새 화면으로
  Widget _phone(BuildContext context) {
    return Scaffold(
      appBar: _appBar(),
      bottomNavigationBar: const AdBanner(),
      floatingActionButton: _newMemoButton(),
      body: Column(
        children: [
          OfflineBanner(network: _s.network),
          Expanded(child: _list()),
        ],
      ),
    );
  }

  /// 메모 목록 (폰·태블릿 왼쪽 칸 같이 씀)
  Widget _list() {
    final memos = _memos;
    final hasNewDraft = _drafts.contains('new');
    return memos == null
                ? Center(
                    child: _error == null
                        ? const CircularProgressIndicator()
                        : TextButton(onPressed: _load, child: Text('$_error\n다시 시도', textAlign: TextAlign.center)),
                  )
                : RefreshIndicator(
                    onRefresh: _load,
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
                      children: [
                        if (hasNewDraft)
                          _DraftCard(onTap: () => _openMemo(null, MemoKind.text)),
                        if (memos.isEmpty && !hasNewDraft)
                          const Padding(
                            padding: EdgeInsets.only(top: 80),
                            child: Center(
                              child: Text(
                                '아직 메모가 없어요.\n아래 "새 메모"로 첫 메모를 써 보세요.',
                                textAlign: TextAlign.center,
                                style: TextStyle(fontSize: 15, height: 1.6, color: AppColors.textSecondary),
                              ),
                            ),
                          ),
                        for (final m in memos)
                          _MemoCard(
                            memo: m,
                            selected: m.id == _selectedId,
                            unsaved: _drafts.contains(m.id),
                            onTap: () => _openMemo(m.id, m.kind),
                            onLongPress: () => _actions(m),
                            openId: _swipeOpen,
                            // 왼쪽 → 오른쪽: 고정, 오른쪽 → 왼쪽: 휴지통
                            start: SwipeAction(
                              label: m.pinned ? '고정 해제' : '맨 위에\n고정',
                              icon: m.pinned ? Icons.push_pin_outlined : Icons.push_pin,
                              color: MemoColors.primary,
                              onTap: () => _run(m, 'pin'),
                            ),
                            end: _canDelete(m)
                                ? SwipeAction(
                                    label: '휴지통',
                                    icon: Icons.delete_outline,
                                    color: AppColors.danger,
                                    onTap: () => _run(m, 'delete'),
                                  )
                                : null,
                          ),
                      ],
                    ),
                  );
  }
}

/// 태블릿 오른쪽 칸: 아직 고른 메모가 없을 때
class _EmptyDetail extends StatelessWidget {
  const _EmptyDetail();

  @override
  Widget build(BuildContext context) => const ColoredBox(
        color: AppColors.background,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.sticky_note_2_outlined, size: 56, color: Color(0xFFB9BEC5)),
              SizedBox(height: 16),
              Text(
                '왼쪽에서 메모를 고르면 여기에 열려요',
                style: TextStyle(fontSize: 16, color: AppColors.textSecondary),
              ),
              SizedBox(height: 6),
              Text(
                '"새 메모"로 바로 쓸 수도 있어요',
                style: TextStyle(fontSize: 14, color: AppColors.textSecondary),
              ),
            ],
          ),
        ),
      );
}

class _DraftCard extends StatelessWidget {
  const _DraftCard({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(bottom: 10),
        child: Material(
          color: MemoColors.soft,
          borderRadius: BorderRadius.circular(16),
          child: ListTile(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            leading: const Icon(Icons.edit_note, color: MemoColors.primary),
            title: const Text('쓰던 새 메모가 있어요', style: TextStyle(fontWeight: FontWeight.w700)),
            subtitle: const Text('연결이 끊겨 아직 저장되지 않았어요. 눌러서 이어 쓰기'),
            onTap: onTap,
          ),
        ),
      );
}

class _MemoCard extends StatelessWidget {
  const _MemoCard({
    required this.memo,
    this.selected = false,
    required this.unsaved,
    required this.onTap,
    required this.onLongPress,
    required this.openId,
    this.start,
    this.end,
  });

  final MemoSummary memo;

  /// 태블릿에서 오른쪽 칸에 열려 있는 메모
  final bool selected;
  final bool unsaved;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final ValueNotifier<Object?> openId;
  final SwipeAction? start;
  final SwipeAction? end;

  @override
  Widget build(BuildContext context) {
    final checklist = memo.kind == MemoKind.checklist;
    // 손글씨 칸은 "✏️ 손글씨"로 보여준다 (체크 항목 ☐ ☑ 은 그대로)
    final preview = displayDoc(memo.preview).trim();
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      child: SwipeActions(
       id: memo.id,
       openId: openId,
       start: start,
       end: end,
       child: Material(
        color: selected ? MemoColors.soft : AppColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: selected ? const BorderSide(color: MemoColors.primary, width: 1.5) : BorderSide.none,
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          onLongPress: onLongPress,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (memo.pinned) ...[
                      Icon(Icons.push_pin, size: 16, color: Theme.of(context).colorScheme.primary),
                      const SizedBox(width: 6),
                    ],
                    if (checklist) ...[
                      const Icon(Icons.checklist, size: 18, color: AppColors.textSecondary),
                      const SizedBox(width: 6),
                    ],
                    Expanded(
                      child: Text(
                        memo.displayTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                      ),
                    ),
                    if (findLinks('${memo.title}\n${memo.preview}', max: 1).isNotEmpty) ...[
                      const SizedBox(width: 6),
                      const Icon(Icons.link, size: 18, color: AppColors.textSecondary),
                      const SizedBox(width: 4),
                    ],
                    if (checklist && memo.itemCount > 0)
                      Text(
                        '${memo.checkedCount}/${memo.itemCount}',
                        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.textSecondary),
                      ),
                  ],
                ),
                if (preview.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    preview,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 15, height: 1.45, color: Color(0xFF3D434A)),
                  ),
                ],
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${memo.updatedBy.nickname} · ${relativeTime(memo.updatedAt)} 수정',
                        style: const TextStyle(fontSize: 13, color: AppColors.textSecondary),
                      ),
                    ),
                    if (unsaved) const Tag('저장 안 됨'),
                  ],
                ),
              ],
            ),
          ),
        ),
       ),
      ),
    );
  }
}
