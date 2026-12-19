import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:klara_session/klara_session.dart';
import 'package:klara_ui/klara_ui.dart';

/// Round account picture; without one, the initials on a colour that always
/// stays the same for the account.
class AvatarView extends StatelessWidget {
  const AvatarView({super.key, required this.account, required this.size});

  final Account account;
  final double size;

  static const _colors = [
    (Color(0xFF6E8BFF), Color(0xFF4453D6)),
    (Color(0xFFFF9F6B), Color(0xFFD9542B)),
    (Color(0xFF5CCB9B), Color(0xFF1E8A63)),
    (Color(0xFFC98BFF), Color(0xFF7F3FC4)),
    (Color(0xFF63C4E8), Color(0xFF2176A8)),
    (Color(0xFFF48FB1), Color(0xFFB8406A)),
  ];

  @override
  Widget build(BuildContext context) {
    final sum = account.userName.codeUnits.fold(0, (a, b) => a + b);
    final (top, bottom) = _colors[sum % _colors.length];
    final plain = DecoratedBox(
      decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [top, bottom])),
      child: Center(
        child: Text(account.initials, style: uiText(size: size * 0.38, weight: FontWeight.w500, color: const Color(0xFFFFFFFF))),
      ),
    );
    final icon = account.icon;
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1;
    return SizedBox.square(
      dimension: size,
      child: ClipOval(
        child: icon == null
            ? plain
            : Image.file(
                File(icon),
                // The file keeps its name when the picture changes.
                key: ValueKey('$icon ${FileStat.statSync(icon).modified}'),
                fit: BoxFit.cover,
                cacheWidth: math.max(32, (size * dpr).round()),
                gaplessPlayback: true,
                errorBuilder: (_, _, _) => plain,
              ),
      ),
    );
  }
}
