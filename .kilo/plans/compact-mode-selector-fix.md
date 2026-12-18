# Compact Landscape Mode Selector Fix Plan

## Root Cause Analysis

The compact landscape mode selector renders as a nearly full-width capsule because:

1. **Constraint Flow:**
   - `FocusLayout` wraps `ModeSelector` in `Center` with `BoxConstraints(maxWidth: contentWidth)`
   - `Center` passes loose constraints (maxWidth = contentWidth, minWidth = 0)
   - `ModeSelector` passes these constraints to `_CompactModeSelector`
   - `_CompactModeSelector` returns `PopupMenuButton` with child `Row(mainAxisSize: MainAxisSize.min)`

2. **The Problem:** `PopupMenuButton` doesn't properly shrink-wrap when given a finite `maxWidth` constraint. It expands to fill the available width even though its child uses `MainAxisSize.min`.

3. **Why Center doesn't help:** `Center` centers its child but doesn't constrain its width. The child can still expand to the maxWidth.

## Solution

Wrap the `PopupMenuButton` in a constraint that forces shrink-wrapping. The cleanest approach is to use `ConstrainedBox` with `maxWidth: double.infinity` (or no maxWidth) combined with the child's natural sizing, or better yet, use `SizedBox` with the child's intrinsic width.

However, since we can't know the intrinsic width beforehand, the best approach is to wrap the `PopupMenuButton` in a `Center` (which provides loose constraints) or use `Align` with `widthFactor: 1.0` inside the existing `Center`.

Actually, the simplest fix: **Add a `Center` wrapper around the `PopupMenuButton` inside `_CompactModeSelector`** - this will provide loose constraints to the PopupMenuButton, allowing it to size to its child.

Wait, there's already a `Center` in FocusLayout. The issue is that the `Center` passes loose constraints, but the PopupMenuButton still expands. 

The real fix: **Use `ConstrainedBox(constraints: BoxConstraints(maxWidth: double.infinity))` or `SizedBox.shrink()` or wrap PopupMenuButton in another Center/Align that forces tight constraints.**

Best approach: **Wrap the PopupMenuButton in an `Align(widthFactor: 1.0)`** - this forces the child to be its intrinsic width and centers it.

Let me implement this.

## Files to Modify

- `lib/features/timer/presentation/mode_selector.dart` - Add `Align(widthFactor: 1.0)` wrapper around `PopupMenuButton` in `_CompactModeSelector`

## Implementation

```dart
// In _CompactModeSelector.build():
return Align(
  widthFactor: 1.0,
  child: PopupMenuButton<TimerMode>(...),
);
```

This forces the PopupMenuButton to size to its intrinsic width (determined by its child Row with MainAxisSize.min) while remaining centered.

## Fixed Dimensions (per requirements)

- Font size: 13px
- Horizontal padding: 10px  
- Vertical padding: 6px
- Text-to-arrow spacing: 3px
- Dropdown arrow: 14px

## Testing

Run `flutter analyze` and `flutter test`. The widget test `no layout overflow across phone, narrow, tablet, and desktop viewports` should pass at landscape sizes.