import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/tokens.dart';
import '../domain/timer_mode.dart';
import 'timer_notifier.dart';

class ModeSelector extends ConsumerWidget {
  const ModeSelector({
    super.key,
    required this.constraints,
    this.isLandscape = false,
  });

  final BoxConstraints constraints;
  final bool isLandscape;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activeMode = ref.watch(timerProvider.select((s) => s.mode));
    final colors = context.tawtColors;
    final fontSize = TawtFluid.pillFontSize(
      Size(constraints.maxWidth, constraints.maxHeight),
    );
    final hPad = TawtFluid.pillHorizontalPadding(
      Size(constraints.maxWidth, constraints.maxHeight),
    );
    final vPad = TawtFluid.pillVerticalPadding(
      Size(constraints.maxWidth, constraints.maxHeight),
    );

    if (isLandscape) {
      return _CompactModeSelector(
        activeMode: activeMode,
        colors: colors,
      );
    }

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

class _CompactModeSelector extends ConsumerWidget {
  const _CompactModeSelector({
    required this.activeMode,
    required this.colors,
  });

  final TimerMode activeMode;
  final TawtColors colors;

  static const double _fontSize = 13.0;
  static const double _hPad = 10.0;
  static const double _vPad = 6.0;
  static const double _arrowSize = 14.0;
  static const double _textArrowGap = 3.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return IntrinsicWidth(
      child: PopupMenuButton<TimerMode>(
        initialValue: activeMode,
        tooltip: 'Timer mode',
        onSelected: (mode) => ref.read(timerProvider.notifier).switchMode(mode),
        itemBuilder: (context) => TimerMode.values.map((mode) {
          return PopupMenuItem<TimerMode>(
            value: mode,
            child: Text(
              mode.label,
              style: const TextStyle(
                fontFamily: 'Geist',
                fontSize: _fontSize,
                fontWeight: FontWeight.w500,
              ),
            ),
          );
        }).toList(),
        child: Material(
          color: colors.pillActiveBackground,
          shape: StadiumBorder(
            side: BorderSide(color: colors.pillInactiveBorder, width: 1),
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: _hPad, vertical: _vPad),
            child: Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    activeMode.label,
                    style: TextStyle(
                      fontFamily: 'Geist',
                      fontSize: _fontSize,
                      fontWeight: FontWeight.w500,
                      color: colors.pillActiveText,
                    ),
                  ),
                  SizedBox(width: _textArrowGap),
                  Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: _arrowSize,
                    color: colors.pillActiveText,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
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
