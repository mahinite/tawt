import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/tokens.dart';
import 'timer_notifier.dart';

class TimerControls extends ConsumerWidget {
  const TimerControls({super.key, required this.viewportSize});

  static const double _horizontalPadding = 12.0;
  static const double _verticalPadding = 10.0;
  static const double _borderWidth = 1.5;
  static const double _buttonGap = 14.0;
  static const double _secondaryButtonSize = 48.0;
  static const double _primaryButtonSize = 60.0;

  static const double intrinsicWidth =
      _horizontalPadding * 2 +
      _borderWidth * 2 +
      _secondaryButtonSize * 2 +
      _primaryButtonSize +
      _buttonGap * 2; // 211.0
  static const double intrinsicHeight =
      _verticalPadding * 2 + _borderWidth * 2 + _primaryButtonSize; // 83.0

  final Size viewportSize;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isRunning = ref.watch(timerProvider.select((s) => s.running));
    final notifier = ref.read(timerProvider.notifier);
    final colors = context.tawtColors;
    final iconSize = TawtFluid.controlIconSize(viewportSize);
    final mainIconSize = TawtFluid.controlMainIconSize(viewportSize);

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: _horizontalPadding,
        vertical: _verticalPadding,
      ),
      decoration: ShapeDecoration(
        color: colors.controlContainerFill,
        shape: StadiumBorder(
          side: BorderSide(color: colors.border, width: _borderWidth),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _SecondaryControlButton(
            tooltip: 'Reset Timer',
            icon: Icons.refresh_rounded,
            iconSize: iconSize,
            color: colors.textPrimary,
            onTap: notifier.reset,
          ),
          const SizedBox(width: _buttonGap),
          _PrimaryControlButton(
            tooltip: isRunning ? 'Pause Timer' : 'Start Timer',
            icon: isRunning ? Icons.pause_rounded : Icons.play_arrow_rounded,
            iconSize: mainIconSize,
            colors: colors,
            onTap: notifier.toggle,
          ),
          const SizedBox(width: _buttonGap),
          _SecondaryControlButton(
            tooltip: 'Skip',
            icon: Icons.skip_next_rounded,
            iconSize: iconSize,
            color: colors.textPrimary,
            onTap: notifier.skip,
          ),
        ],
      ),
    );
  }
}

class VerticalTimerControls extends ConsumerWidget {
  const VerticalTimerControls({super.key, required this.viewportSize});

  static const double _horizontalPadding = 10.0;
  static const double _verticalPadding = 12.0;
  static const double _borderWidth = 1.5;
  static const double _buttonGap = 10.0;
  static const double _secondaryButtonSize = 48.0;
  static const double _primaryButtonSize = 60.0;

  static const double intrinsicWidth =
      _horizontalPadding * 2 + _borderWidth * 2 + _primaryButtonSize; // 83.0
  static const double intrinsicHeight =
      _verticalPadding * 2 +
      _borderWidth * 2 +
      _secondaryButtonSize * 2 +
      _primaryButtonSize +
      _buttonGap * 2; // 203.0

  final Size viewportSize;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isRunning = ref.watch(timerProvider.select((s) => s.running));
    final notifier = ref.read(timerProvider.notifier);
    final colors = context.tawtColors;
    final iconSize = TawtFluid.controlIconSize(viewportSize);
    final mainIconSize = TawtFluid.controlMainIconSize(viewportSize);

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: _horizontalPadding,
        vertical: _verticalPadding,
      ),
      decoration: ShapeDecoration(
        color: colors.controlContainerFill,
        shape: StadiumBorder(
          side: BorderSide(color: colors.border, width: _borderWidth),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _SecondaryControlButton(
            tooltip: 'Reset Timer',
            icon: Icons.refresh_rounded,
            iconSize: iconSize,
            color: colors.textPrimary,
            onTap: notifier.reset,
          ),
          const SizedBox(height: _buttonGap),
          _PrimaryControlButton(
            tooltip: isRunning ? 'Pause Timer' : 'Start Timer',
            icon: isRunning ? Icons.pause_rounded : Icons.play_arrow_rounded,
            iconSize: mainIconSize,
            colors: colors,
            onTap: notifier.toggle,
          ),
          const SizedBox(height: _buttonGap),
          _SecondaryControlButton(
            tooltip: 'Skip',
            icon: Icons.skip_next_rounded,
            iconSize: iconSize,
            color: colors.textPrimary,
            onTap: notifier.skip,
          ),
        ],
      ),
    );
  }
}

class _SecondaryControlButton extends StatelessWidget {
  const _SecondaryControlButton({
    required this.tooltip,
    required this.icon,
    required this.iconSize,
    required this.color,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final double iconSize;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: 48,
            height: 48,
            child: Icon(icon, size: iconSize, color: color),
          ),
        ),
      ),
    );
  }
}

class _PrimaryControlButton extends StatelessWidget {
  const _PrimaryControlButton({
    required this.tooltip,
    required this.icon,
    required this.iconSize,
    required this.colors,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final double iconSize;
  final TawtColors colors;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: colors.controlPrimaryFill,
        shape: CircleBorder(
          side: BorderSide(color: colors.border, width: 1),
        ),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: 60,
            height: 60,
            child: Icon(
              icon,
              size: iconSize,
              color: colors.textPrimary,
            ),
          ),
        ),
      ),
    );
  }
}
