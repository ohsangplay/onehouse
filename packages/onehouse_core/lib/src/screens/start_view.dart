import 'package:flutter/material.dart';

import '../space_config.dart';
import '../theme.dart';
import '../widgets/links.dart';
import '../widgets/readable_width.dart';

/// 가계부·메모집이 하나도 없을 때 보이는 시작 화면
class StartView extends StatelessWidget {
  const StartView({
    super.key,
    required this.space,
    required this.onCreate,
    required this.onJoin,
    this.onTransfer,
    this.onPhoneLogin,
    this.privacyUrl,
  });

  final SpaceConfig space;
  final VoidCallback onCreate;
  final VoidCallback onJoin;
  /// 없으면 "기존 기기에서 이전하기"를 숨긴다 (웹 버전)
  final VoidCallback? onTransfer;

  /// 웹: "폰 앱으로 로그인" (폰과 같은 멤버로). 있으면 맨 위 버튼
  final VoidCallback? onPhoneLogin;

  /// 있으면 맨 아래에 개인정보처리방침 링크
  final String? privacyUrl;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return Scaffold(
      backgroundColor: AppColors.surface,
      body: ReadableWidth(child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 64,
                      height: 64,
                      decoration: BoxDecoration(color: primary, borderRadius: BorderRadius.circular(18)),
                      child: Icon(space.icon, color: Colors.white, size: 34),
                    ),
                    const SizedBox(height: 20),
                    Text(
                      space.appName,
                      style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w700, height: 1.3),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      '${space.tagline}\n회원가입 없이 바로 시작해요.',
                      style: const TextStyle(fontSize: 16, height: 1.6, color: AppColors.textSecondary),
                    ),
                  ],
                ),
              ),
              if (onPhoneLogin != null) ...[
                FilledButton.icon(
                  onPressed: onPhoneLogin,
                  icon: const Icon(Icons.qr_code_2),
                  label: const Text('폰 앱으로 로그인'),
                ),
                const Padding(
                  padding: EdgeInsets.fromLTRB(4, 8, 4, 16),
                  child: Text(
                    '폰에서 쓰던 메모집을 그대로 써요. 처음이라면 아래에서 새로 시작하세요.',
                    style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
                  ),
                ),
                OutlinedButton(onPressed: onCreate, child: Text('새 ${space.noun} 만들기')),
              ] else
                FilledButton(onPressed: onCreate, child: Text('새 ${space.noun} 만들기')),
              const SizedBox(height: 12),
              OutlinedButton(onPressed: onJoin, child: const Text('초대코드로 참여하기')),
              const SizedBox(height: 4),
              if (onTransfer != null)
              TextButton(
                onPressed: onTransfer,
                style: TextButton.styleFrom(foregroundColor: primary, minimumSize: const Size.fromHeight(48)),
                child: const Text('기존 기기에서 이전하기', style: TextStyle(fontSize: 15)),
              ),
              if (privacyUrl != null)
                TextButton(
                  onPressed: () => openExternal(context, privacyUrl!),
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.textSecondary,
                    minimumSize: const Size.fromHeight(36),
                  ),
                  child: const Text('개인정보처리방침', style: TextStyle(fontSize: 13)),
                ),
            ],
          ),
        ),
      )),
    );
  }
}
