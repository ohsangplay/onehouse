import 'package:flutter/widgets.dart';

/// 이 폭부터 태블릿 화면: 메모집 안은 왼쪽 메모 목록 + 오른쪽 메모 두 칸
const double kWideLayout = 720;

/// 두 칸 화면의 왼쪽(메모 목록) 폭
const double kListPaneWidth = 380;

/// 메모 쓰는 화면의 최대 글 폭 (가로로 눕힌 태블릿에서 줄이 너무 길어지지 않게)
const double kEditorWidth = 760;

bool isWideLayout(BuildContext context) => MediaQuery.sizeOf(context).width >= kWideLayout;
