import 'package:flutter/material.dart';
import '../../core/theme/tokens.dart';

/// Slotted responsive layout for the Focus screen.
/// Uses constraint-based sizing and proportional spacers so it adapts cleanly
/// from compact Android phones to tablets and desktops without overflow.
class FocusLayout extends StatelessWidget {
  const FocusLayout({
    super.key,
    required this.layoutMode,
    required this.viewportSize,
    required this.mode,
    required this.timer,
    required this.cycle,
    required this.controls,
    required this.task,
  });

  final LayoutMode layoutMode;
  final Size viewportSize;
  final Widget mode;
  final Widget timer;
  final Widget cycle;
  final Widget controls;
  final Widget task;

  @override
  Widget build(BuildContext context) {
    final topPad = TawtFluid.regionTop(viewportSize);
    final isShort = layoutMode == LayoutMode.compact && viewportSize.height < 600;

    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          physics: isShort
              ? const AlwaysScrollableScrollPhysics()
              : const ClampingScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: IntrinsicHeight(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Column(
                  children: [
                    SizedBox(height: topPad),
                    Center(child: mode),
                    const Spacer(flex: 2),
                    Center(child: timer),
                    SizedBox(height: isShort ? 12 : 20),
                    Center(child: cycle),
                    const Spacer(flex: 2),
                    Center(child: controls),
                    SizedBox(height: isShort ? 18 : 28),
                    Center(child: task),
                    const Spacer(flex: 2),
                    const SizedBox(height: 36),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
