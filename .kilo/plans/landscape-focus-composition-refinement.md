# Landscape Focus Composition Refinement Plan

## Overview

Refine the expanded landscape Focus layout to:
1. Move mode selector from centered top to **top-left** (aligned with content horizontal padding)
2. Make timer the **dominant visual hero** — centered in the true available hero area
3. Preserve settings at **top-right** and vertical control rail centered on viewport

---

## Current Architecture Analysis

### `FocusLayout` Expanded Layout Flow

```
Stack(fit: StackFit.expand)
├── ColoredBox(background)
├── Center → Padding(horizontal: 24) → ConstrainedBox(maxWidth: 1248, maxHeight: viewport)
│   └── Column(mainAxisSize: min)
│       ├── topPad (SizedBox)
│       ├── Center(ModeSelector) ← CURRENT: centered top
│       ├── SizedBox(16)
│       └── Flexible(LayoutBuilder) → Hero content
│           ├── _buildHeroWithVerticalRail (when contentWidth > 720)
│           │   ├── Row(crossAxisAlignment: center)
│           │   │   ├── Expanded → _buildHeroContent (timer, task, cycle)
│           │   │   └── SizedBox(width: 80) ← spacer for control rail
│           │   └── (control rail via separate Stack overlay)
│           └── _buildHeroWithHorizontalControls (narrow)
└── Positioned.fill(Align.centerRight → VerticalTimerControls) ← control rail
```

### Key Constraints
- `contentWidth = (viewportWidth - 48).clamp(0, 1200)` — max 1200px content area
- `hasVerticalRail = contentWidth > 720`
- `controlWidth = 80px` fixed
- `availableWidth = constraints.maxWidth - 80` for hero content
- `timerFontSizeLandscape(availableWidth)` — max 220px

### Settings Button (in `FocusScreen`)
```dart
Positioned(top: 8, right: 8, child: SettingsButton)
```

---

## Required Changes

### 1. Mode Selector → Top-Left
**Current:** `Center(child: ModeSelector(...))` inside Column  
**Target:** `Align(alignment: Alignment.topLeft, child: ModeSelector(...))` positioned at topPad

### 2. Timer Hero → True Center of Available Area
**Current:** `Flexible` inside Column → `LayoutBuilder` → content centered in remaining space  
**Problem:** Remaining space shrinks as selector height changes; not truly centered in viewport

**Target:** Hero area should be centered in the space between:
- Top: `topPad + selectorHeight + gap`
- Bottom: `viewportHeight`
- Right: `controlWidth + padding` (when rail exists)

**Solution:** Use `Stack` for hero area too, with `Positioned.fill` + `Center` for timer, accounting for control rail.

### 3. Settings Button
Already at `Positioned(top: 8, right: 8)` in `FocusScreen` — keep as-is.

### 4. Control Rail
Already `Positioned.fill(Align.centerRight)` — keep as-is.

---

## Implementation Plan

### File: `lib/features/focus/focus_layout.dart`

#### A. Restructure `_buildExpandedLayout`

```dart
Widget _buildExpandedLayout(...) {
  // ... existing calculations ...
  
  return Stack(
    fit: StackFit.expand,
    children: [
      ColoredBox(color: colors.background),
      
      // TOP-LEFT: Mode selector
      Positioned(
        top: topPad,
        left: horizontalPadding,
        child: ModeSelector(
          constraints: BoxConstraints(maxWidth: contentWidth),
          isLandscape: true,
        ),
      ),
      
      // TOP-RIGHT: Settings button is in FocusScreen (keep)
      
      // HERO AREA: Timer centered in true available space
      Positioned.fill(
        top: topPad + _modeSelectorHeight + 16,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Timer centered in hero area (accounting for control rail)
            Center(
              child: _buildHeroContent(...),
            ),
            // Control rail (existing overlay)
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
        ),
      ),
    ],
  );
}
```

#### B. Compute `_modeSelectorHeight`

Add a method to measure selector height, or use a fixed estimate (~56px based on `minHeight: 40` + padding).

```dart
static const double _modeSelectorHeight = 56.0; // 40 + 16 padding
```

#### C. Adjust `_buildHeroContent`

Remove the `SizedBox(width: controlWidth)` spacer from `_buildHeroWithVerticalRail` since control rail is now a separate overlay.

The hero content should just be the centered timer + task + cycle column.

```dart
Widget _buildHeroContent(...) {
  return Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (isLandscape) ...[task, gap(12)],
        timer,
        gap(16),
        if (!isLandscape) ...[task, gap(16)],
        cycle,
        if (!isLandscape) ...[gap(24), controls],
      ],
    ),
  );
}
```

#### D. Timer Font Size Ceiling

Current `timerFontSizeLandscape` maxes at 220px. At 1440×900:
- `contentWidth ≈ 1200`, `availableWidth ≈ 1120`
- `0.12 * 1120 = 134.4` → well under 220

At 800×400:
- `contentWidth ≈ 752`, `availableWidth ≈ 672`
- `0.12 * 672 = 80.6` → clamped to 96

**Verdict:** Current 220px ceiling is fine. No token changes needed.

---

### File: `lib/features/focus/focus_screen.dart`

No changes needed. Settings button already at top-right. Pass correct `isLandscape` to `FocusLayout`.

---

### File: `lib/features/timer/presentation/timer_display.dart`

No changes needed. Constraints flow correctly.

---

### File: `lib/core/theme/tokens.dart`

No changes needed. 220px ceiling is adequate for all tested viewports.

---

## Testing Requirements

### New/Updated Widget Tests in `test/widget_test.dart`

1. **Selector Position Test** — At 800×400, verify selector render box has `left ≈ horizontalPadding` and `top ≈ topPad`
2. **Settings Position Test** — Verify settings at `top: 8, right: 8`
3. **Timer Size Test** — At 800×400 and 1440×900, measure timer render box width/height; verify it's larger than previous composition
4. **Timer Centering Test** — Verify timer centerX ≈ viewport centerX (accounting for control rail offset)
4. **Control Rail Centering Test** — Verify control rail vertical center ≈ viewport centerY
5. **No Overflow** — Existing test covers 600×520, 768×1024, 1440×900
6. **Portrait/Compact Unchanged** — Existing test covers 360×800, 390×844

### Viewport Sizes to Test
- 800 × 400 (landscape phone)
- 844 × 390 (iPhone landscape)
- 1024 × 600 (tablet landscape)
- 1440 × 900 (desktop)

---

## Open Questions for Review

1. **Selector Height Measurement** — Use fixed 56px or measure dynamically? Fixed is simpler but less robust.

2. **Selector/ Settings Gap** — At narrow landscape (e.g., 600×520), `contentWidth < 720` so no vertical rail. Selector at left, settings at right — need minimum gap? Current `contentWidth` logic handles this.

3. **Task Position** — Keep above timer in landscape (current), or move below? Requirement says "visually associated with timer" — keep above.

4. **Cycle Indicator** — Keep below timer, above controls in portrait. In landscape, no controls in hero column (control rail on right). Keep cycle below timer.

---

## Risk Assessment

| Risk | Likelihood | Impact | Mitigation |
|------|------------|--------|------------|
| Selector overlaps settings on narrow viewports | Medium | Medium | Test at 600×520; add min gap logic if needed |
| Timer clips at short heights | Low | High | `FittedBox` with `BoxFit.contain` handles this |
| Control rail misaligned | Low | Medium | Stack overlay with `Alignment.centerRight` is stable |
| Portrait regression | Low | High | Existing tests + no compact layout changes |

---

## Validation Checklist

- [ ] `flutter analyze` passes
- [ ] All existing 23 tests pass
- [ ] New tests pass at all 4 landscape sizes
- [ ] Manual verification: selector top-left, settings top-right, timer centered and larger, control rail centered
- [ ] No clipping/overflow at any tested viewport

---

## Implementation Order

1. Modify `focus_layout.dart` — restructure expanded layout
2. Add/update widget tests in `widget_test.dart`
3. Run `flutter analyze` and `flutter test`
4. Manual device testing at key sizes