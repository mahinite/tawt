import 'package:flutter/material.dart';
import '../../core/theme/tokens.dart';
import '../timer/presentation/timer_controls.dart';

/// Slotted responsive layout for the Focus screen.
/// Uses constraint-based sizing and proportional spacers so it adapts cleanly
/// from compact Android phones to tablets and desktops without overflow.
/// In expanded layouts (sufficient width), uses a hero-timer composition with
/// vertical control rail on the right.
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

  bool get _useExpandedLayout => layoutMode != LayoutMode.compact;

  @override
  Widget build(BuildContext context) {
    final colors = context.tawtColors;
    final topPad = TawtFluid.regionTop(viewportSize);
    final isShort = viewportSize.height < 600;

    return LayoutBuilder(
      builder: (context, constraints) {
        final scrollPhysics = isShort
            ? const AlwaysScrollableScrollPhysics()
            : const ClampingScrollPhysics();

        if (_useExpandedLayout) {
          final content = _buildExpandedLayout(context, constraints, topPad);
          return SingleChildScrollView(
            physics: scrollPhysics,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: ColoredBox(color: colors.background, child: content),
            ),
          );
        }

        final content = _buildCompactLayout(constraints, topPad, isShort);
        return SingleChildScrollView(
          physics: scrollPhysics,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: ColoredBox(color: colors.background, child: content),
          ),
        );
      },
    );
  }

  Widget _buildCompactLayout(
    BoxConstraints constraints,
    double topPad,
    bool isShort,
  ) {
    return IntrinsicHeight(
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
    );
  }

  Widget _buildExpandedLayout(
    BuildContext context,
    BoxConstraints constraints,
    double topPad,
  ) {
    final colors = context.tawtColors;
    final horizontalPadding = 24.0;
    final maxContentWidth = 1200.0;
    final contentWidth = (constraints.maxWidth - horizontalPadding * 2).clamp(0.0, maxContentWidth);
    final availableHeight = constraints.maxHeight;

    // Determine if we have enough width for vertical control rail
    final hasVerticalRail = contentWidth > 720;

    return Center(
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: maxContentWidth + horizontalPadding * 2,
            minHeight: availableHeight,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(height: topPad),
              Center(child: mode),
              const SizedBox(height: 24),
              // Timer hero with integrated task and optional vertical rail
              Flexible(
                child: LayoutBuilder(
                  builder: (context, rowConstraints) {
                    if (hasVerticalRail) {
                      return _buildHeroWithVerticalRail(rowConstraints, colors);
                    } else {
                      return _buildHeroWithHorizontalControls(rowConstraints, colors);
                    }
                  },
                ),
              ),
              const SizedBox(height: 36),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeroWithVerticalRail(BoxConstraints constraints, TawtColors colors) {
    final controlWidth = 80.0;
    final availableWidth = constraints.maxWidth - controlWidth;
    final timerAreaWidth = availableWidth;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        // Timer + Task + Cycle area (takes most space)
        Expanded(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: timerAreaWidth),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Center(child: timer),
                const SizedBox(height: 16),
                Center(child: task),
                const SizedBox(height: 16),
                Center(child: cycle),
              ],
            ),
          ),
        ),
        // Vertical control rail on the right
        SizedBox(
          width: controlWidth,
          child: Center(
            child: VerticalTimerControls(viewportSize: viewportSize),
          ),
        ),
      ],
    );
  }

  Widget _buildHeroWithHorizontalControls(BoxConstraints constraints, TawtColors colors) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        Center(child: timer),
        const SizedBox(height: 16),
        Center(child: task),
        const SizedBox(height: 16),
        Center(child: cycle),
        const SizedBox(height: 24),
        Center(child: controls),
      ],
    );
  }
}
