import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/tokens.dart';
import '../../../core/utils/time_format.dart';
import 'timer_notifier.dart';

class TimerDisplay extends ConsumerWidget {
  const TimerDisplay({super.key, required this.viewportSize});

  final Size viewportSize;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final remainingSeconds =
        ref.watch(timerProvider.select((s) => s.remainingSeconds));
    final colors = context.tawtColors;
    final fontSize = TawtFluid.timerFontSize(viewportSize);

    return Semantics(
      liveRegion: true,
      label: 'Remaining time ${formatMmSs(remainingSeconds)}',
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          formatMmSs(remainingSeconds),
          maxLines: 1,
          style: TextStyle(
            fontFamily: 'Sora',
            fontSize: fontSize,
            fontWeight: FontWeight.w600,
            fontVariations: const [FontVariation('wght', 600)],
            fontFeatures: const [FontFeature.tabularFigures()],
            height: 1.0,
            letterSpacing: -2.0,
            color: colors.textPrimary,
          ),
        ),
      ),
    );
  }
}
