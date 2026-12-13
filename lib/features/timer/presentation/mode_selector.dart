import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/tokens.dart';
import '../domain/timer_mode.dart';
import 'timer_notifier.dart';

class ModeSelector extends ConsumerWidget {
  const ModeSelector({super.key, required this.viewportSize});

  final Size viewportSize;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activeMode = ref.watch(timerProvider.select((s) => s.mode));
    final colors = context.tawtColors;
    final fontSize = TawtFluid.pillFontSize(viewportSize);
    final hPad = TawtFluid.pillHorizontalPadding(viewportSize);
    final vPad = TawtFluid.pillVerticalPadding(viewportSize);

    return Wrap(
      alignment: WrapAlignment.center,
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final mode in TimerMode.values)
          _ModePill(
            label: mode.label,
            isActive: mode == activeMode,
            fontSize: fontSize,
            horizontalPadding: hPad,
            verticalPadding: vPad,
            colors: colors,
            onTap: () => ref.read(timerProvider.notifier).switchMode(mode),
          ),
      ],
    );
  }
}

class _ModePill extends StatelessWidget {
  const _ModePill({
    required this.label,
    required this.isActive,
    required this.fontSize,
    required this.horizontalPadding,
    required this.verticalPadding,
    required this.colors,
    required this.onTap,
  });

  final String label;
  final bool isActive;
  final double fontSize;
  final double horizontalPadding;
  final double verticalPadding;
  final TawtColors colors;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: isActive,
      label: label,
      child: Material(
        color: isActive ? colors.pillActiveBackground : Colors.transparent,
        shape: StadiumBorder(
          side: isActive
              ? BorderSide.none
              : BorderSide(color: colors.pillInactiveBorder, width: 1),
        ),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 40),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: horizontalPadding,
                vertical: verticalPadding,
              ),
              child: Center(
                widthFactor: 1,
                child: Text(
                  label,
                  style: TextStyle(
                    fontFamily: 'Geist',
                    fontSize: fontSize,
                    fontWeight: FontWeight.w500,
                    color: isActive
                        ? colors.pillActiveText
                        : colors.pillInactiveText,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
