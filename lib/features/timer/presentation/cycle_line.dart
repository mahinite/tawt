import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/tokens.dart';
import '../../settings/presentation/settings_notifier.dart';
import '../domain/timer_engine.dart';
import 'timer_notifier.dart';

class CycleLine extends ConsumerWidget {
  const CycleLine({
    super.key,
    required this.viewportSize,
    required this.layoutMode,
  });

  final Size viewportSize;
  final LayoutMode layoutMode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final timerState = ref.watch(timerProvider);
    final longBreakInterval =
        ref.watch(settingsProvider.select((s) => s.longBreakInterval));
    final colors = context.tawtColors;
    final fontSize = TawtFluid.statusFontSize(viewportSize);

    final nextMode = TimerEngine.nextModeFor(
      timerState,
      ref.read(settingsProvider).copyWith(longBreakInterval: longBreakInterval),
    );

    final isCompact = layoutMode == LayoutMode.compact;

    final content = Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 4,
      runSpacing: 2,
      children: [
        Text(
          'Cycles: ${timerState.cycleCount}',
          style: TextStyle(
            fontFamily: 'Geist',
            fontSize: fontSize,
            fontFeatures: const [FontFeature.tabularFigures()],
            color: colors.textSecondary,
          ),
        ),
        Tooltip(
          message: 'Reset cycle count',
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () => ref.read(timerProvider.notifier).resetCycleCount(),
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Icon(
                Icons.refresh_rounded,
                size: 15,
                color: colors.textSecondary,
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: Text(
            '•',
            style: TextStyle(
              fontSize: fontSize,
              color: colors.textFaint,
            ),
          ),
        ),
        Text(
          'Next: ${nextMode.label}',
          style: TextStyle(
            fontFamily: 'Geist',
            fontSize: fontSize,
            color: colors.textSecondary,
          ),
        ),
      ],
    );

    if (!isCompact) {
      return content;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      decoration: ShapeDecoration(
        color: colors.surfaceSubtle,
        shape: const StadiumBorder(),
      ),
      child: content,
    );
  }
}
