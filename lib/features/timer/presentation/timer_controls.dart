import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/tokens.dart';
import 'timer_notifier.dart';

class TimerControls extends ConsumerWidget {
  const TimerControls({super.key, required this.viewportSize});

  final Size viewportSize;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isRunning = ref.watch(timerProvider.select((s) => s.running));
    final notifier = ref.read(timerProvider.notifier);
    final colors = context.tawtColors;
    final iconSize = TawtFluid.controlIconSize(viewportSize);
    final mainIconSize = TawtFluid.controlMainIconSize(viewportSize);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: ShapeDecoration(
        color: colors.controlContainerFill,
        shape: StadiumBorder(
          side: BorderSide(color: colors.border, width: 1.5),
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
          const SizedBox(width: 14),
          _PrimaryControlButton(
            tooltip: isRunning ? 'Pause Timer' : 'Start Timer',
            icon: isRunning ? Icons.pause_rounded : Icons.play_arrow_rounded,
            iconSize: mainIconSize,
            colors: colors,
            onTap: notifier.toggle,
          ),
          const SizedBox(width: 14),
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

  final Size viewportSize;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isRunning = ref.watch(timerProvider.select((s) => s.running));
    final notifier = ref.read(timerProvider.notifier);
    final colors = context.tawtColors;
    final iconSize = TawtFluid.controlIconSize(viewportSize);
    final mainIconSize = TawtFluid.controlMainIconSize(viewportSize);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
      decoration: ShapeDecoration(
        color: colors.controlContainerFill,
        shape: StadiumBorder(
          side: BorderSide(color: colors.border, width: 1.5),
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
          const SizedBox(height: 10),
          _PrimaryControlButton(
            tooltip: isRunning ? 'Pause Timer' : 'Start Timer',
            icon: isRunning ? Icons.pause_rounded : Icons.play_arrow_rounded,
            iconSize: mainIconSize,
            colors: colors,
            onTap: notifier.toggle,
          ),
          const SizedBox(height: 10),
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
