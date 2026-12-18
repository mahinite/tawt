# Landscape Timer Sizing Improvement Plan (Revised)

## Root Cause Analysis

The timer is undersized in landscape because:

1. **Width-only formula**: `timerFontSizeLandscape(availableWidth)` uses only `availableWidth * 0.12`, clamped to 96-220
2. **Full hero height passed to TimerDisplay**: The Column doesn't use `Flexible` for the timer, so TimerDisplay receives the FULL hero region height as `maxHeight`, not the actual remaining space after task/cycle
3. **FittedBox can't work properly**: Without `Flexible`, the timer gets layout constraints that don't reflect its actual allocated space
4. **Result**: Timer stuck at 96px on all phone landscape layouts

## Revised Strategy: Let Flutter's Layout System Do the Work

### Core Principle
Use `Flexible` in the Column to give the timer the **actual remaining space** after task and cycle are laid out. TimerDisplay then receives accurate constraints and uses `FittedBox(fit: BoxFit.contain)` to fill that space.

### Layout Change (FocusLayout)
In `_buildHeroContent`, wrap the timer in `Flexible`:

```dart
Column(
  mainAxisAlignment: MainAxisAlignment.center,
  mainAxisSize: MainAxisSize.min,
  children: [
    if (isLandscape) task,
    if (isLandscape) const SizedBox(height: 12),
    Flexible(  // Timer gets remaining space
      child: Center(
        child: TimerDisplay(
          constraints: constraints,  // Receives Flexible's constraints
          isLandscape: true,
        ),
      ),
    ),
    const SizedBox(height: 16),
    Center(child: cycle),
  ],
)
```

### TimerDisplay Changes
- Receives accurate constraints from `Flexible` (both width AND height)
- Calculates font size ceiling from BOTH dimensions
- `FittedBox(fit: BoxFit.contain)` scales text to fit allocated space

### TimerFontSizeLandscape (Tokens)
**New signature**: `timerFontSizeLandscape({required double availableWidth, required double availableHeight})`

**Formula**: Generous ceiling based on both dimensions
```dart
static double timerFontSizeLandscape({
  required double availableWidth,
  required double availableHeight,
}) {
  // Conservative ceiling: timer shouldn't exceed 50% of width or 60% of height
  final widthCeiling = availableWidth * 0.5;
  final heightCeiling = availableHeight * 0.6;
  final ceiling = math.min(widthCeiling, heightCeiling);
  
  // Generous range: 72px minimum (scales down via FittedBox), 300px maximum
  return clampVal(72, ceiling, 300);
}
```

**Key insight**: The font size is a **ceiling**, not the actual render size. `FittedBox(fit: BoxFit.contain)` scales down to fit the allocated space. A generous ceiling ensures the timer fills its space; a low minimum ensures it can scale down for short viewports.

---

## Corrected Viewport Calculations

| Viewport | Hero Width | Hero Height | Timer Constraints (after Flexible) | Font Ceiling |
|----------|-----------|-------------|-----------------------------------|--------------|
| 800×360  | 644       | ~200*       | 644 × ~200                        | min(322, 120) = 120 |
| 844×390  | 688       | ~230*       | 688 × ~230                        | min(344, 138) = 138 |
| 915×412  | 759       | ~250*       | 759 × ~250                        | min(380, 150) = 150 |
| 1024×600 | 868       | ~400*       | 868 × ~400                        | min(434, 240) = 240 |
| 1280×720 | 1124      | ~520*       | 1124 × ~520                       | min(562, 312) = 300 (capped) |
| 1440×900 | 1284      | ~700*       | 1284 × ~700                       | min(642, 420) = 300 (capped) |

*Timer constraints after Flexible: remaining height after task (~40px), gap (12px), cycle (~24px), gap (16px) = ~92px reserved. Hero height - 92px = timer height.

---

## Overflow/Overlap Prevention

1. **Flexible in Column**: Timer only gets space that's actually available. Task and cycle are laid out first at their intrinsic sizes.
2. **FittedBox.contain**: Text scales down to fit allocated box, never overflows.
3. **Font ceiling**: Conservative (50% width, 60% height) ensures text starts larger than box, so FittedBox scales down.
4. **Low minimum (72px)**: Allows timer to shrink gracefully on very short viewports.
5. **No hardcoded heights**: Task/cycle use intrinsic sizing; timer gets the rest.

---

## How Actual Timer Constraints Are Obtained

1. `FocusLayout._buildHeroContent` receives `BoxConstraints(maxWidth: heroContentWidth, maxHeight: availableHeight)`
2. Column lays out task (intrinsic) → gap → **Flexible(timer)** → gap → cycle (intrinsic)
3. Flexible gives timer the exact remaining height
3. TimerDisplay receives these precise constraints via `constraints` parameter
4. TimerDisplay calculates ceiling from both dimensions
5. FittedBox scales text to fit within the Flexible's constraints

---

## Files to Modify

1. **`lib/features/focus/focus_layout.dart`** - Wrap timer in `Flexible` in `_buildHeroContent`
2. **`lib/features/timer/presentation/timer_display.dart`** - Use both `maxWidth` and `maxHeight` for font ceiling
3. **`lib/core/theme/tokens.dart`** - Update `timerFontSizeLandscape` to accept both dimensions, use new formula
4. **`test/widget_test.dart`** - Add dimension assertions at all 6 viewports

---

## Tests to Verify

| Viewport | Test Assertions |
|----------|----------------|
| 800×360  | No overflow; timer width > 50% hero width; timer height > 25% viewport; no overlap task/cycle/rail |
| 844×390  | No overflow; timer visually dominant; scales from 800×360 |
| 915×412  | No overlap; timer height > 30% viewport |
| 1024×600 | Timer > 200px wide; scales from phone |
| 1280×720 | Timer > 300px wide; desktop scaling |
| 1440×900 | Timer large; visually dominant |

All tests: portrait unchanged, no overflow, control rail independent, mode selector top-left, settings top-right.

---

## Remaining Limitations

- Very short viewports (< 350px height) will have small timer - acceptable
- Timer aspect ratio fixed by FittedBox.contain - acceptable
- No dynamic reflow on rotation without rebuild - acceptable (current behavior)