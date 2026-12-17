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

    // Determine if we have enough width for vertical control rail
    final hasVerticalRail = contentWidth > 720;

    // Use a Stack so the vertical control rail can be centered against the full viewport
    return Stack(
      fit: StackFit.expand,
      children: [
        // Background
        ColoredBox(color: colors.background),
        // Main content column (header + hero area)
        Center(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: maxContentWidth + horizontalPadding * 2,
                maxHeight: availableHeight,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(height: topPad),
                  // Compact mode selector at top
                  Center(
                    child: ModeSelector(
                      constraints: BoxConstraints(maxWidth: contentWidth),
                      isLandscape: isLandscape,
                    ),
                  ),
                  const SizedBox(height: 16),
                  // Main hero area - takes remaining space, centered vertically
                  Flexible(
                    child: LayoutBuilder(
                      builder: (context, contentConstraints) {
                        if (hasVerticalRail) {
                          return _buildHeroWithVerticalRail(
                            contentConstraints,
                            colors,
                            isLandscape,
                          );
                        } else {
                          return _buildHeroWithHorizontalControls(
                            contentConstraints,
                            colors,
                            isLandscape,
                          );
                        }
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        // Vertical control rail - centered against FULL viewport height, independent of header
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

  Widget _buildHeroWithVerticalRail(
    BoxConstraints constraints,
    TawtColors colors,
    bool isLandscape,
  ) {
    final controlWidth = 80.0;
    final availableWidth = constraints.maxWidth - controlWidth;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        // Timer + Task + Cycle area (takes most space)
        Expanded(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: availableWidth),
            child: _buildHeroContent(
              constraints.copyWith(maxWidth: availableWidth),
              colors,
              isLandscape,
            ),
          ),
        ),
        // Space for the control rail (handled by Stack overlay)
        SizedBox(width: controlWidth),
      ],
    );
  }

  Widget _buildHeroWithHorizontalControls(
    BoxConstraints constraints,
    TawtColors colors,
    bool isLandscape,
  ) {
    return _buildHeroContent(constraints, colors, isLandscape);
  }

  Widget _buildHeroContent(
    BoxConstraints constraints,
    TawtColors colors,
    bool isLandscape,
  ) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        // Current task - above timer in landscape, compact
        if (isLandscape)
          Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth * 0.8),
              child: IntrinsicWidth(child: task),
            ),
          ),
        if (isLandscape) const SizedBox(height: 12),
        // Timer - the visual hero
        Center(
          child: TimerDisplay(
            constraints: constraints,
            isLandscape: isLandscape,
          ),
        ),
        const SizedBox(height: 16),
        // Task in portrait
        if (!isLandscape)
          Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth),
              child: IntrinsicWidth(child: task),
            ),
          ),
        if (!isLandscape) const SizedBox(height: 16),
        // Cycle indicator - secondary
        Center(child: CycleLine(viewportSize: viewportSize, layoutMode: layoutMode)),
        if (!isLandscape) ...[
          const SizedBox(height: 24),
          Center(child: controls),
        ],
      ],
    );
  }
}
