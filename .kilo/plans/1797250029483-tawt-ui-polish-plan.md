# TAWT UI Polish Implementation Plan

## Overview
High-priority UI/UX improvements for the TAWT timer app focusing on light-mode fixes, control consolidation, animated control capsule, task selector clarity, tabular numerals, and responsive landscape layout.

---

## 1. Light-Mode Status Bar & Edge Fixes

### 1.1 SystemUiOverlayStyle Reactive Updates
**File:** `lib/app.dart`
- Wrap `MaterialApp` with `MediaQuery` listener or `WidgetBuilder` that rebuilds `AnnotatedRegion` on theme/brightness change
- Ensure `SystemUiOverlayStyle` uses `dark` icons for light theme, `light` icons for dark theme
- Apply on orientation change via `MediaQuery.of(context).orientation` listener

### 1.2 Scaffold Background Explicit Colors
**File:** `lib/features/focus/focus_screen.dart`
- `Scaffold(backgroundColor: colors.background)` already present — verify no dark parent containers leak
- Ensure `SafeArea` doesn't have colored ancestors creating edge strips

### 1.3 Verification
- Rotate to landscape in light mode: entire screen (including cutout/status/navigation edges) renders pure white with dark system icons
- Rotate in dark mode: pure black with light system icons

---

## 2. Consolidate Reset Controls

### 2.1 Remove Cycle Reset Icon from CycleLine
**File:** `lib/features/timer/presentation/cycle_line.dart`
- Remove the `Tooltip` + `InkWell` with `Icons.refresh_rounded` (lines 49–63)
- Keep only: `Cycles: N • Next: Mode`

### 2.2 Add Long-Press Hint to CycleLine
**File:** `lib/features/timer/presentation/cycle_line.dart`
- Below the cycle text row, add a small hint text:
  - `"hold click reset button to reset cycle count"`
  - Style: `fontSize: 11`, `color: colors.textFaint`, `fontFamily: 'Geist'`
  - Only visible when `cycleCount > 0` (or always for discoverability)

### 2.3 Implement Long-Press on Main Reset Button
**File:** `lib/features/timer/presentation/timer_controls.dart`
- Wrap `_SecondaryControlButton` (Reset) with `GestureDetector` or `LongPressDraggable`
- On long-press: call `notifier.resetCycleCount()` + haptic feedback
- Add `Tooltip` update: `"Reset Timer (long-press: reset cycles)"`

---

## 3. Animated Control Capsule (Primary Feature)

### 3.1 Design Specification
**States:**
- **Idle (not running):** `[Reset] [Play] [Skip]` — full width capsule with 3 buttons
- **Running:** `[Pause only]` — capsule shrinks to fit just the pause button; Reset/Skip slide behind + fade out
- **Transition:** 250–300ms `Curves.easeInOutCubic` for width, slide, and opacity

### 3.2 Implementation Approach
**File:** `lib/features/timer/presentation/timer_controls.dart` — **major rewrite**

**New Structure:**
```dart
class TimerControls extends ConsumerWidget {
  // Watch running state
  // AnimatedContainer for capsule width
  // Stack or Row with AnimatedPositioned/Opacity for secondary buttons
  // _PrimaryControlButton always centered
  // _SecondaryControlButtons animate: 
  //   - running: translateX(±offset) + opacity(0) + scale(0.8)
  //   - idle: translateX(0) + opacity(1) + scale(1)
```

**Key animations (built-in Flutter only):**
- `AnimatedContainer` for capsule width
- `AnimatedOpacity` + `AnimatedSlide` (or `AnimatedPositioned` in Stack) for secondary buttons
- `AnimatedScale` for subtle press feedback
- No external packages needed

### 3.3 Play/Pause Button Contrast Boost
**File:** `lib/features/timer/presentation/timer_controls.dart` → `_PrimaryControlButton`
- **Idle/Running background:** `colors.pillActiveBackground` (solid black in light, white in dark)
- **Icon color:** `colors.pillActiveText` (white in light, black in dark)
- **Border:** Remove or keep subtle `colors.border` at 1px
- Matches active mode pill exactly

### 3.4 Haptic Feedback
**File:** `lib/features/timer/presentation/timer_controls.dart`
- Add `HapticFeedback.mediumImpact()` on:
  - Play/Pause tap
  - Long-press Reset (cycle reset)
  - Skip tap
- Import: `import 'package:flutter/services.dart';`

---

## 4. Task Selector Clarity

### 4.1 Style "current task: none" as Tappable Pill
**File:** `lib/features/tasks/presentation/active_task_line.dart`
- Wrap the entire task line in a `Material` + `InkWell` with `StadiumBorder`
- Background: `colors.surfaceSubtle` with `colors.border` outline
- Padding: symmetric horizontal 16, vertical 10
- **When no active task:**
  - Text: `"current task: none"` in `colors.textMuted`
  - Add trailing `Icons.add_rounded` (small, `colors.textFaint`) to signal "tap to add"
- **When active task exists:** Keep current styling but ensure pill appearance

### 4.2 Visual Consistency
- Match mode selector pill height (40px min)
- Same border radius, border weight
- Hover/press states via `InkWell` splash

---

## 5. Tabular Numerals Verification

### 5.1 Timer Display
**File:** `lib/features/timer/presentation/timer_display.dart` (line 33)
- Already has `FontFeature.tabularFigures()` ✓
- Verify font `Sora` supports tabular figures (variable font should)

### 5.2 Cycle Count
**File:** `lib/features/timer/presentation/cycle_line.dart` (line 45)
- Already has `FontFeature.tabularFigures()` ✓

### 5.3 Settings Duration Fields
**Files:** `settings_panel.dart`, `task_panel.dart`
- Already have `FontFeature.tabularFigures()` ✓

**Action:** Test on device/emulator — confirm `25:00` → `24:59` doesn't jitter horizontally.

---

## 6. Responsive Landscape Layout (Two-Zone)

### 6.1 Layout Trigger
**Condition:** `MediaQuery.of(context).orientation == Orientation.landscape`
- Applies universally on Android regardless of screen width
- Portrait: existing vertical `FocusLayout` (single column)
- Landscape: new `FocusLayoutLandscape` (two-column)

### 6.2 New Landscape Layout Widget
**File:** `lib/features/focus/focus_layout.dart` → add `FocusLayoutLandscape` class

**Structure:**
```dart
Row(
  children: [
    // LEFT ZONE (Primary) - flex: 3
    Expanded(
      flex: 3,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          ModeSelector(...),
          SizedBox(height: 24),
          TimerDisplay(...),
          // Progress ring (future) or SizedBox
        ],
      ),
    ),
    // RIGHT ZONE (Controls) - flex: 2
    Expanded(
      flex: 2,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          CycleLine(...),
          SizedBox(height: 24),
          TimerControls(...),
          SizedBox(height: 24),
          ActiveTaskLine(...),
          // Spacer to keep above bottom gesture bar
        ],
      ),
    ),
  ],
)
```

### 6.3 Adapt FocusScreen
**File:** `lib/features/focus/focus_screen.dart`
- In `build`: detect orientation via `MediaQuery.of(context).orientation`
- Switch between `FocusLayout` (portrait) and `FocusLayoutLandscape` (landscape)
- Pass same slots (mode, timer, cycle, controls, task)

### 6.4 TAWT Wordmark in Landscape
**File:** `lib/features/focus/focus_screen.dart`
- In landscape: hide bottom-right `Positioned` wordmark (clutters control zone)
- Option A: Remove entirely in landscape
- Option B: Move inside right zone column bottom (above gesture bar)
- **Decision:** Hide in landscape (cleaner, per spec)

### 6.5 Settings/Menu Button Position
**File:** `lib/features/focus/focus_screen.dart`
- Keep top-right `⋮` button in both orientations
- Ensure it doesn't overlap status bar (SafeArea handles this)

---

## 7. Implementation Order (Dependencies)

| Phase | Tasks | Depends On |
|-------|-------|------------|
| 1 | Light-mode status bar + edge fixes | None |
| 2 | Consolidate reset (remove cycle icon, add hint, long-press) | None |
| 3 | Tabular numerals verification | None |
| 4 | Task selector pill styling | None |
| 5 | Animated control capsule + Play contrast + haptics | Phase 2 (reset button changes) |
| 6 | Landscape two-zone layout + wordmark hide | Phase 5 (controls ready) |

---

## 8. Validation Checklist

### Light Mode
- [ ] Status bar icons dark in light theme (portrait + landscape)
- [ ] No black edge strips on any orientation
- [ ] Navigation bar white in light, black in dark

### Controls
- [ ] Single Reset button in control capsule
- [ ] Cycle reset via long-press + haptic
- [ ] Hint text visible under cycle line
- [ ] Play/Pause button solid black/white (matches active pill)
- [ ] Running: capsule shrinks, Reset/Skip slide behind + fade
- [ ] Paused: capsule expands, Reset/Skip slide out + fade in
- [ ] Haptics on Play/Pause, Skip, long-press Reset

### Task Selector
- [ ] "current task: none" renders as bordered pill
- [ ] Tap opens task panel
- [ ] Visual parity with mode pills

### Tabular Numerals
- [ ] Timer digits don't jitter during countdown
- [ ] Cycle count digits stable

### Landscape
- [ ] Two-zone layout activates on rotation to landscape
- [ ] All controls fit without scrolling
- [ ] Task selector not crushed near bottom gesture bar
- [ ] TAWT wordmark hidden in landscape
- [ ] Rotate back to portrait restores vertical layout

---

## 9. Files to Modify

| File | Changes |
|------|---------|
| `lib/app.dart` | Reactive SystemUiOverlayStyle |
| `lib/features/focus/focus_screen.dart` | Orientation-based layout switch, hide wordmark in landscape |
| `lib/features/focus/focus_layout.dart` | Add `FocusLayoutLandscape` class |
| `lib/features/timer/presentation/timer_controls.dart` | **Major rewrite**: animated capsule, contrast, haptics, long-press |
| `lib/features/timer/presentation/cycle_line.dart` | Remove reset icon, add hint text |
| `lib/features/tasks/presentation/active_task_line.dart` | Pill styling for task selector |

---

## 10. Out of Scope

- Progress ring around timer (mentioned as future)
- `flutter_animate` / `animations` packages (built-in Flutter sufficient)
- Modal bottom sheets for task/duration editing (current dialogs work)
- Theme switching animations (current instant switch is fine)

---

## 11. Risks & Mitigations

| Risk | Mitigation |
|------|------------|
| Animated capsule layout complexity | Prototype with `AnimatedContainer` + `Stack` + `AnimatedPositioned` first; test on low-end devices |
| Landscape layout on foldables/split-screen | Use `LayoutBuilder` constraints, not just orientation; test `MediaQuery.sizeOf(context)` |
| Long-press conflicts with scroll | Reset button not in scrollable area; `GestureDetector` with `onLongPress` only |
| SystemUiOverlayStyle not updating on theme change | Use `ref.listen(settingsProvider.select(...))` in `TawtApp` to trigger rebuild |

---

## 12. Next Steps

1. Begin with **Phase 1** (light-mode fixes) — lowest risk, immediate visual improvement
2. Proceed sequentially through phases
3. After each phase: manual test on device (portrait + landscape, light + dark)
4. Final integration test: full rotation cycle in both themes