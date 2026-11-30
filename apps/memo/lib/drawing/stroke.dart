import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui';

/// 종이 폭을 이 값으로 놓은 좌표를 쓴다 → 폰·태블릿 어디서 봐도 같은 비율로 보인다
const double paperUnits = 1000;

/// 선 하나에 넣는 점 개수 상한 (넘으면 이어지는 새 선으로 나눈다. 서버 크기 제한)
const int maxStrokePoints = 700;

enum StrokeTool { pen, marker }

/// 손글씨 선 하나. 좌표는 종이 단위(폭 1000), 필압은 0~1
class Stroke {
  Stroke({
    required this.id,
    required this.blockId,
    required this.tool,
    required this.color,
    required this.width,
    required this.points,
  });

  final String id;
  final String blockId;
  final StrokeTool tool;
  final int color;
  final double width;

  /// x, y, 필압 순서로 이어 붙인 값
  final List<double> points;

  int get length => points.length ~/ 3;
  double x(int i) => points[i * 3];
  double y(int i) => points[i * 3 + 1];
  double p(int i) => points[i * 3 + 2];

  Rect? _bounds;
  Rect get bounds => _bounds ??= _computeBounds();

  Rect _computeBounds() {
    if (points.isEmpty) return Rect.zero;
    var l = x(0), r = x(0), t = y(0), b = y(0);
    for (var i = 1; i < length; i++) {
      l = math.min(l, x(i));
      r = math.max(r, x(i));
      t = math.min(t, y(i));
      b = math.max(b, y(i));
    }
    return Rect.fromLTRB(l, t, r, b).inflate(width);
  }

  /// 서버에 보내는 모양: 좌표는 0.1 단위 정수, 필압은 0~100 정수
  String encode() => jsonEncode({
        't': tool.name,
        'c': color,
        'w': (width * 10).round() / 10,
        'p': [
          for (var i = 0; i < length; i++) ...[
            (x(i) * 10).round(),
            (y(i) * 10).round(),
            (p(i) * 100).round(),
          ],
        ],
      });

  static Stroke? decode(String id, String blockId, String data) {
    try {
      final j = jsonDecode(data) as Map<String, dynamic>;
      final raw = (j['p'] as List<dynamic>).cast<num>();
      final pts = <double>[];
      for (var i = 0; i + 2 < raw.length; i += 3) {
        pts
          ..add(raw[i] / 10)
          ..add(raw[i + 1] / 10)
          ..add(raw[i + 2] / 100);
      }
      return Stroke(
        id: id,
        blockId: blockId,
        tool: j['t'] == 'marker' ? StrokeTool.marker : StrokeTool.pen,
        color: (j['c'] as num).toInt(),
        width: (j['w'] as num).toDouble(),
        points: pts,
      );
    } catch (_) {
      return null;
    }
  }

  /// 점 (x, y)에서 반지름 [r] 안에 이 선이 지나가는지 (지우개)
  bool hits(double px, double py, double r) {
    if (!bounds.inflate(r).contains(Offset(px, py))) return false;
    final reach = r + width / 2;
    if (length == 1) return (Offset(x(0), y(0)) - Offset(px, py)).distance <= reach;
    for (var i = 1; i < length; i++) {
      if (_segmentDistance(px, py, x(i - 1), y(i - 1), x(i), y(i)) <= reach) return true;
    }
    return false;
  }
}

double _segmentDistance(double px, double py, double ax, double ay, double bx, double by) {
  final dx = bx - ax, dy = by - ay;
  final len2 = dx * dx + dy * dy;
  var t = len2 == 0 ? 0.0 : ((px - ax) * dx + (py - ay) * dy) / len2;
  t = t.clamp(0.0, 1.0);
  final cx = ax + t * dx, cy = ay + t * dy;
  return math.sqrt((px - cx) * (px - cx) + (py - cy) * (py - cy));
}

/// 선 그리기. [scale] = 화면 픽셀 / 종이 단위
void paintStroke(Canvas canvas, Stroke s, double scale) {
  if (s.length == 0) return;
  final color = Color(s.color);
  final paint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = s.tool == StrokeTool.marker ? StrokeCap.square : StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..isAntiAlias = true;

  if (s.length == 1) {
    canvas.drawCircle(
      Offset(s.x(0) * scale, s.y(0) * scale),
      s.width * scale / 2,
      Paint()..color = s.tool == StrokeTool.marker ? color.withValues(alpha: 0.35) : color,
    );
    return;
  }

  if (s.tool == StrokeTool.marker) {
    // 형광펜: 굵기 일정, 반투명. 한 번에 그려야 겹친 부분이 진해지지 않는다
    paint
      ..color = color.withValues(alpha: 0.35)
      ..strokeWidth = s.width * scale;
    canvas.drawPath(_smoothPath(s, scale), paint);
    return;
  }

  // 펜: 필압에 따라 굵기가 바뀐다 (손가락·마우스는 필압이 일정해서 고른 굵기)
  final varying = _pressureVaries(s);
  if (!varying) {
    paint
      ..color = color
      ..strokeWidth = s.width * scale;
    canvas.drawPath(_smoothPath(s, scale), paint);
    return;
  }
  paint.color = color;
  for (var i = 1; i < s.length; i++) {
    final pr = (s.p(i - 1) + s.p(i)) / 2;
    paint.strokeWidth = s.width * scale * (0.35 + 1.3 * pr);
    canvas.drawLine(Offset(s.x(i - 1) * scale, s.y(i - 1) * scale), Offset(s.x(i) * scale, s.y(i) * scale), paint);
  }
}

bool _pressureVaries(Stroke s) {
  final first = s.p(0);
  for (var i = 1; i < s.length; i++) {
    if ((s.p(i) - first).abs() > 0.02) return true;
  }
  return false;
}

/// 점 사이를 부드럽게 (중간점 기준 2차 곡선)
Path _smoothPath(Stroke s, double scale) {
  final path = Path()..moveTo(s.x(0) * scale, s.y(0) * scale);
  if (s.length == 2) {
    path.lineTo(s.x(1) * scale, s.y(1) * scale);
    return path;
  }
  for (var i = 1; i < s.length - 1; i++) {
    final cx = s.x(i) * scale, cy = s.y(i) * scale;
    final mx = (s.x(i) + s.x(i + 1)) / 2 * scale, my = (s.y(i) + s.y(i + 1)) / 2 * scale;
    path.quadraticBezierTo(cx, cy, mx, my);
  }
  path.lineTo(s.x(s.length - 1) * scale, s.y(s.length - 1) * scale);
  return path;
}
