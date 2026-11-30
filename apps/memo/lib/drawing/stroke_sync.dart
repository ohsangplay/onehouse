import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:onehouse_core/onehouse_core.dart';

import 'stroke.dart';

/// 메모 하나의 손글씨 선들을 서버와 맞춘다.
///
/// - 내가 그리거나 지운 건 화면에 바로 반영하고, 보낼 줄에 넣어 순서대로 보낸다 (실패하면 잠시 뒤 다시)
/// - [refresh]는 지난번 뒤로 바뀐 선만 받아 온다 (다른 사람이 그린 선·지운 선)
/// - 아직 보내지 못한 내 작업이 있는 선은 서버 내용으로 덮지 않는다
class StrokeSync extends ChangeNotifier {
  StrokeSync({required this.api, required this.memoPath});

  final ApiClient api;

  /// /notebooks/:nb/memos/:id
  final String memoPath;

  final Map<String, Stroke> _strokes = {};
  final List<_Op> _queue = [];
  String? _cursor;
  bool _loading = false;
  bool _sending = false;
  bool _disposed = false;
  Timer? _retry;

  bool loaded = false;
  String? error;

  /// 선이 바뀔 때마다 1씩 오른다 (그림을 다시 그릴지 판단)
  int revision = 0;

  bool get hasPending => _queue.isNotEmpty || _sending;

  List<Stroke> block(String blockId) => [
        for (final s in _strokes.values)
          if (s.blockId == blockId) s,
      ];

  /// 칸 안에서 가장 아래 선의 y (종이 단위). 선이 없으면 0
  double bottomOf(String blockId) {
    var b = 0.0;
    for (final s in _strokes.values) {
      if (s.blockId == blockId && s.bounds.bottom > b) b = s.bounds.bottom;
    }
    return b;
  }

  Future<void> refresh() async {
    if (_loading || _disposed) return;
    _loading = true;
    try {
      final since = _cursor;
      final res = await api.get('$memoPath/strokes${since == null ? '' : '?since=${Uri.encodeQueryComponent(since)}'}');
      if (_disposed) return;
      final busy = _busyIds();
      var changed = false;
      for (final raw in (res['strokes'] as List<dynamic>).cast<Map<String, dynamic>>()) {
        final id = raw['id'] as String;
        if (busy.contains(id)) continue;
        if (raw['deleted'] == true) {
          changed |= _strokes.remove(id) != null;
        } else if (!_strokes.containsKey(id)) {
          final s = Stroke.decode(id, raw['block_id'] as String, raw['data'] as String);
          if (s != null) {
            _strokes[id] = s;
            changed = true;
          }
        }
      }
      _cursor = res['cursor'] as String?;
      error = null;
      if (!loaded || changed) {
        loaded = true;
        _changed();
      }
    } on ApiException catch (e) {
      error = e.message;
      if (!loaded) _changed();
    } catch (_) {
      error = '오프라인이라 손글씨를 불러오지 못했어요.';
      if (!loaded) _changed();
    } finally {
      _loading = false;
    }
  }

  /// 그리기 (되돌리기로 지운 선을 다시 살릴 때도)
  void add(List<Stroke> strokes) {
    if (strokes.isEmpty) return;
    for (final s in strokes) {
      _strokes[s.id] = s;
    }
    _queue.add(_Op.add(strokes));
    _changed();
    _send();
  }

  /// 지우기
  void erase(List<String> ids) {
    if (ids.isEmpty) return;
    for (final id in ids) {
      _strokes.remove(id);
    }
    _queue.add(_Op.erase(ids));
    _changed();
    _send();
  }

  Stroke? operator [](String id) => _strokes[id];

  /// 보내지 못한 작업을 지금 보낸다 (그림 화면을 나갈 때)
  Future<void> flush() async {
    for (var i = 0; i < 40 && (_queue.isNotEmpty || _sending) && !_disposed; i++) {
      if (!_sending) await _send();
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  Set<String> _busyIds() => {
        for (final op in _queue) ...op.ids,
      };

  Future<void> _send() async {
    if (_sending || _queue.isEmpty || _disposed) return;
    _sending = true;
    _retry?.cancel();
    try {
      while (_queue.isNotEmpty && !_disposed) {
        final op = _queue.first;
        if (op.strokes != null) {
          // 서버는 한 번에 100개까지
          for (var i = 0; i < op.strokes!.length; i += 100) {
            final part = op.strokes!.sublist(i, (i + 100).clamp(0, op.strokes!.length));
            await api.post('$memoPath/strokes', {
              'strokes': [
                for (final s in part) {'id': s.id, 'block_id': s.blockId, 'data': s.encode()},
              ],
            });
          }
        } else {
          for (var i = 0; i < op.ids.length; i += 500) {
            await api.post('$memoPath/strokes/delete', {'ids': op.ids.sublist(i, (i + 500).clamp(0, op.ids.length))});
          }
        }
        _queue.removeAt(0);
      }
      error = null;
    } on ApiException catch (e) {
      // 서버가 거절한 작업(개수 초과 등)은 버리고 알려 준다
      error = e.message;
      if (_queue.isNotEmpty) {
        final op = _queue.removeAt(0);
        if (op.strokes != null) {
          for (final s in op.strokes!) {
            _strokes.remove(s.id);
          }
        }
      }
      _changed();
      if (_queue.isNotEmpty) _retry = Timer(const Duration(seconds: 1), _send);
    } catch (_) {
      // 오프라인 등: 잠시 뒤 다시
      _retry = Timer(const Duration(seconds: 5), _send);
    } finally {
      _sending = false;
    }
  }

  void _changed() {
    revision++;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _retry?.cancel();
    super.dispose();
  }
}

class _Op {
  _Op.add(List<Stroke> s)
      : strokes = s,
        ids = [for (final x in s) x.id];
  _Op.erase(this.ids) : strokes = null;

  final List<Stroke>? strokes;
  final List<String> ids;
}
