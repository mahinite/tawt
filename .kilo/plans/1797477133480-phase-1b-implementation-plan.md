# Phase 1B Implementation Plan: Focus Experience, Tasks Page, and Task Management UX

## Overview

This plan covers Phase 1B implementation as specified in `phases.md`. The goal is to complete the responsive Focus experience and build the agreed user-facing task-management workflow before changing the deeper task timing model (Phase 1C).

**Constraints from phases.md:**
- Preserve Riverpod 3 and existing architecture
- No new dependencies
- Do not implement task timing modes (Phase 1C)
- Do not rewrite timer engine/persistence
- Do not fabricate unresolved product choices
- Separate UI state from durable task domain state where appropriate

---

## Current State Analysis

### Navigation (Currently)
- `FocusScreen` uses `showTawtPanel()` which shows:
  - **Compact**: `showModalBottomSheet` (TaskPanel/SettingsPanel)
  - **Expanded**: `showDialog` with constrained dialog
- No full-screen routes exist for Tasks or Settings

### Task Panel (Currently)
- Single list with Active + Completed sections
- Inline quick-add form at bottom
- `TaskItem` has: Select (non-active), Complete, PopupMenu (Move Up/Down/Delete)
- No tabs, no dedicated edit page, no drag-and-drop reordering
- Completion/Deletion: no Undo

### Task Model (Currently)
- Fields: `id`, `title`, `targetMinutes`, `completedSeconds`, `status`, `priority`, `createdAtMs`, `completedAtMs`, `updatedAtMs`, `projectId`
- Progress computed: `completedSeconds / targetSeconds`
- Persisted via `TaskRepository` → SharedPreferences
- **Phase 1B constraint:** Preserve existing fields during deletion/Undo. Do not reinterpret `completedSeconds`. Do not add new timing fields.

### Focus Layout (Currently)
- `FocusLayout` has compact (vertical stack) and expanded (two-zone side-by-side)
- Expanded: Left zone = Timer + Cycle, Right zone = Controls + Task
- Known issues: 47px landscape task-panel overflow, black strip in landscape light mode

### Existing Constants (from `app_constants.dart`)
- `minDurationMinutes = 1`
- `maxDurationMinutes = 90`
- `defaultTaskMinutes = 60`

### Settings (Current)
- `autoAdvanceTask = false` (global, not per-task)

---

## Implementation Scope

### 1. Full-Screen Navigation for Tasks & Settings (Mobile)
**Approach:** Use existing `Navigator` with `MaterialPageRoute` — no GoRouter, no new dependencies.

**Files to Modify/Create:**
- `lib/features/focus/focus_screen.dart` - Replace `showTawtPanel` with `Navigator.push(MaterialPageRoute(...))`
- `lib/features/tasks/presentation/task_panel.dart` → Convert to `TasksPage` (full-screen route)
- `lib/features/settings/presentation/settings_panel.dart` → Convert to `SettingsPage` (full-screen route)
- `lib/features/tasks/presentation/tasks_page.dart` (NEW)
- `lib/features/settings/presentation/settings_page.dart` (NEW)
- `lib/features/tasks/presentation/task_edit_page.dart` (NEW)

**Key Changes:**
- Mobile: Full-screen pages with visible back button (AppBar leading) + Android back gesture support
- Desktop/Web: Retain existing `showTawtPanel` dialog/bottom sheet behavior (adaptive)
- Timer state preserved during navigation (Riverpod providers survive route pushes)

### 2. Tasks Page: Active/Completed Tabs + Quick-Add + Edit
**Files to Create:**
- `lib/features/tasks/presentation/tasks_page.dart` - Main page with `TabBar` (Active / Completed)
- `lib/features/tasks/presentation/active_tasks_tab.dart` - Active tasks list with quick-add
- `lib/features/tasks/presentation/completed_tasks_tab.dart` - Completed tasks with "Delete All"
- `lib/features/tasks/presentation/task_edit_page.dart` - Dedicated edit page for task details

**Files to Modify:**
- `lib/features/tasks/presentation/tasks_notifier.dart` - Add: `editTask`, `reorderTasks`, `undoDeletion`, `deleteAllCompleted`, `completeTask` (preserve existing behavior)
- `lib/features/tasks/presentation/task_item.dart` - Update for drag handle, three-dot menu (Edit, Delete), completion button

### 3. Drag-and-Drop Reordering
**Approach:** Use `ReorderableListView` (Flutter native, no new deps)
- Only for Active tasks tab
- Drag handle on each row (not whole-row drag)
- On reorder: capture first Active task ID before, apply reorder, capture after → compare
- If first Active task changed while Pomodoro running → trigger interruption

### 4. Task Completion Behavior (Agreed, Preserve Exactly)
- Completing the **current task** while Pomodoro is running → immediately advances to next Active task
- Pomodoro continues running; **must not pause**
- Next task becomes current immediately (first Active task in ordered list)
- If Pomodoro is paused or on a break → next task waits until focus resumes
- Completing a **non-current task** → must not interrupt current task or Pomodoro
- Completed tasks move to Completed tab
- **No completion Undo** (unresolved per phases.md — report to product owner)

### 5. Undo System (Deletion Only — Completion Undo Unresolved)
**Deletion Undo (fully specified):**
- One snackbar, latest deletion only, 5-second timeout
- New deletion replaces previous undo opportunity + resets timeout
- No stacked snackbars or undo history
- Current-task deletion pauses Pomodoro; non-current does not
- Undo restores latest deleted task to exact previous position + restores all existing Task fields
- Undo never silently resumes Pomodoro
- Monochrome styling per Tawt visual language

**Implementation (clean, single mechanism):**
- `TasksNotifier` owns the `lastDeletedTask` record and its validity
- UI displays a 5-second SnackBar (notifier does not manage separate timer)
- On new deletion: replace `lastDeletedTask`, show new SnackBar (auto-replaces previous)
- On SnackBar timeout/dismissal: invalidate that Undo opportunity (`lastDeletedTask = null`)
- On Undo action: call `tasksNotifier.undoDeletion()`, cancel SnackBar

**Files to Modify:**
- `lib/features/tasks/presentation/tasks_notifier.dart` - Track `lastDeletedTask` (nullable Task + original index)
- `lib/features/tasks/presentation/tasks_page.dart` - Show SnackBar with Undo action
- `lib/features/tasks/presentation/undo_snackbar.dart` (NEW) - Monochrome undo snackbar component

**Completion Undo (unresolved per phases.md):**
- Do not implement
- Report required product decision: timeout, snackbar channel sharing with deletion Undo

### 6. Landscape Focus Redesign
**Files to Modify:**
- `lib/features/focus/focus_layout.dart` - Redesign `_buildExpandedLayout`
- `lib/features/timer/presentation/timer_controls.dart` - Add vertical control rail variant
- `lib/features/focus/focus_screen.dart` - Pass layout constraints appropriately

**Design Requirements:**
- Timer as visual hero (large, prominent)
- Current task visually connected to timer hierarchy (not isolated in separate zone)
- Vertical Play/Pause/Skip rail on right where constraints allow
- Mode selector adapts to available width
- No circular progress ring; optional hairline progress tied to actual timer state
- Fix 47px overflow at source (constraint/layout logic)
- Investigate black strip root cause: check `ColoredBox` backgrounds, `SafeArea`, `MediaQuery` padding, system bar color on rotation

### 7. Keyboard Stability Fix
**Investigate First (do not blindly add padding):**
- Check `Scaffold.resizeToAvoidBottomInset` behavior (default true)
- Check `SafeArea` and keyboard insets interaction
- Check `SingleChildScrollView` constraints
- Check `IntrinsicHeight`/`IntrinsicWidth` usage causing layout passes
- Check competing layout updates during keyboard transitions

**Files to Modify:**
- `lib/features/tasks/presentation/tasks_page.dart` (converted from task_panel)
- `lib/features/settings/presentation/settings_page.dart` (converted from settings_panel)
- Apply smallest correct fix (likely: ensure scrollable content, remove IntrinsicHeight wrapping scrollable)

### 8. Manual Reorder Interruption Logic (Corrected Architecture)
**Detection:**
1. In `TasksNotifier.reorderTasks()`: capture `firstActiveTaskIdBefore = pendingTasks.firstOrNull?.id`
2. Apply reorder (batch priority update)
3. Capture `firstActiveTaskIdAfter = pendingTasks.firstOrNull?.id`
4. If `firstActiveTaskIdBefore != firstActiveTaskIdAfter` AND Pomodoro running → trigger interruption

**Coordination (no circular dependency):**
- The ordered task list IS the single source of truth. After reorder, the first Active task is automatically current — no separate `setActiveTask` call needed.
- `TasksNotifier` calls `ref.read(timerProvider.notifier).pauseForTaskInterruption()`
- `TimerNotifier.pauseForTaskInterruption()`:
  - Simply pauses the Pomodoro (via `timerEngine.pause()`)
  - Does NOT modify task selection
  - New task's timer starts only on explicit Play (existing behavior)
- `ActiveTaskLine` on Focus screen derives current task from `tasksProvider.activeTask` (first Active task)

**Edge Case (document for product owner):**
- If Pomodoro is already paused or in a break when reorder changes first task → preserve existing paused/break state (do not invent new behavior)

**Files to Modify:**
- `lib/features/tasks/presentation/tasks_notifier.dart` - `reorderTasks` with before/after detection
- `lib/features/timer/presentation/timer_notifier.dart` - Add `pauseForTaskInterruption()`

---

## Detailed Implementation Sequence

### Step 1: Full-Screen Tasks Page (Mobile)
1. Create `tasks_page.dart`:
   - `Scaffold` + `AppBar` (title "Tasks", leading back button)
   - `TabBar` (Active / Completed)
   - `TabBarView` with `ActiveTasksTab` / `CompletedTasksTab`
2. Create `active_tasks_tab.dart`:
   - `ReorderableListView` with drag handles
   - Inline quick-add at top (title + duration fields, using existing constants)
   - Each item: `TaskItem` with three-dot menu (Edit, Delete), completion button
   - Tap task row → `Navigator.push(MaterialPageRoute(builder: (_) => TaskEditPage(task: task)))`
3. Create `completed_tasks_tab.dart`:
   - List of completed tasks
   - "Delete All" button with confirmation dialog
   - Each item: Delete only
4. Create `task_edit_page.dart`:
   - `Scaffold` + `AppBar` (title "Edit Task", leading back)
   - Form with name, allocated duration (clamped to 1-90 min)
   - Save/Cancel buttons
   - Pre-fill from existing task

### Step 2: Full-Screen Settings Page (Mobile)
1. Create `settings_page.dart`:
   - `Scaffold` + `AppBar` (title "Settings", leading back)
   - Move existing settings content into `ListView`
   - Ensure keyboard stability (investigate first, then fix)

### Step 3: Update FocusScreen Navigation
1. In `focus_screen.dart`:
   - Replace `showTawtPanel()` for Tasks → `Navigator.push(MaterialPageRoute(builder: (_) => TasksPage()))`
   - Replace `showTawtPanel()` for Settings → `Navigator.push(MaterialPageRoute(builder: (_) => SettingsPage()))`
   - For desktop/web (`LayoutMode != compact`): keep existing `showTawtPanel` dialog behavior
   - `ActiveTaskLine.onOpenTasks` → navigate to TasksPage

### Step 4: TasksNotifier Enhancements
1. `editTask(id, title, targetMinutes)` - update task, persist
2. `reorderTasks(oldIndex, newIndex)`:
   - Capture `firstActiveIdBefore`
   - Batch priority swap using existing `moveTaskPriority` logic
   - Capture `firstActiveIdAfter`
   - If changed + Pomodoro running → `timerNotifier.pauseForTaskInterruption()`
3. `undoDeletion(task, originalIndex)` - restore task at exact index with all fields
4. `deleteAllCompleted()` - with confirmation, persist
5. `completeTask(id)` - preserve existing behavior (see Completion Behavior above)
6. Track `lastDeletedTask` (nullable Task + original index) for Undo

### Step 5: Deletion Undo SnackBar Implementation
1. Create `undo_snackbar.dart` with monochrome styling (Tawt colors)
2. In `TasksPage`: on deletion, show SnackBar with Undo action (5s duration)
3. On Undo: call `tasksNotifier.undoDeletion()`, hide SnackBar
4. On new deletion: replace `lastDeletedTask`, show new SnackBar (auto-replaces previous)
5. On SnackBar timeout/dismissal: `tasksNotifier.clearUndoRecord()`

### Step 6: Landscape Focus Layout Redesign
1. Redesign `_buildExpandedLayout` in `focus_layout.dart`:
   - Single unified column (not two separate zones) with timer as hero
   - Current task positioned above/below timer (visually connected)
   - Vertical control rail on right where width allows (use `LayoutBuilder`)
   - Mode selector: wrap or row based on width
   - No circular progress ring
   - Ensure no overflow at 640px, 800px, 1024px, 1440px widths
2. Create vertical `TimerControls` variant (`VerticalTimerControls`)
3. Fix black strip: systematic debug of backgrounds, SafeArea, system bars

### Step 7: Keyboard Stability Investigation + Fix
1. Profile keyboard open/close in current `TaskPanel`/`SettingsPanel`
2. Identify root cause: `IntrinsicHeight`? `SafeArea`? Competing layouts?
3. Apply minimal fix in new `TasksPage`/`SettingsPage`
4. Verify: no jumping, clipping, focus loss, delayed text

### Step 8: Reorder Interruption Logic
1. In `TasksNotifier.reorderTasks()`: implement before/after first-task detection
2. In `TimerNotifier`: add `pauseForTaskInterruption()`
3. Coordinate: pause Pomodoro, new task starts only on explicit Play

### Step 9: Testing & Verification
1. Add widget tests for:
   - Navigation back preserves Pomodoro state (timer running/paused, remaining, mode, cycleCount)
   - Task list ordering: first Active = current task; no separate selection state
   - Edit vs Complete: distinct actions, edit navigates to page
   - **Completion behavior:**
     - Complete current task while running → advances immediately, Pomodoro continues
     - Complete current task while paused/break → next task waits for Play
     - Complete non-current task → no interruption
   - Delete current task while running → pauses Pomodoro, promotes next, shows Undo
   - Delete non-current task while running → Pomodoro continues, shows Undo
   - **Consecutive current-task deletions test:**
     1. Delete current task A while running
     2. Task B becomes current and Pomodoro pauses
     3. Delete B before first Undo timeout
     4. Undo
     5. B returns to its position immediately before its deletion
     6. A remains deleted
     7. Pomodoro remains paused
   - Latest-only undo replacement + 5s timeout (fake clock)
   - Reorder interruption (drag to top while running → pause, deferred start)
   - Reorder without changing first item → no pause
   - Completed tasks persist in Completed tab; Delete All asks confirmation
   - **Responsive layout tests (width × height):**
     - Compact portrait (e.g., 360×640)
     - Compact landscape (e.g., 640×360)
     - Expanded landscape (e.g., 1024×600)
     - Narrow expanded (e.g., 720×480)
     - Desktop-like (e.g., 1440×900)
   - Keyboard open/close: no jumping, clipping, focus loss, delayed text
2. Run `flutter analyze`, `flutter test`
3. Manual testing per `phases.md` Mahin's testing checklist

---

## File Change Summary

### New Files (~8)
```
lib/features/tasks/presentation/
├── tasks_page.dart              # Full-screen Tasks route with tabs
├── active_tasks_tab.dart        # Active tab: ReorderableListView + quick-add
├── completed_tasks_tab.dart     # Completed tab: list + Delete All
├── task_edit_page.dart          # Dedicated edit page for task
├── task_item.dart               # Updated for drag handle, three-dot menu
└── undo_snackbar.dart           # Monochrome undo snackbar component

lib/features/settings/presentation/
├── settings_page.dart           # Full-screen Settings route

lib/features/timer/presentation/
├── vertical_timer_controls.dart # Vertical control rail variant
```

### Modified Files (~9)
```
lib/features/focus/focus_screen.dart       # Navigation → push MaterialPageRoute
lib/features/focus/focus_layout.dart       # Landscape redesign
lib/features/timer/presentation/timer_controls.dart  # Vertical variant export
lib/features/timer/presentation/timer_notifier.dart  # pauseForTaskInterruption()
lib/features/tasks/presentation/tasks_notifier.dart  # edit, reorder, undo, deleteAll, completeTask
lib/features/tasks/presentation/active_task_line.dart  # Tap opens Tasks page
```

---

## Key Design Decisions (Resolved)

### 1. Routing: Native Navigator with MaterialPageRoute
- No GoRouter, no new dependency
- Mobile: `Navigator.push(MaterialPageRoute(...))` for Tasks/Settings/Edit
- Desktop/Web: Retain `showTawtPanel` dialog/bottom sheet (adaptive via `LayoutMode`)

### 2. Completion Undo: Unresolved
- Implement deletion Undo per spec
- Completion: remove from Active, add to Completed, no Undo yet
- Report to product owner: timeout? shared snackbar channel? separate?

### 3. Drag-and-Drop: ReorderableListView with Drag Handles
- Native Flutter, no new deps
- Drag handle icon (not whole row)
- Batch priority update in notifier

### 4. Task Duration Rules: Use Existing Constants
- Min: 1 min (`AppConstants.minDurationMinutes`)
- Max: 90 min (`AppConstants.maxDurationMinutes`)
- Default quick-add: 60 min (`AppConstants.defaultTaskMinutes`)
- No zero duration (clamped to 1)

### 5. Reorder Detection: Before/After First Active Task ID
- Not index-based; captures actual current task identity
- Only triggers interruption if Pomodoro running

### 6. Interruption Coordination: TimerNotifier.pauseForTaskInterruption()
- No circular dependency: TasksNotifier detects change, calls TimerNotifier to pause only
- Ordered task list is single source of truth — first Active task is automatically current
- TimerNotifier does not modify task selection

### 7. Deletion Undo: Notifier Owns Record, UI Shows SnackBar
- Single mechanism: `lastDeletedTask` in notifier, 5s SnackBar in UI
- New deletion replaces record + SnackBar
- Timeout/dismissal invalidates record
- Undo restores exact state, never resumes Pomodoro

---

## Phase 1C Boundary Preservation

- **Preserve** existing Task fields (`completedSeconds`, etc.) during deletion/Undo
- **Do not reinterpret** `completedSeconds` semantics
- **Do not add** new timing fields (remainingSeconds, overtime, etc.)
- **Do not implement** task timer/stopwatch accounting or overtime behavior
- Phase 1B only preserves and restores existing state; Phase 1C formalizes accounting

---

## Risk Assessment

| Risk | Likelihood | Impact | Mitigation |
|------|------------|--------|------------|
| Navigation breaks timer state | Low | High | Riverpod providers survive route push; test explicitly |
| Drag reorder loses task timing | Low | High | Task model already has `completedSeconds`; interruption preserves it |
| Keyboard jitter persists | Medium | Medium | Investigate root cause first; apply minimal fix |
| Landscape overflow not fixed | Medium | High | Test at multiple widths/heights; use LayoutBuilder constraints |
| Black strip root cause unclear | Medium | Medium | Systematic debug: backgrounds, safe areas, system bars |
| Undo snackbar conflicts | Low | Medium | Single `ScaffoldMessenger`; replace-on-new pattern |

---

## Validation Checklist (from phases.md)

### Automated Tests
- [ ] Navigation back preserves Pomodoro state (timer running/paused, remaining, mode, cycleCount)
- [ ] Task list ordering: first Active = current task; no separate selection state
- [ ] Edit vs Complete: distinct actions, edit navigates to page
- [ ] **Completion behavior:**
  - Complete current task while running → advances immediately, Pomodoro continues
  - Complete current task while paused/break → next task waits for Play
  - Complete non-current task → no interruption
- [ ] Delete current task while running → pauses Pomodoro, promotes next, shows Undo
- [ ] Delete non-current task while running → Pomodoro continues, shows Undo
- [ ] **Consecutive current-task deletions:** Delete A (running) → B becomes current + pauses → Delete B → Undo → B restored to pre-deletion position, A deleted, Pomodoro paused
- [ ] Latest-only undo replacement + 5s timeout (fake clock)
- [ ] Reorder interruption (drag to top while running → pause, deferred start)
- [ ] Reorder without changing first item → no pause
- [ ] Completed tasks persist in Completed tab; Delete All asks confirmation
- [ ] **Responsive layout tests (width × height):**
  - Compact portrait (e.g., 360×640)
  - Compact landscape (e.g., 640×360)
  - Expanded landscape (e.g., 1024×600)
  - Narrow expanded (e.g., 720×480)
  - Desktop-like (e.g., 1440×900)
- [ ] Keyboard open/close: no jumping, clipping, focus loss, delayed text

### Manual Tests (Mahin's Testing)
- [ ] Focus → Tasks → back (visible back, Android gesture, system button)
- [ ] Settings text field with keyboard open/close
- [ ] Focus portrait/landscape, light/dark: timer hierarchy, vertical controls, safe areas
- [ ] Add, edit, reorder, complete, delete tasks
- [ ] Real device checks for system bars, gesture insets

---

## Open Questions for Product Owner

1. **Completion Undo**: Should it share the 5s/single-snackbar channel with deletion Undo, or have independent behavior? What timeout?
2. **Reorder during paused/break**: If Pomodoro is already paused or in a break when reorder changes first task → preserve existing state (no new behavior invented). Confirm this is acceptable.

---

## Implementation Order (Recommended)

1. **Full-screen Tasks Page + Navigation** (foundation)
2. **Full-screen Settings Page** (parallel)
3. **Task Edit Page** (core UX)
4. **Drag-and-drop Reordering** (interaction)
5. **Deletion Undo System** (safety)
6. **Landscape Focus Redesign** (visual polish)
7. **Keyboard Stability Investigation + Fix** (quality)
8. **Reorder Interruption Logic** (integration)
9. **Tests + Manual Verification** (validation)

---

## Estimated Files Changed: ~17 (8 new, 9 modified)

This plan is ready for implementation.