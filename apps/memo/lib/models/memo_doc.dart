// 글 메모 본문 = 글·체크 항목·손글씨 칸을 섞어 쓰는 문서.
//
// 서버에는 지금처럼 글(body) 하나로 저장하고, 줄 머리로 종류를 나눈다.
//   - `☐ 우유` / `☑ 우유` : 체크 항목 (안 함 / 함)
//   - `⟦손글씨:abc123⟧`  : 손글씨 칸 (선은 서버의 memo_strokes에 따로)
//   - 나머지 줄          : 글
// 덕분에 동시에 고쳐도 지금처럼 줄 단위로 합쳐지고, 옛 버전 앱에서도 글로 읽힌다.
import 'dart:math';

const checkOpen = '☐ ';
const checkDone = '☑ ';
final _drawLine = RegExp(r'^⟦손글씨:([A-Za-z0-9_-]{6,40})⟧$');

sealed class DocPart {
  const DocPart();
}

/// 여러 줄 글 (줄바꿈 포함)
class TextPart extends DocPart {
  const TextPart(this.text);
  final String text;
  @override
  bool operator ==(Object other) => other is TextPart && other.text == text;
  @override
  int get hashCode => text.hashCode;
  @override
  String toString() => 'Text(${text.replaceAll('\n', r'\n')})';
}

/// 체크 항목 한 줄
class CheckPart extends DocPart {
  const CheckPart(this.text, {this.checked = false});
  final String text;
  final bool checked;
  @override
  bool operator ==(Object other) => other is CheckPart && other.text == text && other.checked == checked;
  @override
  int get hashCode => Object.hash(text, checked);
  @override
  String toString() => 'Check($checked, $text)';
}

/// 손글씨 칸
class DrawPart extends DocPart {
  const DrawPart(this.id);
  final String id;
  @override
  bool operator ==(Object other) => other is DrawPart && other.id == id;
  @override
  int get hashCode => id.hashCode;
  @override
  String toString() => 'Draw($id)';
}

/// 본문 → 조각들. 이어진 글 줄은 하나의 글 조각으로 묶는다. 빈 본문은 빈 글 조각 하나.
List<DocPart> parseDoc(String body) {
  final parts = <DocPart>[];
  final text = <String>[];
  void flush() {
    if (text.isEmpty) return;
    parts.add(TextPart(text.join('\n')));
    text.clear();
  }

  for (final line in body.split('\n')) {
    final draw = _drawLine.firstMatch(line);
    if (draw != null) {
      flush();
      parts.add(DrawPart(draw.group(1)!));
    } else if (line.startsWith(checkOpen) || line.startsWith(checkDone)) {
      flush();
      parts.add(CheckPart(line.substring(2), checked: line.startsWith(checkDone)));
    } else {
      text.add(line);
    }
  }
  flush();
  return parts;
}

/// 조각들 → 본문. parseDoc과 짝이 맞는다: serializeDoc(parseDoc(s)) == s
String serializeDoc(List<DocPart> parts) => parts.map(partLine).join('\n');

String partLine(DocPart p) => switch (p) {
      TextPart(:final text) => text,
      CheckPart(:final text, :final checked) => '${checked ? checkDone : checkOpen}${text.replaceAll('\n', ' ')}',
      DrawPart(:final id) => '⟦손글씨:$id⟧',
    };

/// 붙어 있는 글 조각을 하나로 합친다 (조각을 지우거나 옮긴 뒤)
List<DocPart> normalizeDoc(List<DocPart> parts) {
  final out = <DocPart>[];
  for (final p in parts) {
    final last = out.isEmpty ? null : out.last;
    if (p is TextPart && last is TextPart) {
      out[out.length - 1] = TextPart('${last.text}\n${p.text}');
    } else {
      out.add(p);
    }
  }
  return out.isEmpty ? [const TextPart('')] : out;
}

/// 목록·충돌 화면에 보여줄 글: 손글씨 칸 표시만 사람이 읽을 수 있게 바꾼다
String displayDoc(String body) => body.replaceAllMapped(
      RegExp(r'^⟦손글씨:[A-Za-z0-9_-]{6,40}⟧$', multiLine: true),
      (_) => '✏️ 손글씨',
    );

bool hasDrawing(String body) => RegExp(r'^⟦손글씨:', multiLine: true).hasMatch(body);

final _rand = Random.secure();
const _alphabet = 'abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789';

/// 손글씨 칸·선 id (서버가 같은 모양만 받는다)
String newPartId([int length = 12]) =>
    List.generate(length, (_) => _alphabet[_rand.nextInt(_alphabet.length)]).join();
