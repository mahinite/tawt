import 'package:flutter/material.dart';
import '../../core/theme/tokens.dart';
import '../timer/presentation/timer_controls.dart';
import '../timer/presentation/mode_selector.dart';
import '../timer/presentation/timer_display.dart';
import '../timer/presentation/cycle_line.dart';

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
    final isLandscape = viewportSize.width > viewportSize.height;

    return LayoutBuilder(
      builder: (context, constraints) {
        final scrollPhysics = isShort
            ? const AlwaysScrollableScrollPhysics()
            : const ClampingScrollPhysics();

        if (_useExpandedLayout) {
          final content = _buildExpandedLayout(context, constraints, topPad, isLandscape);
          return ConstrainedBox(
            constraints: BoxConstraints(maxHeight: constraints.maxHeight),
            child: ColoredBox(color: colors.background, child: content),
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
    bool isLandscape,
  ) {
    final colors = context.tawtColors;
    final horizontalPadding = 24.0;
    final maxContentWidth = 1200.0;
    final contentWidth = (constraints.maxWidth - horizontalPadding * 2).clamp(0.0, maxContentWidth);
    final availableHeight = constraints.maxHeight;

    // Account for SafeArea padding so hero region aligns with viewport edges
    final safeAreaLeft = MediaQuery.paddingOf(context).left;
    final adjustedHorizontalPadding = horizontalPadding - safeAreaLeft;

    // Determine if we have enough width for vertical control rail
    final hasVerticalRail = contentWidth > 720;
    final controlWidth = hasVerticalRail ? 80.0 : 0.0;
    final controlHorizontalMargin = hasVerticalRail ? horizontalPadding + 4.0 : 0.0;

    // Hero region excludes control rail width and its margin
    final heroContentWidth = contentWidth - controlWidth - controlHorizontalMargin;

    // Use a Stack so elements can be independently positioned
    return Stack(
      fit: StackFit.expand,
      children: [
        // Background
        ColoredBox(color: colors.background),

        // TOP-LEFT: Mode selector aligned with content horizontal inset
        Positioned(
          top: topPad,
          left: adjustedHorizontalPadding,
          child: ModeSelector(
            constraints: BoxConstraints(maxWidth: contentWidth),
            isLandscape: isLandscape,
          ),
        ),

        // HERO AREA: Timer centered in hero region (excluding control rail)
        Positioned(
          top: topPad,
          left: adjustedHorizontalPadding,
          right: horizontalPadding + controlWidth + controlHorizontalMargin,
          bottom: 0,
          child: ConstrainedBox(
            constraints: BoxConstraints.tightFor(width: heroContentWidth),
            child: Row(
              children: [
                Expanded(
                  child: Center(
                    child: _buildHeroContent(
                      BoxConstraints(maxWidth: heroContentWidth, maxHeight: availableHeight),
                      colors,
                      isLandscape,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),

        // VERTICAL CONTROL RAIL: Centered against FULL viewport height, independent of hero
        if (hasVerticalRail)
          Positioned.fill(
            child: Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: EdgeInsets.only(right: horizontalPadding + 4),
                child: VerticalTimerControls(viewportSize: viewportSize),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildHeroContent(
    BoxConstraints constraints,
    TawtColors colors,
    bool isLandscape,
  ) {
    // Hero region width is the constraints maxWidth (already excludes control rail)
    final heroWidth = constraints.maxWidth;

    if (isLandscape) {
      return Column(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.max,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Current task - above timer
          Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: heroWidth * 0.8),
              child: IntrinsicWidth(child: task),
            ),
          ),
          const SizedBox(height: 12),
          // Timer - centered horizontally using explicit heroWidth, expands vertically
          Flexible(
            child: Center(
              child: LayoutBuilder(
                builder: (context, timerConstraints) {
                  return TimerDisplay(
                    constraints: BoxConstraints(
                      maxWidth: heroWidth,
                      maxHeight: timerConstraints.maxHeight,
                    ),
                    isLandscape: true,
                  );
                },
              ),
            ),
          ),
          const SizedBox(height: 16),
          // Cycle indicator - secondary
          Center(child: CycleLine(viewportSize: viewportSize, layoutMode: layoutMode)),
        ],
      );
    }

    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      mainAxisSize: MainAxisSize.max,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: constraints.maxWidth),
            child: IntrinsicWidth(child: task),
          ),
        ),
        const SizedBox(height: 16),
        Flexible(
          child: Center(
            child: LayoutBuilder(
              builder: (context, timerConstraints) {
                return TimerDisplay(
                  constraints: BoxConstraints(
                    maxWidth: constraints.maxWidth,
                    maxHeight: timerConstraints.maxHeight,
                  ),
                  isLandscape: false,
                );
              },
            ),
          ),
        ),
        const SizedBox(height: 16),
        Center(child: CycleLine(viewportSize: viewportSize, layoutMode: layoutMode)),
        if (!isLandscape) ...[
          const SizedBox(height: 24),
          Center(child: controls),
        ],
      ],
    );
  }
}
