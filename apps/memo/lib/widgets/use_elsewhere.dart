import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:onehouse_core/onehouse_core.dart';

import '../screens/pc_login_screen.dart';
import '../services/memo_services.dart';
import '../theme.dart';

/// 폰 앱 글 쓰는 화면의 팁: PC 웹·AI 비서(에이전트)로도 쓸 수 있다는 안내.
/// - 두 팁 모두 기기마다 딱 한 번만 보인다 (보인 날을 기기에 남김. ✕는 지금 화면에서만 닫기)
/// - PC 팁 먼저, AI 비서 팁은 PC 팁을 본 날이 아닌 다른 날
/// - 웹에서는 보이지 않는다
const kWebAddress = '1h-memo.ohsangplay.com';

enum UseTip { pc, ai }

const _darkBrown = Color(0xFF6E3412);
const _bodyBrown = Color(0xFF5B4A3E);

/// 지금 보여 줄 팁 (없으면 null). 고르면서 "봤음"으로 남긴다
UseTip? pickUseTip(MemoServices s) {
  if (kIsWeb) return null;
  final today = DateTime.now().toIso8601String().substring(0, 10);
  final pcDay = s.store.tipSeen('pc');
  if (pcDay == null) {
    s.store.markTipSeen('pc', today);
    return UseTip.pc;
  }
  if (s.store.tipSeen('ai') == null && pcDay != today) {
    s.store.markTipSeen('ai', today);
    return UseTip.ai;
  }
  return null;
}

void openPcLogin(BuildContext context, MemoServices s) {
  Navigator.of(context).push(MaterialPageRoute(builder: (_) => PcLoginScreen(services: s)));
}

final _small = ButtonStyle(
  minimumSize: const WidgetStatePropertyAll(Size(0, 34)),
  padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 12)),
  textStyle: const WidgetStatePropertyAll(TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
  shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
);

class UseTipCard extends StatelessWidget {
  const UseTipCard({super.key, required this.tip, required this.services, required this.onClose});

  final UseTip tip;
  final MemoServices services;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final pc = tip == UseTip.pc;
    return Container(
      margin: const EdgeInsets.only(top: 4, bottom: 10),
      padding: const EdgeInsets.fromLTRB(14, 12, 6, 10),
      decoration: BoxDecoration(color: MemoColors.soft, borderRadius: BorderRadius.circular(14)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    pc ? '💻 긴 글은 PC에서 편하게' : '🤖 AI 비서에게 말로 맡겨 보세요',
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: _darkBrown),
                  ),
                ),
              ),
              IconButton(
                onPressed: onClose,
                tooltip: '닫기',
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                color: const Color(0xFF9A8A7E),
                icon: const Icon(Icons.close),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Text(
              pc
                  ? 'PC 웹 $kWebAddress 에서 QR만 찍으면 이 메모집 그대로 키보드로 쓸 수 있어요.'
                  : '웹 버전이 있어서, 브라우저를 쓰는 AI 비서(에이전트)가 메모를 대신 써 줄 수 있어요.',
              style: const TextStyle(fontSize: 13, height: 1.5, color: _bodyBrown),
            ),
          ),
          if (!pc)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(top: 8, right: 8),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xFFECDCCF)),
              ),
              child: const Text('“한지붕 메모 장보기에 우유랑 계란 추가해줘”', style: TextStyle(fontSize: 13)),
            ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                OutlinedButton(
                  onPressed: () => showUseElsewhereSheet(context, services),
                  style: _small.merge(OutlinedButton.styleFrom(
                    foregroundColor: MemoColors.primary,
                    backgroundColor: Colors.white,
                    side: const BorderSide(color: Color(0xFFD9C2B2)),
                  )),
                  child: const Text('자세히'),
                ),
                if (pc) ...[
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () => openPcLogin(context, services),
                    style: _small,
                    child: const Text('PC 로그인'),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// "폰 말고도 이렇게 써요": PC 웹·AI 비서 사용법
Future<void> showUseElsewhereSheet(BuildContext context, MemoServices s) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    backgroundColor: AppColors.surface,
    builder: (sheet) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(22, 0, 22, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('폰 말고도 이렇게 써요', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            const Text(
              '메모집은 하나, 쓰는 곳은 여러 곳. 어디서 써도 가족 폰에 바로 보여요.',
              style: TextStyle(fontSize: 13.5, height: 1.5, color: AppColors.textSecondary),
            ),
            const SizedBox(height: 10),
            const _SheetItem(
              icon: '💻',
              title: 'PC 웹',
              body: '$kWebAddress 을 열고, 이 앱의 💻 PC 로그인에서 QR을 찍거나 로그인 번호를 넣으면 끝. 회원가입 없어요.',
            ),
            const _SheetItem(
              icon: '🤖',
              title: 'AI 비서(에이전트)',
              body: 'AI 비서의 브라우저에서 같은 주소로 한 번 로그인해 두면, 말로 시켜도 메모를 써 줘요.\n'
                  '“이번 주 저녁 메뉴 메모 만들어줘”\n“여행 준비물에 충전기 추가해줘”',
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: () {
                Navigator.of(sheet).pop();
                openPcLogin(context, s);
              },
              icon: const Icon(Icons.laptop_mac, size: 20),
              label: const Text('PC 로그인 열기'),
              style: const ButtonStyle(minimumSize: WidgetStatePropertyAll(Size.fromHeight(50))),
            ),
            const SizedBox(height: 10),
            const Text(
              '공용 PC나 AI 비서는 다 쓰면 PC 로그인 목록에서 로그아웃할 수 있어요.',
              style: TextStyle(fontSize: 12, height: 1.5, color: AppColors.textSecondary),
            ),
          ],
        ),
      ),
    ),
  );
}

class _SheetItem extends StatelessWidget {
  const _SheetItem({required this.icon, required this.title, required this.body});

  final String icon;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: const BoxDecoration(border: Border(top: BorderSide(color: AppColors.divider))),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 38,
            height: 38,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: MemoColors.soft, borderRadius: BorderRadius.circular(10)),
            child: Text(icon, style: const TextStyle(fontSize: 18)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                const SizedBox(height: 3),
                Text(body, style: const TextStyle(fontSize: 13, height: 1.55, color: Color(0xFF5B524B))),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
