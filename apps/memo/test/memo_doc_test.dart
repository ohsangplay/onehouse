import 'package:flutter_test/flutter_test.dart';
import 'package:memo/models/memo_doc.dart';

void main() {
  const samples = [
    '',
    '그냥 글',
    '장보기\n☐ 우유\n☑ 계란\n\n다음 주\n⟦손글씨:abc123⟧\n끝',
    '☐ a\n☐ b',
    '☐ a\n',
    '\n\n☐ a\n\n',
    '⟦손글씨:abcdef⟧',
    '☐없음 (띄어쓰기 없으면 글)\n⟦손글씨:짧음⟧',
  ];

  test('본문 → 조각 → 본문이 그대로', () {
    for (final s in samples) {
      expect(serializeDoc(parseDoc(s)), s, reason: s);
    }
  });

  test('조각 나누기', () {
    expect(parseDoc('장보기\n☐ 우유\n☑ 계란\n⟦손글씨:abc123⟧\n끝'), [
      const TextPart('장보기'),
      const CheckPart('우유'),
      const CheckPart('계란', checked: true),
      const DrawPart('abc123'),
      const TextPart('끝'),
    ]);
    expect(parseDoc(''), [const TextPart('')]);
    expect(parseDoc('☐없음'), [const TextPart('☐없음')]);
  });

  test('붙은 글 조각 합치기', () {
    expect(normalizeDoc([const TextPart('a'), const TextPart('b'), const CheckPart('c')]),
        [const TextPart('a\nb'), const CheckPart('c')]);
    expect(normalizeDoc([]), [const TextPart('')]);
  });

  test('목록 미리보기', () {
    expect(displayDoc('위\n⟦손글씨:abc123⟧\n☐ 우유'), '위\n✏️ 손글씨\n☐ 우유');
    expect(hasDrawing('a\n⟦손글씨:abc123⟧'), isTrue);
  });

  test('id 모양', () {
    expect(RegExp(r'^[A-Za-z0-9_-]{6,40}$').hasMatch(newPartId()), isTrue);
  });
}
