import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../../core/theme/tokens.dart';
import '../timer/presentation/timer_controls.dart';
import '../timer/presentation/mode_selector.dart';
import '../timer/presentation/timer_display.dart';
import '../timer/presentation/cycle_line.dart';

/// Slotted responsive layout for the Focus screen.
/// Uses constraint-based sizing and proportional spacers so it adapts cleanly
/// from compact Android phones to tablets and desktops without overflow.
/// Landscape orientations always use the hero composition, switching between
/// the right-hand vertical control rail and horizontal controls based on actual
/// SafeArea constraints.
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

    return LayoutBuilder(
      builder: (context, constraints) {
        final availableSize = Size(constraints.maxWidth, constraints.maxHeight);
        final isLandscape = availableSize.width > availableSize.height;

        if (isLandscape) {
          final topPad = TawtFluid.regionTopLandscape(availableSize);
          final content = _buildLandscapeLayout(context, constraints, topPad);
          return ConstrainedBox(
            constraints: BoxConstraints(maxHeight: constraints.maxHeight),
            child: ColoredBox(color: colors.background, child: content),
          );
        }

        if (_useExpandedLayout) {
          final topPad = TawtFluid.regionTop(availableSize);
          final content = _buildExpandedLayout(
            context,
            constraints,
            topPad,
            false,
          );
          return ConstrainedBox(
            constraints: BoxConstraints(maxHeight: constraints.maxHeight),
            child: ColoredBox(color: colors.background, child: content),
          );
        }

        final topPad = TawtFluid.regionTop(viewportSize);
        final isShort = viewportSize.height < 600;
        final scrollPhysics = isShort
            ? const AlwaysScrollableScrollPhysics()
            : const ClampingScrollPhysics();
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

  Widget _buildLandscapeLayout(
    BuildContext context,
    BoxConstraints constraints,
    double topPad,
  ) {
    final colors = context.tawtColors;
    const horizontalPadding = 24.0;
    const maxContentWidth = 1200.0;
    final availableWidth = constraints.maxWidth;
    final availableHeight = constraints.maxHeight;
    final availableSize = Size(availableWidth, availableHeight);
    final contentWidth =
        (availableWidth - horizontalPadding * 2).clamp(0.0, maxContentWidth);

    // Account for SafeArea padding so hero region aligns with viewport edges
    final safeAreaLeft = MediaQuery.paddingOf(context).left;
    final adjustedHorizontalPadding = horizontalPadding - safeAreaLeft;

    // Settings button sits independently in FocusScreen's outer SafeArea Stack
    // at top: 8, right: 8 with a 48x48dp touch target.
    const settingsTop = 8.0;
    const settingsSize = 48.0;
    const settingsBottom = settingsTop + settingsSize;
    const settingsLeftFromRight = 8.0 + settingsSize;
    const railTopClearance = 12.0;
    const railBottomBreathingRoom = 16.0;
    final railRightMargin = horizontalPadding + 4.0;

    // Compute proposed centered vertical control rail rect in SafeArea bounds.
    const railWidth = VerticalTimerControls.intrinsicWidth;
    const railHeight = VerticalTimerControls.intrinsicHeight;
    final proposedRailTop = (availableHeight - railHeight) / 2.0;
    final proposedRailBottom = proposedRailTop + railHeight;
    final proposedRailRight = availableWidth - railRightMargin;
    final proposedRailLeft = proposedRailRight - railWidth;
    final proposedRailRect = Rect.fromLTRB(
      proposedRailLeft,
      proposedRailTop,
      proposedRailRight,
      proposedRailBottom,
    );

    final railFitsWidth =
        contentWidth > 720 && proposedRailRect.left >= horizontalPadding;
    final railFitsHeight =
        proposedRailRect.top >= settingsBottom + railTopClearance &&
            proposedRailRect.bottom <=
                availableHeight - railBottomBreathingRoom;
    final hasVerticalRail = railFitsWidth && railFitsHeight;

    final controlWidth = hasVerticalRail ? railWidth : 0.0;
    final controlHorizontalMargin = hasVerticalRail ? railRightMargin : 0.0;
    final heroContentWidth =
        (contentWidth - controlWidth - controlHorizontalMargin)
            .clamp(0.0, maxContentWidth);

    // Ensure hero region begins cleanly below both ModeSelector and Settings.
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final estimatedModeHeight = math.max(14.0, 13.0 * 1.4 * textScale) + 14.0;
    final topBarBottom = math.max(topPad + estimatedModeHeight, settingsBottom);
    final heroTopGap = availableHeight < 360 ? 4.0 : 8.0;
    final heroTop = math.min(availableHeight, topBarBottom + heroTopGap);
    final bottomPadding = TawtFluid.clampVal(6.0, availableHeight * 0.025, 24.0);
    final heroAvailableHeight =
        math.max(0.0, availableHeight - heroTop - bottomPadding);

    final modeLeft = math.max(0.0, adjustedHorizontalPadding);
    final modeMaxWidth = math.max(
      0.0,
      availableWidth - modeLeft - settingsLeftFromRight - 8.0,
    );

    return Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: colors.background),

        // TOP-LEFT: Mode selector aligned with content horizontal inset
        Positioned(
          top: topPad,
          left: adjustedHorizontalPadding,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: modeMaxWidth),
            child: ModeSelector(
              constraints: BoxConstraints(maxWidth: modeMaxWidth),
              isLandscape: true,
            ),
          ),
        ),

        // HERO AREA: Centered in remaining hero region below top bar
        Positioned(
          top: heroTop,
          left: adjustedHorizontalPadding,
          right: horizontalPadding + controlWidth + controlHorizontalMargin,
          bottom: bottomPadding,
          child: _buildLandscapeHeroContent(
            constraints: BoxConstraints(
              maxWidth: heroContentWidth,
              maxHeight: heroAvailableHeight,
            ),
            availableSize: availableSize,
            hasVerticalRail: hasVerticalRail,
          ),
        ),

        // VERTICAL CONTROL RAIL: Centered against SafeArea height when rect fits
        if (hasVerticalRail)
          Positioned.fill(
            child: Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: EdgeInsets.only(right: railRightMargin),
                child: VerticalTimerControls(viewportSize: availableSize),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildLandscapeHeroContent({
    required BoxConstraints constraints,
    required Size availableSize,
    required bool hasVerticalRail,
  }) {
    final heroWidth = constraints.maxWidth;
    final heroHeight = constraints.maxHeight;

    if (hasVerticalRail) {
      final taskGap = heroHeight < 280 ? 8.0 : 12.0;
      final cycleGap = heroHeight < 280 ? 10.0 : 16.0;
      return Column(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.max,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: heroWidth * 0.8),
              child: IntrinsicWidth(child: task),
            ),
          ),
          SizedBox(height: taskGap),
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
          SizedBox(height: cycleGap),
          Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: heroWidth),
              child: CycleLine(
                viewportSize: availableSize,
                layoutMode: layoutMode,
              ),
            ),
          ),
        ],
      );
    }

    // Horizontal controls arrangement: tighten vertical gaps smoothly before
    // letting the timer yield space, keeping touch targets intact.
    final tightness = ((heroHeight - 220.0) / 80.0).clamp(0.0, 1.0);
    final taskGap = 4.0 + 8.0 * tightness;
    final cycleGap = 4.0 + 10.0 * tightness;
    final controlsGap = 6.0 + 10.0 * tightness;

    const estimatedTaskHeight = 38.0;
    const estimatedCycleHeight = 42.0;
    const minReadableTimerHeight = 36.0;
    final minStackedHeight = estimatedTaskHeight +
        estimatedCycleHeight +
        TimerControls.intrinsicHeight +
        taskGap +
        cycleGap +
        controlsGap +
        minReadableTimerHeight;

    final canStackVertically = heroHeight >= minStackedHeight &&
        heroWidth >= TimerControls.intrinsicWidth;

    if (canStackVertically) {
      return Column(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.max,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: heroWidth * 0.8),
              child: IntrinsicWidth(child: task),
            ),
          ),
          SizedBox(height: taskGap),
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
          SizedBox(height: cycleGap),
          Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: heroWidth),
              child: CycleLine(
                viewportSize: availableSize,
                layoutMode: layoutMode,
              ),
            ),
          ),
          SizedBox(height: controlsGap),
          Center(child: TimerControls(viewportSize: availableSize)),
        ],
      );
    }

    // Extreme vertical constraint fallback: side-by-side keeps horizontal
    // controls accessible at full touch-target size without off-screen scroll.
    final canPlaceSideBySide =
        heroHeight >= TimerControls.intrinsicHeight &&
            heroWidth >= TimerControls.intrinsicWidth + 140.0;

    if (canPlaceSideBySide) {
      const sideGap = 12.0;
      final infoWidth = heroWidth - TimerControls.intrinsicWidth - sideGap;
      final infoNeedsScroll = heroHeight < 110.0;

      final infoColumn = Column(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: infoNeedsScroll ? MainAxisSize.min : MainAxisSize.max,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: infoWidth),
              child: IntrinsicWidth(child: task),
            ),
          ),
          const SizedBox(height: 4),
          if (infoNeedsScroll)
            Center(
              child: TimerDisplay(
                constraints: BoxConstraints(
                  maxWidth: infoWidth,
                  maxHeight: math.max(24.0, heroHeight * 0.45),
                ),
                isLandscape: true,
              ),
            )
          else
            Flexible(
              child: Center(
                child: LayoutBuilder(
                  builder: (context, timerConstraints) {
                    return TimerDisplay(
                      constraints: BoxConstraints(
                        maxWidth: infoWidth,
                        maxHeight: timerConstraints.maxHeight,
                      ),
                      isLandscape: true,
                    );
                  },
                ),
              ),
            ),
          const SizedBox(height: 4),
          Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: infoWidth),
              child: CycleLine(
                viewportSize: availableSize,
                layoutMode: layoutMode,
              ),
            ),
          ),
        ],
      );

      return Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: infoNeedsScroll
                ? ClipRect(child: SingleChildScrollView(child: infoColumn))
                : infoColumn,
          ),
          const SizedBox(width: sideGap),
          TimerControls(viewportSize: availableSize),
        ],
      );
    }

    // Pathological viewport fallback: bounded clip + scroll so nothing paints
    // outside SafeArea bounds.
    return ClipRect(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: heroWidth),
                child: IntrinsicWidth(child: task),
              ),
            ),
            const SizedBox(height: 4),
            Center(
              child: TimerDisplay(
                constraints: BoxConstraints(
                  maxWidth: heroWidth,
                  maxHeight: math.max(28.0, heroHeight * 0.45),
                ),
                isLandscape: true,
              ),
            ),
            const SizedBox(height: 4),
            Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: heroWidth),
                child: CycleLine(
                  viewportSize: availableSize,
                  layoutMode: layoutMode,
                ),
              ),
            ),
            const SizedBox(height: 6),
            Center(child: TimerControls(viewportSize: availableSize)),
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
    const horizontalPadding = 24.0;
    const maxContentWidth = 1200.0;
    final contentWidth =
        (constraints.maxWidth - horizontalPadding * 2).clamp(0.0, maxContentWidth);
    final availableHeight = constraints.maxHeight;

    final safeAreaLeft = MediaQuery.paddingOf(context).left;
    final adjustedHorizontalPadding = horizontalPadding - safeAreaLeft;

    return Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: colors.background),
        Positioned(
          top: topPad,
          left: adjustedHorizontalPadding,
          child: ModeSelector(
            constraints: BoxConstraints(maxWidth: contentWidth),
            isLandscape: isLandscape,
          ),
        ),
        Positioned(
          top: topPad,
          left: adjustedHorizontalPadding,
          right: horizontalPadding,
          bottom: 0,
          child: _buildHeroContent(
            BoxConstraints(maxWidth: contentWidth, maxHeight: availableHeight),
            colors,
            isLandscape,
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
        Center(
          child: CycleLine(viewportSize: viewportSize, layoutMode: layoutMode),
        ),
        if (!isLandscape) ...[
          const SizedBox(height: 24),
          Center(child: controls),
        ],
      ],
    );
  }
}
