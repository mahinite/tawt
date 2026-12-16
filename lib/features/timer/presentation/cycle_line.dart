import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/tokens.dart';
import '../../../features/settings/presentation/settings_notifier.dart';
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
    final iconSize = TawtFluid.controlIconSize(viewportSize);

    final nextMode = TimerEngine.nextModeFor(
      timerState,
      ref.read(settingsProvider).copyWith(longBreakInterval: longBreakInterval),
    );

    final isCompact = layoutMode == LayoutMode.compact;

    final resetCycleAction = _ResetCycleAction(
      cycleCount: timerState.cycleCount,
      iconSize: iconSize,
      color: colors.textSecondary,
      onReset: () => ref.read(timerProvider.notifier).resetCycleCount(),
    );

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
        const SizedBox(width: 8),
        resetCycleAction,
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

class _ResetCycleAction extends StatefulWidget {
  const _ResetCycleAction({
    required this.cycleCount,
    required this.iconSize,
    required this.color,
    required this.onReset,
  });

  final int cycleCount;
  final double iconSize;
  final Color color;
  final VoidCallback onReset;

  @override
  State<_ResetCycleAction> createState() => _ResetCycleActionState();
}

class _ResetCycleActionState extends State<_ResetCycleAction> {
  @override
  Widget build(BuildContext context) {
    if (widget.cycleCount == 0) {
      return const SizedBox.shrink();
    }

    return Tooltip(
      message: 'Reset cycle count',
      child: Material(
        color: Colors.transparent,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: () => _showResetConfirmation(context),
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Icon(
              Icons.refresh_rounded,
              size: widget.iconSize,
              color: widget.color,
            ),
          ),
        ),
      ),
    );
  }

  void _showResetConfirmation(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Reset cycle count?'),
        content: const Text(
          'This will reset the completed Pomodoro cycle count to zero. The current timer will not be affected.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              widget.onReset();
              Navigator.of(dialogContext).pop();
            },
            child: const Text('Reset'),
          ),
        ],
      ),
    );
  }
}
