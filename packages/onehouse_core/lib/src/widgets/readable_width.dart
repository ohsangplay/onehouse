import 'package:flutter/widgets.dart';

/// 태블릿처럼 넓은 화면에서 내용 폭 (폰에서는 영향 없음)
const double kReadableWidth = 640;

/// 넓은 화면에서 내용을 가운데 [maxWidth] 폭으로 모은다. 폭이 좁으면 그대로.
/// 양옆을 여백으로 채워서 안쪽 위젯은 폰에서와 똑같은(꽉 찬) 제약을 받는다.
class ReadableWidth extends StatelessWidget {
  const ReadableWidth({super.key, required this.child, this.maxWidth = kReadableWidth});

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        if (!box.hasBoundedWidth || box.maxWidth <= maxWidth) return child;
        return Padding(
          padding: EdgeInsets.symmetric(horizontal: (box.maxWidth - maxWidth) / 2),
          child: child,
        );
      },
    );
  }
}
