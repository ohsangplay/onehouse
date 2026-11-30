import 'package:flutter/material.dart';
import 'package:onehouse_core/onehouse_core.dart';

import '../drawing/drawing_screen.dart';
import '../drawing/stroke_sync.dart';
import '../models/memo_doc.dart';
import '../theme.dart';
import 'memo_links.dart';

/// 메모 본문의 칸 하나 (글 / 체크 항목 / 손글씨)
sealed class DocBlock {
  final Key key = UniqueKey();
  void dispose() {}
}

class TextBlock extends DocBlock {
  TextBlock(String text) : ctl = LinkTextEditingController(text: text);
  final LinkTextEditingController ctl;
  final focus = FocusNode();
  @override
  void dispose() {
    ctl.dispose();
    focus.dispose();
  }
}

class CheckBlock extends DocBlock {
  CheckBlock(String text, {this.checked = false}) : ctl = LinkTextEditingController(text: text);
  final LinkTextEditingController ctl;
  final focus = FocusNode();
  bool checked;
  @override
  void dispose() {
    ctl.dispose();
    focus.dispose();
  }
}

class DrawBlock extends DocBlock {
  DrawBlock(this.id);
  String id;
}

/// 글·체크 항목·손글씨 칸을 섞어 쓰는 메모 본문.
/// [text]로 서버 본문(글 하나)과 주고받는다 → 저장·병합·초안은 예전 글 메모와 똑같이 동작한다.
class MemoDocController extends ChangeNotifier {
  MemoDocController() {
    _blocks = [_watch(TextBlock(''))];
  }

  late List<DocBlock> _blocks;
  List<DocBlock> get blocks => _blocks;

  /// 사람이 고칠 때마다 (글자·체크·칸 추가/삭제)
  VoidCallback? onEdited;

  /// 체크를 바꿨을 때 (조금 더 빨리 저장)
  VoidCallback? onChecked;

  DocBlock? _lastFocused;

  String get text => serializeDoc([for (final b in _blocks) _part(b)]);

  bool get hasFocus => _blocks.any((b) => (b is TextBlock && b.focus.hasFocus) || (b is CheckBlock && b.focus.hasFocus));

  bool get hasDrawing => _blocks.any((b) => b is DrawBlock);

  /// 서버 본문으로 바꾼다. 칸 종류가 같은 자리는 입력칸을 그대로 써서 커서·포커스를 지킨다.
  set text(String body) {
    if (body == text) return;
    final parts = parseDoc(body);
    final next = <DocBlock>[];
    for (var i = 0; i < parts.length; i++) {
      final part = parts[i];
      final old = i < _blocks.length ? _blocks[i] : null;
      switch (part) {
        case TextPart(:final text):
          if (old is TextBlock) {
            _setCtl(old.ctl, text);
            next.add(old);
          } else {
            next.add(_watch(TextBlock(text)));
          }
        case CheckPart(:final text, :final checked):
          if (old is CheckBlock) {
            _setCtl(old.ctl, text);
            old.checked = checked;
            next.add(old);
          } else {
            next.add(_watch(CheckBlock(text, checked: checked)));
          }
        case DrawPart(:final id):
          if (old is DrawBlock) {
            old.id = id;
            next.add(old);
          } else {
            next.add(DrawBlock(id));
          }
      }
    }
    for (final b in _blocks) {
      if (!next.contains(b)) _disposeLater(b);
    }
    _blocks = next;
    notifyListeners();
  }

  void _setCtl(TextEditingController ctl, String text) {
    if (ctl.text == text) return;
    final off = ctl.selection.baseOffset;
    ctl.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: off < 0 || off > text.length ? text.length : off),
    );
  }

  DocBlock _watch(DocBlock b) {
    if (b is TextBlock) b.focus.addListener(() => _onFocus(b, b.focus));
    if (b is CheckBlock) b.focus.addListener(() => _onFocus(b, b.focus));
    return b;
  }

  void _onFocus(DocBlock b, FocusNode f) {
    if (f.hasFocus) _lastFocused = b;
    notifyListeners();
  }

  DocPart _part(DocBlock b) => switch (b) {
        TextBlock() => TextPart(b.ctl.text),
        CheckBlock() => CheckPart(b.ctl.text.replaceAll('\n', ' '), checked: b.checked),
        DrawBlock() => DrawPart(b.id),
      };

  void _disposeLater(DocBlock b) {
    if (identical(_lastFocused, b)) _lastFocused = null;
    // 이번 프레임에 아직 화면에 붙어 있을 수 있어 다음 프레임에 정리
    WidgetsBinding.instance.addPostFrameCallback((_) => b.dispose());
  }

  void edited() => onEdited?.call();

  // ── 칸 다루기

  /// 붙어 있는 글 칸을 합치고 (커서가 있던 칸이면 이어진 자리로) 화면을 다시 그린다
  void _commit(List<DocBlock> next, {DocBlock? focus, int? offset}) {
    final out = <DocBlock>[];
    for (final b in next) {
      final last = out.isEmpty ? null : out.last;
      if (b is TextBlock && last is TextBlock) {
        final joinAt = last.ctl.text.length + 1;
        last.ctl.text = '${last.ctl.text}\n${b.ctl.text}';
        if (identical(focus, b)) {
          focus = last;
          offset = joinAt + (offset ?? 0);
        }
        _disposeLater(b);
      } else {
        out.add(b);
      }
    }
    if (out.isEmpty) out.add(_watch(TextBlock('')));
    _blocks = out;
    notifyListeners();
    edited();
    final f = focus;
    if (f != null) _focusLater(f, offset);
  }

  void _focusLater(DocBlock b, int? offset) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (b is TextBlock) {
        b.focus.requestFocus();
        b.ctl.selection = TextSelection.collapsed(offset: (offset ?? b.ctl.text.length).clamp(0, b.ctl.text.length));
      } else if (b is CheckBlock) {
        b.focus.requestFocus();
        b.ctl.selection = TextSelection.collapsed(offset: (offset ?? b.ctl.text.length).clamp(0, b.ctl.text.length));
      }
    });
  }

  DocBlock? get _target {
    final f = _lastFocused;
    return f != null && _blocks.contains(f) ? f : null;
  }

  /// 커서가 있는 줄을 체크 항목으로 (체크 항목에서 누르면 다시 글로)
  void toggleCheckAtCursor() {
    final t = _target;
    if (t is CheckBlock) {
      final i = _blocks.indexOf(t);
      final text = TextBlock(t.ctl.text);
      _watch(text);
      _disposeLater(t);
      _commit([..._blocks.sublist(0, i), text, ..._blocks.sublist(i + 1)], focus: text);
      return;
    }
    if (t is TextBlock) {
      final i = _blocks.indexOf(t);
      final s = t.ctl.text;
      final cur = t.ctl.selection.baseOffset.clamp(0, s.length);
      final lineStart = cur == 0 ? 0 : s.lastIndexOf('\n', cur - 1) + 1;
      final nl = s.indexOf('\n', cur);
      final lineEnd = nl < 0 ? s.length : nl;
      final before = lineStart > 0 ? s.substring(0, lineStart - 1) : null;
      final after = lineEnd < s.length ? s.substring(lineEnd + 1) : null;
      final item = _watch(CheckBlock(s.substring(lineStart, lineEnd)));
      _disposeLater(t);
      _commit([
        ..._blocks.sublist(0, i),
        if (before != null) _watch(TextBlock(before)),
        item,
        if (after != null) _watch(TextBlock(after)),
        ..._blocks.sublist(i + 1),
      ], focus: item);
      return;
    }
    final item = _watch(CheckBlock(''));
    _commit([..._blocks, item], focus: item);
  }

  /// 커서가 있는 줄 아래에 손글씨 칸을 넣고 그 id를 돌려준다
  String insertDrawing() {
    final id = newPartId();
    final draw = DrawBlock(id);
    final t = _target;
    if (t is TextBlock) {
      final i = _blocks.indexOf(t);
      final s = t.ctl.text;
      final cur = t.ctl.selection.baseOffset.clamp(0, s.length);
      final nl = s.indexOf('\n', cur);
      final lineEnd = nl < 0 ? s.length : nl;
      final before = s.substring(0, lineEnd);
      final after = lineEnd < s.length ? s.substring(lineEnd + 1) : '';
      _disposeLater(t);
      final rest = _watch(TextBlock(after));
      _commit([
        ..._blocks.sublist(0, i),
        if (before.isNotEmpty) _watch(TextBlock(before)),
        draw,
        rest,
        ..._blocks.sublist(i + 1),
      ]);
      return id;
    }
    if (t is CheckBlock) {
      final i = _blocks.indexOf(t);
      _commit([..._blocks.sublist(0, i + 1), draw, ..._blocks.sublist(i + 1)]);
      return id;
    }
    // 커서가 없으면 맨 아래 (빈 첫 글 칸만 있으면 그 자리)
    final onlyEmpty = _blocks.length == 1 && _blocks.first is TextBlock && (_blocks.first as TextBlock).ctl.text.isEmpty;
    _commit([
      if (!onlyEmpty) ..._blocks,
      draw,
      _watch(TextBlock('')),
    ]);
    return id;
  }

  void setChecked(CheckBlock b, bool v) {
    b.checked = v;
    notifyListeners();
    edited();
    onChecked?.call();
  }

  /// 체크 항목에서 완료(줄바꿈): 다음 항목을 만든다. 빈 항목이면 목록을 끝내고 글로
  void submitCheck(CheckBlock b) {
    final i = _blocks.indexOf(b);
    if (i < 0) return;
    if (b.ctl.text.trim().isEmpty) {
      final text = _watch(TextBlock(''));
      _disposeLater(b);
      _commit([..._blocks.sublist(0, i), text, ..._blocks.sublist(i + 1)], focus: text, offset: 0);
      return;
    }
    final next = _watch(CheckBlock(''));
    _commit([..._blocks.sublist(0, i + 1), next, ..._blocks.sublist(i + 1)], focus: next);
  }

  void remove(DocBlock b) {
    final i = _blocks.indexOf(b);
    if (i < 0) return;
    final prev = i > 0 ? _blocks[i - 1] : null;
    _disposeLater(b);
    _commit([..._blocks.sublist(0, i), ..._blocks.sublist(i + 1)], focus: prev is DrawBlock ? null : prev);
  }

  /// 빈 곳을 누르면 맨 아래 글 칸으로 (마지막이 체크·손글씨면 새 글 칸)
  void focusEnd() {
    final last = _blocks.last;
    if (last is TextBlock) {
      _focusLater(last, null);
    } else {
      _commit([..._blocks, _watch(TextBlock(''))], focus: null);
      _focusLater(_blocks.last, null);
    }
  }

  void focusFirst() {
    final first = _blocks.first;
    if (first is TextBlock || first is CheckBlock) _focusLater(first, null);
  }

  @override
  void dispose() {
    for (final b in _blocks) {
      b.dispose();
    }
    super.dispose();
  }
}

/// 메모 본문 편집기
class MemoDocEditor extends StatelessWidget {
  const MemoDocEditor({
    super.key,
    required this.doc,
    required this.editable,
    required this.strokes,
    required this.onOpenDrawing,
    this.autofocus = false,
  });

  final MemoDocController doc;
  final bool editable;
  final StrokeSync? strokes;
  final void Function(String blockId) onOpenDrawing;
  final bool autofocus;

  static const _textStyle = TextStyle(fontSize: 17, height: 1.6);
  static const _noBorder = InputDecoration(
    filled: false,
    isDense: true,
    border: InputBorder.none,
    enabledBorder: InputBorder.none,
    focusedBorder: InputBorder.none,
    contentPadding: EdgeInsets.symmetric(vertical: 6),
  );

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: doc,
      builder: (context, _) {
        final blocks = doc.blocks;
        final onlyText = blocks.length == 1 && blocks.first is TextBlock;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < blocks.length; i++)
              KeyedSubtree(key: blocks[i].key, child: _block(context, blocks[i], first: i == 0, only: onlyText)),
            // 아래 빈 곳을 누르면 이어서 쓰기
            if (editable)
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: doc.focusEnd,
                child: SizedBox(height: onlyText ? 160 : 120),
              ),
          ],
        );
      },
    );
  }

  Widget _block(BuildContext context, DocBlock b, {required bool first, required bool only}) {
    switch (b) {
      case TextBlock():
        return TextField(
          controller: b.ctl,
          focusNode: b.focus,
          autofocus: autofocus && first,
          readOnly: !editable,
          maxLines: null,
          minLines: only ? 8 : 1,
          keyboardType: TextInputType.multiline,
          onChanged: (_) => doc.edited(),
          onTap: () => _tapLink(context, b.ctl, b.focus),
          style: _textStyle,
          decoration: _noBorder.copyWith(hintText: only && editable ? '메모를 입력하세요' : null),
        );
      case CheckBlock():
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 36,
              height: 40,
              child: Checkbox(
                value: b.checked,
                onChanged: editable ? (v) => doc.setChecked(b, v ?? false) : null,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: TextField(
                controller: b.ctl,
                focusNode: b.focus,
                readOnly: !editable,
                maxLines: null,
                keyboardType: TextInputType.text,
                textInputAction: TextInputAction.next,
                onChanged: (_) => doc.edited(),
                onSubmitted: (_) => doc.submitCheck(b),
                onTap: () => _tapLink(context, b.ctl, b.focus),
                style: _textStyle.copyWith(
                  color: b.checked ? AppColors.textSecondary : null,
                  decoration: b.checked ? TextDecoration.lineThrough : null,
                ),
                decoration: _noBorder.copyWith(
                  hintText: editable ? '항목' : null,
                  contentPadding: const EdgeInsets.symmetric(vertical: 8),
                ),
              ),
            ),
            if (editable && b.focus.hasFocus)
              IconButton(
                tooltip: '항목 지우기',
                visualDensity: VisualDensity.compact,
                onPressed: () => doc.remove(b),
                icon: const Icon(Icons.close, size: 18, color: AppColors.textSecondary),
              ),
          ],
        );
      case DrawBlock():
        final sync = strokes;
        if (sync == null) return _drawPreview(context, b, null);
        // 다른 사람이 그린 선이 들어오면 미리보기도 바로 바뀐다
        return ListenableBuilder(listenable: sync, builder: (context, _) => _drawPreview(context, b, sync));
    }
  }

  Widget _drawPreview(BuildContext context, DrawBlock b, StrokeSync? sync) {
        return DrawingPreview(
          sync: sync,
          blockId: b.id,
          onOpen: () => onOpenDrawing(b.id),
          onRemove: editable
              ? () async {
                  final ok = await confirmDialog(
                    context,
                    title: '손글씨 칸을 지울까요?',
                    message: '이 칸에 그린 내용이 메모에서 빠져요.',
                    action: '지우기',
                    danger: true,
                  );
                  if (ok) doc.remove(b);
                }
              : null,
        );
  }

  /// 링크 글자를 누르면 "해당 페이지로 이동하시겠습니까?" (취소하면 그 자리에서 계속 쓰기)
  Future<void> _tapLink(BuildContext context, TextEditingController ctl, FocusNode focus) async {
    final sel = ctl.selection;
    if (!sel.isValid || !sel.isCollapsed) return;
    final uri = linkAt(ctl.text, sel.baseOffset);
    if (uri == null) return;
    focus.unfocus();
    await openMemoLink(context, uri);
    if (editable && context.mounted) focus.requestFocus();
  }
}

/// 메모 아래쪽 도구 줄: 체크 항목, 손글씨
class MemoDocToolbar extends StatelessWidget {
  const MemoDocToolbar({super.key, required this.onCheck, required this.onDraw});

  final VoidCallback onCheck;
  final VoidCallback onDraw;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.surface,
      child: Container(
        decoration: const BoxDecoration(border: Border(top: BorderSide(color: AppColors.divider))),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        child: Row(
          children: [
            TextButton.icon(
              onPressed: onCheck,
              style: TextButton.styleFrom(foregroundColor: MemoColors.primary),
              icon: const Icon(Icons.check_box_outlined, size: 20),
              label: const Text('체크 항목'),
            ),
            TextButton.icon(
              onPressed: onDraw,
              style: TextButton.styleFrom(foregroundColor: MemoColors.primary),
              icon: const Icon(Icons.draw_outlined, size: 20),
              label: const Text('손글씨'),
            ),
          ],
        ),
      ),
    );
  }
}
