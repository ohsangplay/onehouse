import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:onehouse_core/onehouse_core.dart';

import '../models/memo_doc.dart';
import '../theme.dart';
import 'stroke.dart';
import 'stroke_sync.dart';

/// 손글씨 칸 하나를 크게 펴서 그리는 화면.
///
/// - 아래로 계속 늘어나는 종이: 아래쪽에 그릴수록 종이가 길어진다
/// - 도구: 펜·형광펜·지우개(선 단위)·손(화면 이동), 색 6가지, 굵기 3단계, 되돌리기·다시하기
/// - 애플펜슬·S펜을 한 번이라도 쓰면 그때부터 펜만 그리고 손가락은 화면을 움직인다 (손바닥이 닿아도 안 그려짐)
/// - 펜이 없는 폰에서는 손가락 하나로 그리고, 두 손가락으로 화면을 움직인다
/// - 다른 사람이 같은 칸에 그린 선도 몇 초마다 받아 와서 보여준다
class DrawingScreen extends StatefulWidget {
  const DrawingScreen({super.key, required this.sync, required this.blockId, this.readOnly = false});

  final StrokeSync sync;
  final String blockId;
  final bool readOnly;

  @override
  State<DrawingScreen> createState() => _DrawingScreenState();
}

enum _Tool { pen, marker, eraser, hand }

const _colors = <int>[
  0xFF1F2328, // 검정
  0xFF2F6BD8, // 파랑
  0xFFD93B3B, // 빨강
  0xFF2E9E5B, // 초록
  0xFFE08A1E, // 주황
  0xFF8A4FD1, // 보라
];
const _markerColors = <int>[0xFFF5D90A, 0xFF7FD957, 0xFFFF8FB1, 0xFF6EC6FF, 0xFFFFB347, 0xFFC9A0FF];
const _widths = <double>[2.2, 4, 7];
const _markerWidths = <double>[14, 22, 32];

class _DrawingScreenState extends State<DrawingScreen> {
  final _scroll = ScrollController();
  _Tool _tool = _Tool.pen;
  int _colorIndex = 0;
  int _widthIndex = 1;
  bool _stylusSeen = false;

  // 지금 그리는 선
  int? _drawPointer;
  List<double>? _live;
  String? _liveId;
  final _livePaint = ValueNotifier<int>(0);
  // 지우개로 이번에 지운 선 (손을 떼면 한 번의 작업으로 묶는다)
  final List<Stroke> _erasing = [];

  // 두 손가락으로 화면 이동
  final Map<int, Offset> _touches = {};
  double? _panY;

  final List<_Action> _undo = [];
  final List<_Action> _redo = [];

  Timer? _poll;
  double _scale = 1;

  StrokeSync get _sync => widget.sync;

  @override
  void initState() {
    super.initState();
    _sync.addListener(_onSync);
    _sync.refresh();
    _poll = Timer.periodic(const Duration(seconds: 4), (_) => _sync.refresh());
  }

  @override
  void dispose() {
    _poll?.cancel();
    _sync.removeListener(_onSync);
    _scroll.dispose();
    _livePaint.dispose();
    super.dispose();
  }

  void _onSync() {
    if (mounted) setState(() {});
  }

  Future<void> _leave() async {
    if (_sync.hasPending) await _sync.flush();
    if (!mounted) return;
    if (_sync.hasPending) showMessage(context, '아직 보내지 못한 손글씨가 있어요. 연결되면 이어서 저장돼요.');
    Navigator.of(context).pop();
  }

  // ── 입력

  bool _drawsWith(PointerDeviceKind kind) {
    if (widget.readOnly || _tool == _Tool.hand) return false;
    if (kind == PointerDeviceKind.stylus || kind == PointerDeviceKind.invertedStylus) return true;
    if (kind == PointerDeviceKind.touch) return !_stylusSeen;
    return kind == PointerDeviceKind.mouse;
  }

  Offset _toPaper(Offset local) => local / _scale;

  void _down(PointerDownEvent e) {
    if ((e.kind == PointerDeviceKind.stylus || e.kind == PointerDeviceKind.invertedStylus) && !_stylusSeen) {
      setState(() => _stylusSeen = true);
    }
    if (e.kind == PointerDeviceKind.touch) {
      _touches[e.pointer] = e.position;
      if (_touches.length >= 2 && !_stylusSeen) {
        // 두 손가락: 그리던 선은 취소하고 화면 이동
        _cancelLive();
        _panY = _avgY();
        return;
      }
    }
    if (_drawPointer != null || !_drawsWith(e.kind)) return;
    _drawPointer = e.pointer;
    final pt = _toPaper(e.localPosition);
    // 펜 뒤쪽(지우개 쪽)으로 누르면 지우개
    if (_tool == _Tool.eraser || e.kind == PointerDeviceKind.invertedStylus) {
      _eraseAt(pt);
      return;
    }
    _liveId = newPartId(14);
    _live = [pt.dx, pt.dy, _pressure(e)];
    _livePaint.value++;
  }

  void _move(PointerMoveEvent e) {
    if (e.kind == PointerDeviceKind.touch && _touches.containsKey(e.pointer)) {
      _touches[e.pointer] = e.position;
      if (_panY != null && _touches.length >= 2) {
        final y = _avgY();
        final next = (_scroll.offset - (y - _panY!)).clamp(0.0, _scroll.position.maxScrollExtent);
        _scroll.jumpTo(next);
        _panY = y;
        return;
      }
    }
    if (e.pointer != _drawPointer) return;
    final pt = _toPaper(e.localPosition);
    if (_tool == _Tool.eraser || e.kind == PointerDeviceKind.invertedStylus) {
      _eraseAt(pt);
      return;
    }
    final live = _live;
    if (live == null) return;
    final lx = live[live.length - 3], ly = live[live.length - 2];
    if ((Offset(lx, ly) - pt).distance < 1.2) return;
    live.addAll([pt.dx, pt.dy, _pressure(e)]);
    if (live.length ~/ 3 >= maxStrokePoints) {
      // 너무 긴 선은 이어지는 새 선으로 나눈다
      _commitLive();
      _liveId = newPartId(14);
      _live = [pt.dx, pt.dy, _pressure(e)];
    }
    _livePaint.value++;
    _autoGrow(e.localPosition.dy);
  }

  void _up(PointerEvent e) {
    _touches.remove(e.pointer);
    if (_touches.length < 2) _panY = null;
    if (e.pointer != _drawPointer) return;
    _drawPointer = null;
    if (_erasing.isNotEmpty) {
      _push(_Action(erased: List.of(_erasing)));
      _erasing.clear();
      return;
    }
    _commitLive();
  }

  double _avgY() => _touches.values.map((o) => o.dy).reduce((a, b) => a + b) / _touches.length;

  double _pressure(PointerEvent e) {
    final isPen = e.kind == PointerDeviceKind.stylus || e.kind == PointerDeviceKind.invertedStylus;
    if (!isPen || e.pressureMax <= e.pressureMin) return 0.5;
    return ((e.pressure - e.pressureMin) / (e.pressureMax - e.pressureMin)).clamp(0.0, 1.0);
  }

  void _cancelLive() {
    _drawPointer = null;
    _live = null;
    _liveId = null;
    _erasing.clear();
    _livePaint.value++;
  }

  void _commitLive() {
    final live = _live, id = _liveId;
    _live = null;
    _liveId = null;
    _livePaint.value++;
    if (live == null || id == null || live.isEmpty) return;
    final stroke = _strokeFrom(id, live);
    _sync.add([stroke]);
    _push(_Action(added: [stroke]));
  }

  Stroke _strokeFrom(String id, List<double> pts) => Stroke(
        id: id,
        blockId: widget.blockId,
        tool: _tool == _Tool.marker ? StrokeTool.marker : StrokeTool.pen,
        color: _tool == _Tool.marker ? _markerColors[_colorIndex] : _colors[_colorIndex],
        width: _tool == _Tool.marker ? _markerWidths[_widthIndex] : _widths[_widthIndex],
        points: List.of(pts),
      );

  void _eraseAt(Offset pt) {
    final hit = [
      for (final s in _sync.block(widget.blockId))
        if (s.hits(pt.dx, pt.dy, 10)) s,
    ];
    if (hit.isEmpty) return;
    _erasing.addAll(hit);
    _sync.erase([for (final s in hit) s.id]);
  }

  /// 아래쪽 가까이 그리면 화면을 따라 내린다
  void _autoGrow(double localY) {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    final bottomVisible = pos.pixels + pos.viewportDimension;
    if (localY > bottomVisible - 60 && pos.pixels < pos.maxScrollExtent) {
      _scroll.jumpTo((pos.pixels + 12).clamp(0.0, pos.maxScrollExtent));
    }
  }

  // ── 되돌리기

  void _push(_Action a) {
    _undo.add(a);
    if (_undo.length > 100) _undo.removeAt(0);
    _redo.clear();
    setState(() {});
  }

  void _doUndo() {
    if (_undo.isEmpty) return;
    final a = _undo.removeLast();
    _apply(a.inverse);
    _redo.add(a);
    setState(() {});
  }

  void _doRedo() {
    if (_redo.isEmpty) return;
    final a = _redo.removeLast();
    _apply(a);
    _undo.add(a);
    setState(() {});
  }

  void _apply(_Action a) {
    if (a.added.isNotEmpty) _sync.add(a.added);
    if (a.erased.isNotEmpty) _sync.erase([for (final s in a.erased) s.id]);
  }

  // ── 화면

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leave();
      },
      child: Scaffold(
        backgroundColor: const Color(0xFFF2F3F5),
        appBar: AppBar(
          backgroundColor: AppColors.surface,
          leading: BackButton(onPressed: _leave),
          title: Text(
            widget.readOnly ? '손글씨 (보기만)' : (_sync.hasPending ? '손글씨 · 저장 중…' : '손글씨'),
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          ),
          actions: [
            if (!widget.readOnly) ...[
              IconButton(tooltip: '되돌리기', onPressed: _undo.isEmpty ? null : _doUndo, icon: const Icon(Icons.undo)),
              IconButton(tooltip: '다시하기', onPressed: _redo.isEmpty ? null : _doRedo, icon: const Icon(Icons.redo)),
            ],
          ],
        ),
        body: Column(
          children: [
            if (!widget.readOnly) _toolbar(),
            if (_sync.error != null)
              Container(
                width: double.infinity,
                color: const Color(0xFFFFF4E5),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Text(_sync.error!, style: const TextStyle(fontSize: 13, color: Color(0xFF8A5A00))),
              ),
            Expanded(child: _paper()),
          ],
        ),
      ),
    );
  }

  Widget _toolbar() {
    final marker = _tool == _Tool.marker;
    final palette = marker ? _markerColors : _colors;
    final showStyle = _tool == _Tool.pen || marker;
    return Material(
      color: AppColors.surface,
      elevation: 1,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
        child: Row(
          children: [
            _toolButton(_Tool.pen, Icons.edit, '펜'),
            _toolButton(_Tool.marker, Icons.border_color, '형광펜'),
            _toolButton(_Tool.eraser, Icons.auto_fix_normal, '지우개'),
            _toolButton(_Tool.hand, Icons.pan_tool_alt_outlined, '이동'),
            if (showStyle) ...[
              const SizedBox(width: 8),
              Container(width: 1, height: 28, color: AppColors.divider),
              const SizedBox(width: 8),
              for (var i = 0; i < palette.length; i++)
                Semantics(
                  button: true,
                  selected: i == _colorIndex,
                  label: '색 ${i + 1}',
                  child: GestureDetector(
                    onTap: () => setState(() => _colorIndex = i),
                    child: Container(
                      width: 30,
                      height: 30,
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      decoration: BoxDecoration(
                        color: Color(palette[i]),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: i == _colorIndex ? MemoColors.primary : Colors.white,
                          width: i == _colorIndex ? 3 : 2,
                        ),
                        boxShadow: const [BoxShadow(color: Color(0x22000000), blurRadius: 2)],
                      ),
                    ),
                  ),
                ),
              const SizedBox(width: 8),
              Container(width: 1, height: 28, color: AppColors.divider),
              const SizedBox(width: 4),
              for (var i = 0; i < 3; i++)
                IconButton(
                  tooltip: ['가늘게', '보통', '굵게'][i],
                  isSelected: i == _widthIndex,
                  onPressed: () => setState(() => _widthIndex = i),
                  icon: Container(
                    width: 22,
                    height: 22,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: i == _widthIndex ? MemoColors.soft : Colors.transparent,
                    ),
                    child: Container(
                      width: 4.0 + i * 5,
                      height: 4.0 + i * 5,
                      decoration: const BoxDecoration(color: Color(0xFF3D434A), shape: BoxShape.circle),
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _toolButton(_Tool tool, IconData icon, String label) {
    final on = _tool == tool;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: TextButton.icon(
        onPressed: () => setState(() => _tool = tool),
        style: TextButton.styleFrom(
          backgroundColor: on ? MemoColors.soft : Colors.transparent,
          foregroundColor: on ? MemoColors.primary : const Color(0xFF3D434A),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
        icon: Icon(icon, size: 20),
        label: Text(label, style: TextStyle(fontWeight: on ? FontWeight.w700 : FontWeight.w500)),
      ),
    );
  }

  Widget _paper() {
    return LayoutBuilder(
      builder: (context, box) {
        // 태블릿에서도 종이 폭은 읽기 좋은 폭까지만 (가운데)
        final width = box.maxWidth.clamp(0.0, 900.0);
        _scale = width / paperUnits;
        final bottom = _sync.bottomOf(widget.blockId) * _scale;
        // 아래로 계속 늘어나는 종이: 가장 아래 선보다 화면 하나만큼 더
        final height = (bottom + box.maxHeight).clamp(box.maxHeight * 1.5, double.infinity);

        final scrollDevices = <PointerDeviceKind>{
          PointerDeviceKind.trackpad,
          if (_tool == _Tool.hand || widget.readOnly) ...PointerDeviceKind.values,
          if (_stylusSeen) PointerDeviceKind.touch,
        };

        return ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(dragDevices: scrollDevices, scrollbars: true),
          child: SingleChildScrollView(
            controller: _scroll,
            child: Center(
              child: Container(
                width: width,
                height: height,
                margin: const EdgeInsets.symmetric(vertical: 0),
                decoration: const BoxDecoration(
                  color: Colors.white,
                  boxShadow: [BoxShadow(color: Color(0x14000000), blurRadius: 6)],
                ),
                child: Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: _down,
                  onPointerMove: _move,
                  onPointerUp: _up,
                  onPointerCancel: _up,
                  child: RepaintBoundary(
                    child: CustomPaint(
                      painter: _StrokesPainter(
                        strokes: _sync.block(widget.blockId),
                        revision: _sync.revision,
                        scale: _scale,
                      ),
                      foregroundPainter: _LivePainter(
                        repaint: _livePaint,
                        points: () => _live,
                        stroke: () => _live == null ? null : _strokeFrom(_liveId ?? 'live', _live!),
                        scale: _scale,
                      ),
                      size: Size(width, height),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 저장된 선들 + 줄 노트 배경. 선이 바뀔 때만 다시 그린다
class _StrokesPainter extends CustomPainter {
  _StrokesPainter({required this.strokes, required this.revision, required this.scale});

  final List<Stroke> strokes;
  final int revision;
  final double scale;

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = const Color(0xFFE9ECF0)
      ..strokeWidth = 1;
    final gap = 48 * scale.clamp(0.6, 2.0);
    for (var y = gap; y < size.height; y += gap) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), line);
    }
    for (final s in strokes) {
      paintStroke(canvas, s, scale);
    }
  }

  @override
  bool shouldRepaint(_StrokesPainter old) => old.revision != revision || old.scale != scale || old.strokes.length != strokes.length;
}

/// 지금 그리고 있는 선 (손가락을 움직일 때마다 이것만 다시 그린다)
class _LivePainter extends CustomPainter {
  _LivePainter({required Listenable repaint, required this.points, required this.stroke, required this.scale})
      : super(repaint: repaint);

  final List<double>? Function() points;
  final Stroke? Function() stroke;
  final double scale;

  @override
  void paint(Canvas canvas, Size size) {
    final s = stroke();
    if (s != null) paintStroke(canvas, s, scale);
  }

  @override
  bool shouldRepaint(_LivePainter old) => true;
}

class _Action {
  _Action({this.added = const [], this.erased = const []});

  final List<Stroke> added;
  final List<Stroke> erased;

  _Action get inverse => _Action(added: erased, erased: added);
}

/// 메모 안에 보이는 손글씨 칸 (작게). 누르면 [DrawingScreen]
class DrawingPreview extends StatelessWidget {
  const DrawingPreview({super.key, required this.sync, required this.blockId, required this.onOpen, this.onRemove});

  final StrokeSync? sync;
  final String blockId;
  final VoidCallback onOpen;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final sync = this.sync;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Material(
        color: Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: Color(0xFFE1E4E8)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Semantics(
          button: true,
          label: '손글씨 열기',
          child: InkWell(
          onTap: onOpen,
          child: LayoutBuilder(
            builder: (context, box) {
              final width = box.maxWidth;
              final scale = width / paperUnits;
              final strokes = sync?.block(blockId) ?? const <Stroke>[];
              final bottom = (sync?.bottomOf(blockId) ?? 0) * scale;
              final height = (bottom + 24).clamp(120.0, 900.0);
              return SizedBox(
                height: height,
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: CustomPaint(
                        painter: _StrokesPainter(strokes: strokes, revision: sync?.revision ?? 0, scale: scale),
                      ),
                    ),
                    if (strokes.isEmpty)
                      Center(
                        child: Text(
                          sync == null || sync.loaded ? '눌러서 손글씨 쓰기' : (sync.error ?? '불러오는 중…'),
                          style: const TextStyle(fontSize: 15, color: AppColors.textSecondary),
                        ),
                      ),
                    Positioned(
                      left: 10,
                      top: 8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(color: MemoColors.soft, borderRadius: BorderRadius.circular(8)),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.draw_outlined, size: 14, color: MemoColors.primary),
                            SizedBox(width: 4),
                            Text('손글씨', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: MemoColors.primary)),
                          ],
                        ),
                      ),
                    ),
                    if (onRemove != null)
                      Positioned(
                        right: 0,
                        top: 0,
                        child: IconButton(
                          tooltip: '손글씨 칸 지우기',
                          onPressed: onRemove,
                          icon: const Icon(Icons.close, size: 20, color: AppColors.textSecondary),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
          ),
        ),
      ),
    );
  }
}
