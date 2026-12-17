# Tawt --- Implementation Phases and Nemotron Work Orders

**Purpose:** This document is the execution playbook for Tawt. Each
phase contains a scope summary, a copy-ready Nemotron prompt, user
testing instructions, and a review checklist for evaluating Nemotron's
output.

**Important:** Work through phases sequentially unless a verified
critical defect requires reprioritization. Do not send Nemotron every
phase at once. Give it only the current approved work order.

------------------------------------------------------------------------

# How to use this document

For each phase:

1.  Create a checkpoint commit or branch before work begins.
2.  Send Nemotron the prompt for that phase.
3.  Review its plan before allowing implementation if the prompt
    requests a plan-first response.
4.  Keep the agent within the phase's scope.
5.  Ask it to report changed files, reasoning, tests, and known
    limitations.
6.  Run the manual checks listed under **Mahin's testing**.
7.  Review the diff and verify the acceptance criteria.
8.  Only then move to the next phase.

## Current project status and locked product decisions (2026-12-17)

This section supersedes older provisional notes wherever they conflict.
It records decisions already made with the product owner; Nemotron must
implement them rather than reopening them. Do not infer that a phase is
complete merely because an earlier report said so.

### Engineering baseline

- Phase 0A/0B decisions are closed and approved. Preserve the existing
  Flutter/Dart + Riverpod 3 architecture.
- No new dependencies in Phases 0–4. Use native Flutter animation APIs.
  `animations`, `flutter_animate`/`flutter_animate_plus`, and
  `flutter_svg` remain deferred; `dynamic_color` is rejected. Rive is a
  conditional future choice for authored state-driven scenes.
- Use `CustomPainter`/Flutter tickers for appropriate 2D particle work
  and `FragmentProgram` for GLSL shaders. Implement any CPU fallback
  explicitly; do not assume one is generated automatically. Do not
  claim shaders are inherently faster. Do not create a universal
  environment renderer.
- `wakelock_plus` is deferred unless a keep-awake requirement is approved
  and actual SDK/minSdk/build compatibility is verified.
- Timer calculations remain timestamp/wall-clock based, not frame- or
  tick-count based. Preserve the current feature-oriented architecture.

### Phase 1 implementation status

The first Phase 1 implementation/correction report described a
constraint-driven two-zone landscape layout, Android edge-to-edge/system
bar handling, and separate timer-reset and cycle-count-reset actions.
The product owner reviewed screenshots. The two-zone layout is now
visible, but the result still needs a deliberate landscape design pass.
A landscape task-panel overflow of approximately 47 px was visible, and
a black strip remains visible in landscape light mode with root cause
unconfirmed. Do not mark these as fixed without reproducing and verifying
them. The screenshots did not include a complete light-theme verification
set.

Important reset distinction: resetting the current timer and resetting
the completed Pomodoro cycle count are separate operations. Preserve
both where their respective controls are exposed; do not remove one
merely to make the interface look less duplicated.

### Locked task and navigation behavior

- The Tasks page is a full-screen mobile page/route, not a bottom sheet
  or dialog. Settings is also a full-screen mobile page/route. Provide a
  visible back control and support Android system back gesture/button
  and accessibility back navigation. Navigation back returns to Focus
  without resetting or losing timer state. Desktop/web presentation
  may use an appropriate dialog/panel/navigation treatment later; do
  not force the mobile interaction onto every form factor.
- Tapping the active-task display on Focus opens the Tasks page. The
  ordered Active task list is the single source of truth for the current
  task: its first item is current. There is no separate tap-to-select
  action on task rows. Reordering changes which task is current.
- Tasks page has Active and Completed tabs. Completed tasks remain in
  Completed until explicitly deleted. Provide a confirmed Delete all
  action for completed tasks. Completing a task removes it from Active
  and offers a temporary Undo action that restores its prior queue
  position/status. The completion-undo timeout is not yet specified.
- Active tasks are ordered top-to-bottom by priority and can be
  reordered by drag-and-drop; do not add up/down buttons. Each row has a
  three-dot menu with Edit and Delete. Completion is a distinct action,
  not the same as editing. Quick-add is an inline field at the top of
  Active tasks with minimal input and a sensible default duration.
  Tapping an existing task opens a dedicated editor for its name,
  allocated duration, and other supported properties.
- Deleting the current task pauses Pomodoro, removes that task, and
  promotes the next active task to current. Offer Undo. Undo restores
  the deleted task at its exact former position, restores its previous
  remaining countdown and accumulated focus time, and restores the
  prior current-task state. Pomodoro remains paused; Undo never silently
  resumes it.
- Deleting a non-current task does not pause Pomodoro. Offer Undo and
  restore its exact former queue position and task timing data.
- Task deletion uses one snackbar/undo opportunity only. It represents
  the latest deletion; no stacked snackbars and no undo history. A new
  deletion replaces the previous deletion's undo opportunity and resets
  a 5-second timeout. Undo restores only the latest deleted task. Once
  replaced or timed out, the earlier deletion is committed. Style the
  snackbar in Tawt's restrained monochrome visual language.
- If the current task changes because the user manually drags another
  task to the top while the current task is running, preserve the
  interrupted task's remaining time and accumulated focus time, make
  the new first task current, and pause Pomodoro. Do not start the new
  task timer until the user returns to Focus and presses Play. If the
  reorder does not change the first task, do not pause. This manual
  intervention behavior is distinct from automatic advancement after
  completion/expiry.

### Locked global task-timing behavior

Task timing mode and task advancement mode are global settings, not
per-task settings, and appear in this order:

1. Task timer mode: Timer or Stopwatch.
2. Task advancement: Auto advance or Manual advance.

- Auto advance permits Timer only. Stopwatch is disabled with a clear
  explanation while Auto advance is selected. Manual advance permits
  either Timer or Stopwatch. Auto + Stopwatch is unavailable.
- Task timing runs only during active Pomodoro focus. It pauses whenever
  Pomodoro is paused or in a break. The main Pomodoro Play/Pause is the
  only pause control; there is no separate task-timer pause button.
- Auto + Timer: when the task allocation expires, mark the task
  completed and advance immediately. Start/resume the next task timer
  immediately if Pomodoro focus is running. Do not pause Pomodoro. If
  no active task remains, show the empty-task Focus state while
  Pomodoro continues.
- Manual + Timer: when the allocation reaches zero, keep the task
  current, notify the user, and show an overtime counter such as
  `+MM:SS`. Overtime accrues only during active Pomodoro focus and
  pauses with Pomodoro. Do not auto-complete the task. The user marks
  it complete manually.
- Manual + Stopwatch: accumulate focused elapsed time until the user
  manually completes the task.
- Completing a task manually advances immediately to the next task if
  one exists. If Pomodoro focus is running, the next task timer starts
  immediately; if Pomodoro is paused or in a break, it waits until
  focus resumes. The Pomodoro itself never pauses because a task was
  completed or auto-advanced.
- If the user completes a timed task before its allocation expires,
  record only actual focused time; discard unused allocation. Example:
  a 30-minute allocation completed after 12 minutes records 12 minutes.
- Preserve each task's remaining countdown and accumulated stopwatch/
  focus time when switching away and returning. Editing an allocation
  preserves accumulated actual time. Example: 30-minute estimate with
  12 minutes spent, changed to 45 minutes, leaves 33 minutes. If the
  new estimate is below already accumulated time, enter overtime in
  Manual + Timer mode. Preserve estimated duration and actual focused
  duration separately for future statistics.
- Record actual focus time durably across sessions. Avoid deriving it
  from task creation timestamps or relying on UI tick frequency.

### Decisions intentionally not invented

The following details still require product-owner input or a later
explicit design decision. Nemotron must not silently choose them:

- Whether completed-task Undo has the same 5-second window as deletion
  Undo, and whether completion Undo shares the same single snackbar
  channel with deletion Undo.
- Exact notification/sound choices and wording for manual timer expiry.
- Whether task duration can be zero, the allowed duration range/step,
  and how invalid/empty quick-add input is handled.
- Exact task properties beyond name and allocated duration.
- Behavior when a task is deleted/reordered while Pomodoro is already
  paused or in a break, beyond the explicit rules above. Preserve the
  existing paused/break state unless a necessary transition is proposed
  and approved.
- Exact completed-task retention limits and any statistics UI.

## Global rules for every Nemotron task

These rules apply to every prompt below.

-   Treat the current repository and current branch as the source of
    truth. Reinspect files; do not rely on old audit notes as proof.
-   Do not rewrite the app architecture wholesale.
-   Preserve Riverpod 3 and existing working abstractions unless a
    specific, evidenced problem requires a change.
-   Do not add dependencies without approval and a compatibility
    explanation.
-   Do not alter unrelated features or files.
-   Do not delete, reset, overwrite, migrate, or clear user data.
-   Do not run destructive Git, shell, database, or filesystem commands.
-   Do not change timer business logic during a UI-only phase.
-   Do not claim runtime verification if the app was not run.
-   Distinguish confirmed findings from assumptions and hypotheses.
-   Do not hide warnings, skip tests, or weaken analysis rules to make
    checks pass.
-   Before editing, state the intended files and plan. If the work
    reveals a need to expand scope, stop and ask.
-   After editing, report the exact files changed, what changed, why,
    tests run, results, and remaining risks.
-   Do not commit or push unless explicitly asked.
-   Keep changes small enough to review and revert.

------------------------------------------------------------------------

# Phase 0 --- Baseline audit and technical decisions

## Summary

**Goal:** Establish an accurate picture of the current application
before changing it.

This phase has two parts:

-   **0A --- Repository and runtime audit:** Verify the architecture,
    known UI defects, performance concerns, timer reliability, and
    Android integration.
-   **0B --- UI package and technology evaluation:** Evaluate the
    proposed Flutter technologies and make a reasoned dependency
    decision.

**No implementation and no package installation in Phase 0.**

### Areas to inspect

-   Focus screen, timer display, timer controls, task panel, settings,
    themes, layout constraints, and system UI configuration.
-   Riverpod subscriptions and state update paths.
-   Text input handling and list construction.
-   Timer engine, timer persistence, lifecycle restoration, and
    completion handling.
-   Notification initialization, permissions, scheduling, and Android
    configuration.
-   Existing animations, asset management, and typography.
-   `pubspec.yaml`, lockfile, Flutter/Dart SDK constraints, Android
    Gradle/Kotlin configuration, manifest, and web bootstrap.

### Known UI issues to verify

1.  Light-mode status bar icons are white against a white background.
2.  A dark strip appears along an edge in landscape light mode.
3.  Duplicate reset controls are visible.
4.  The current-task selector looks like static text.
5.  Landscape uses a portrait-like vertical stack rather than a
    deliberate two-zone layout.

### Technology candidates

-   Native Flutter animation APIs.
-   `animations`.
-   `flutter_animate` and `flutter_animate_plus`.
-   Rive.
-   `CustomPainter`.
-   `FragmentProgram` and GLSL fragment shaders.
-   `flutter_svg`.
-   `wakelock_plus`.
-   `dynamic_color`.
-   Native Flutter responsive layout APIs.

## Nemotron prompt --- Phase 0A: Audit

> You are the senior Flutter engineer auditing the existing Tawt
> repository. This task is strictly read-only. Do not edit files,
> install dependencies, run formatters that modify files, or execute
> destructive commands.
>
> ### Context
>
> Tawt is a Flutter/Dart productivity application using Riverpod 3.
> Existing features include focus, tasks, timer, and settings.
> Persistence currently uses SharedPreferences. Android integration
> includes Flutter local notifications and a Kotlin FlutterActivity
> entry point.
>
> The project has an existing feature-oriented architecture. Preserve it
> unless you identify a concrete, evidenced architectural problem.
>
> ### Audit tasks
>
> 1.  Map the actual repository structure and explain the responsibility
>     of relevant files.
> 2.  Trace the focus screen composition from entry point to timer
>     controls and task selection.
> 3.  Inspect the five known UI issues listed below. For each, identify
>     the exact code path and likely root cause. If code inspection
>     cannot prove the cause, mark it as requiring runtime verification.
> 4.  Inspect task input state updates, provider subscriptions, list
>     construction, and persistence frequency.
> 5.  Inspect timer calculations, pause/resume, lifecycle handling, cold
>     restoration, process-death behavior, and completion idempotency.
> 6.  Inspect notification initialization and Android
>     notification/permission configuration.
> 7.  Inspect responsive layout behavior and identify the current
>     width/orientation decision points.
> 8.  Inspect existing animation conventions and identify any repeated
>     or inconsistent patterns.
> 9.  Inspect tests and identify missing tests for critical behavior.
>
> ### Known UI issues
>
> -   White status-bar icons on a white light-mode background.
> -   Dark strip along an edge in landscape light mode.
> -   Duplicate reset controls.
> -   Current-task selector has weak interactive affordance.
> -   Landscape remains vertically stacked instead of using two zones.
>
> ### Output
>
> Provide: - Architecture map. - Relevant file paths for each finding. -
> Findings ranked Critical / High / Medium / Low. - Confidence label:
> Confirmed / Likely / Needs runtime verification. - Root cause, user
> impact, recommended fix, regression risk, and verification method. - A
> list of files likely to be modified in later phases. - Existing tests
> and missing tests. - A concise list of questions that cannot be
> answered from repository inspection alone.
>
> Do not implement anything. Do not recommend a broad rewrite. Do not
> present old audit notes or assumptions as newly verified facts. Finish
> with the smallest safe implementation sequence.

## Nemotron prompt --- Phase 0B: Package and technology evaluation

> Act as a senior Flutter architect evaluating Tawt's long-term UI,
> animation, rendering, and responsive-layout stack. This is a read-only
> evaluation. Do not edit files or install packages.
>
> ### Current project constraints
>
> -   Flutter/Dart application.
> -   Riverpod 3 remains the state-management system.
> -   Android is a primary platform; Flutter Web is also in scope.
> -   Existing theme, typography, and feature architecture should be
>     preserved.
> -   We value responsiveness, maintainability, low unnecessary
>     dependency count, and graceful behavior on modest devices.
>
> ### Evaluate these candidates
>
> -   Native Flutter animation APIs.
> -   `animations`.
> -   `flutter_animate` versus `flutter_animate_plus`.
> -   Rive Flutter runtime.
> -   `CustomPainter` and Flutter ticker APIs.
> -   `FragmentProgram` / GLSL shaders.
> -   `flutter_svg`.
> -   `wakelock_plus`.
> -   `dynamic_color`.
> -   Native Flutter responsive APIs such as `LayoutBuilder`,
>     `MediaQuery`, `Flexible`, `Expanded`, and slivers.
>
> ### For every package
>
> Verify current package maintenance, latest stable version, license,
> minimum Flutter/Dart SDK, supported platforms, Android build
> requirements, transitive dependencies, and known limitations. Use the
> current repository's actual SDK constraints. Do not guess versions or
> compatibility.
>
> Compare every package with native Flutter functionality. Explain
> whether it is necessary, useful but optional, or redundant.
>
> ### Architecture proposal
>
> Propose minimal shared boundaries for: 1. Motion tokens and
> reduced-motion preferences. 2. Responsive breakpoints and layout
> composition. 3. Custom painters, shader assets, and reusable effects.
> 4. SVG, icon, and typography asset handling. 5. Future optional Rive
> and ambient environment rendering.
>
> The future ambient environment idea includes optional rain, falling
> leaves, snow, and fireflies. Consider particle rendering, shaders, and
> Rive as different tools rather than assuming one package should do
> everything.
>
> ### Required output
>
> -   A comparison table.
> -   Recommended stack with justification.
> -   Rejected or deferred candidates and why.
> -   Compatibility risks and platform limitations.
> -   Proposed architecture with only justified directories/files.
> -   Suggested adoption order.
> -   Exact dependency changes proposed, if any, but do not apply them.
>
> Do not install anything. Do not add a package merely because it is
> popular. End with explicit decisions that require product-owner
> approval.

## Mahin's testing in Phase 0

No implementation testing is required. Your job is to:

-   Confirm Nemotron actually inspected the current branch.
-   Check that the reported file paths exist.
-   Compare its findings with the visible app behavior.
-   Ensure it did not present guesses as confirmed causes.
-   Review whether its proposed package list is justified rather than
    simply comprehensive.
-   Save the audit report so it can be compared against later
    implementation.

If a runtime issue cannot be reproduced or explained from source, ask
Nemotron to state exactly what runtime observation is needed. Do not
approve speculative fixes.

## What to look for in Nemotron's output

**Good output:** - Exact files, classes, methods, and state paths. -
Clear distinction between source-confirmed and runtime-dependent
findings. - A small, ordered implementation sequence. - Package
compatibility based on the actual SDK and Android configuration. -
Explicit acknowledgement that Rive, particles, and shaders serve
different purposes.

**Red flags:** - Recommends replacing Riverpod or rewriting the
architecture without evidence. - Suggests installing many packages
before identifying a use case. - Claims a shader is required for rain or
leaves. - Claims a manifest permission guarantees the permission is
granted. - Proposes changing timer logic during UI work without a
separate correctness plan. - Gives generic Flutter advice without
connecting it to Tawt's actual files.

**Exit gate:** Audit accepted, package decisions recorded,
implementation scope approved.

------------------------------------------------------------------------

# Phase 1 --- UI correctness and responsive composition

## Summary

**Goal:** Fix the five known visible UI defects and establish an
intentional focus-screen composition across themes and available screen
sizes.

This phase should be primarily presentation-layer work. Do not mix it
with timer engine rewrites, persistence changes, or ambient effects.

### Work areas

1.  Correct status-bar icon brightness and system-bar color for light
    and dark themes.
2.  Identify and eliminate the landscape edge strip at its actual
    source.
3.  Clarify the separate reset operations: current timer reset and
    completed Pomodoro cycle-count reset are distinct actions. Preserve
    both semantics and avoid presenting confusing duplicate controls.
4.  Make the current-task selector visibly interactive and accessible.
5.  Design a true expanded/landscape two-zone layout.

### Layout direction

Use available constraints, not orientation alone, to choose composition.

Conceptual structure:

``` text
FocusScreen
├── CompactComposition
│   └── Vertical focus layout
└── ExpandedComposition
    ├── TimerZone
    └── TaskAndControlsZone
```

The expanded composition should have a deliberate hierarchy and safe
spacing. It must not simply rotate or compress the portrait layout.
Define behavior for narrow landscape windows and large portrait windows
based on available space.

## Nemotron prompt --- Phase 1

> Implement Phase 1 of Tawt: UI correctness and responsive focus-screen
> composition.
>
> ### First: inspect and plan
>
> Reinspect the current branch and use the accepted Phase 0 audit as
> guidance, not as a substitute for reading the current code.
>
> Before editing, provide: - Exact files you intend to change. - The
> root cause for each issue. - A short implementation plan. - Any
> uncertainty or scope expansion needed.
>
> Wait for approval if the required files or scope differ materially
> from the approved plan.
>
> ### Scope
>
> Fix these five issues:
>
> 1.  Light-mode status-bar icons are white against a white background.
> 2.  A dark strip appears along an edge in landscape light mode.
> 3.  Duplicate reset controls exist in the cycles indicator and beside
>     the play control.
> 4.  The current-task entry point does not look interactive enough.
> 5.  Landscape uses a vertically stacked portrait-style layout rather
>     than a two-zone composition.
>
> ### Requirements
>
> -   Preserve the existing theme architecture.
> -   System-bar appearance must update correctly when the theme changes
>     at runtime.
> -   Inspect edge-to-edge behavior, system-bar color, root backgrounds,
>     safe areas, and orientation-specific constraints before changing
>     anything.
> -   Preserve the distinct current-timer reset and cycle-count reset
>     operations. Do not remove either operation to satisfy a superficial
>     one-icon rule; give each a clear label/tooltip and appropriate
>     confirmation where destructive.
> -   Give the task selector clear affordance, hit area, focus/hover
>     feedback where supported, and appropriate semantics.
> -   Use constraint-driven responsive composition. Do not rely solely
>     on `OrientationBuilder` or a fixed orientation flag.
> -   Preserve the existing timer behavior and provider architecture.
> -   Do not add dependencies.
> -   Do not introduce decorative animation as part of this phase.
> -   Do not modify unrelated task, persistence, or notification logic.
>
> ### Landscape acceptance criteria
>
> -   Timer and task/control areas form a deliberate two-zone
>     composition when sufficient width is available.
> -   No content is clipped or pushed into system gesture areas.
> -   The layout remains usable in narrow landscape windows.
> -   Portrait remains visually coherent.
> -   Text scaling and safe-area insets do not break the composition.
>
> ### Verification
>
> Run formatting on changed Dart files, `flutter analyze`, and relevant
> tests. Report results accurately.
>
> At completion, provide changed files, explanation of each fix,
> screenshots or a reproducible description if screenshots are
> unavailable, tests run, manual checks still required, and known
> limitations.
>
> Do not claim that Android system bars or landscape behavior are
> verified on a real device unless they were actually tested there.

## Mahin's testing in Phase 1

Test on an Android device if available. Emulator is useful, but system
bars and gesture insets should ultimately be checked on a real device.

  -----------------------------------------------------------------------
  Test                    What to do              What to look for
  ----------------------- ----------------------- -----------------------
  Light theme system bars Switch to light theme   Dark status icons
                                                  readable against light
                                                  background

  Dark theme system bars  Switch to dark theme    Light status icons
                                                  readable against dark
                                                  background

  Runtime theme switch    Switch themes without   System bars update
                          restarting              immediately and
                                                  correctly

  Landscape background    Rotate to landscape in  No dark strip on any
                          light theme             edge

  Landscape dark theme    Rotate in dark theme    No mismatched
                                                  background strip

  Reset control           Inspect cycles area and One unambiguous reset
                          play controls           action

  Reset behavior          Start/pause a session   Timer resets as
                          and use reset           intended; cycle count
                                                  behavior is clear

  Task selector           Tap the current-task    It looks and behaves
                          control                 like a control

  Expanded layout         Rotate to landscape     Timer and task/control
                                                  areas are side by side

  Insets                  Check gesture           No controls overlap
                          navigation and status   system areas
                          bar                     

  Window resizing         If web/desktop is       Layout changes based on
                          available, resize width space and remains
                                                  usable
  -----------------------------------------------------------------------

Also check small screens, large text scaling, keyboard appearance, and
whether opening the task selector feels natural.

## What to look for in Nemotron's output

-   It should explain the actual cause of the system-bar issue, not just
    set a hardcoded icon brightness.
-   Theme changes must update system UI, not only app widgets.
-   The edge strip fix should identify which surface or system area was
    mismatched.
-   The reset action should not be duplicated elsewhere.
-   The task selector should have semantics and a reasonable touch
    target, not merely a decorative arrow.
-   Landscape should be a real alternate composition with a clear layout
    threshold.
-   No timer engine or persistence files should change unless the audit
    proves they are directly required and you approve it.

**Exit gate:** All five issues pass manual verification in both themes
and relevant layouts; no regression to core focus controls.

------------------------------------------------------------------------

# Phase 1B --- Focus experience, Tasks page, and task management UX

## Summary

**Goal:** Complete the responsive Focus experience and build the agreed
user-facing task-management workflow before changing the deeper task
timing model. This phase establishes navigation and interaction
contracts; it must not invent new task business rules.

### Scope and order

1. **Landscape Focus redesign:** Treat landscape as a designed
   composition, not a portrait screen stretched sideways. Make the
   timer the visual hero; place the current task close to/above the
   timer hierarchy; use a vertical Play/Pause/Skip control rail where
   space supports it; give the task area a deliberate position; adapt
   the mode selector to available width. Do not add a circular progress
   ring. A subtle low-contrast hairline progress indicator is acceptable
   only if its accuracy is tied to the actual timer state.
2. **Responsive and overflow correctness:** Fix the observed 47 px
   landscape task-panel overflow. Investigate the black strip in
   landscape light mode at its actual source. Verify light/dark, compact/
   expanded widths, safe areas, gesture insets, and text scaling.
3. **Keyboard stability:** Fix task/settings text-field keyboard-open
   jitter by correcting resize/inset/layout behavior. Do not disguise
   layout instability with extra animation. Input must remain stable as
   the Android keyboard enters and exits.
4. **Full-screen navigation:** Implement mobile Tasks and Settings as
   full-screen routes/pages. Preserve the timer while navigating.
   Support visible back, Android back gesture/button, and accessibility
   back. Tapping the current-task display opens Tasks.
5. **Task list and editor:** Implement Active/Completed tabs, inline
   quick-add, dedicated edit page/surface, three-dot Edit/Delete menu,
   distinct completion action, and top-to-bottom drag reordering. The
   first Active task is the current task; do not add separate selection
   state or tap-to-select behavior.
6. **Undo and completed management:** Completed tasks persist in the
   Completed tab until deleted. Provide confirmed Delete all. Completion
   offers a temporary Undo. Deletion follows the locked single-level
   latest-deletion-only 5-second snackbar behavior.
7. **Manual reorder interruption:** If drag reorder changes the current
   task while Pomodoro is running, preserve the interrupted task's
   timing, promote the new first task, and pause Pomodoro. The new task
   does not start until the user presses Play. No pause if the first task
   did not change.

### Nemotron prompt --- Phase 1B

> Implement Phase 1B of Tawt: responsive Focus experience and the agreed
> Tasks/Settings navigation and task-management UX.
>
> **Read the `Current project status and locked product decisions`
> section in `phases.md` first. Those decisions are product requirements,
> not suggestions.** Reinspect the current branch and screenshots; do
> not assume old audit findings remain true.
>
> **Plan first:** report exact files, route/state impact, layout plan,
> task-list interaction model, risks, and tests. Stop for approval if
> implementation requires changing timer/task domain semantics, adding
> dependencies, migrating persisted data, or expanding scope.
>
> **Focus and responsive UI:**
> - Create a deliberate landscape composition with timer as the visual
>   hero, current task integrated into its hierarchy, and a vertical
>   control rail where constraints allow. Adapt rather than merely
>   rotate the portrait layout. Keep the mobile portrait experience
>   coherent.
> - Do not add a circular progress ring. If a hairline progress cue is
>   used, it must be driven by accurate elapsed/remaining state, not an
>   approximate animation.
> - Fix the confirmed landscape task-panel overflow and investigate the
>   landscape light-mode black strip from root cause. Do not hide it with
>   arbitrary padding or a black overlay.
> - Fix keyboard-open/close jitter using correct Flutter view insets and
>   resize behavior. Do not add motion to mask the problem.
> - Preserve distinct timer reset and cycle-count reset semantics.
>
> **Navigation and tasks:**
> - Mobile Tasks and Settings are full-screen pages/routes, not bottom
>   sheets/dialogs. Provide visible back navigation and support platform
>   back gesture/button and accessibility. Navigation must not reset the
>   timer. Use appropriate desktop/web presentation without forcing
>   mobile UI patterns onto larger screens.
> - Focus current-task display opens Tasks. First item in Active is the
>   current task; list order is the only current-task source of truth.
>   Do not add row-tap selection.
> - Implement Active and Completed tabs; completed tasks remain until
>   deleted; Delete all requires confirmation.
> - Implement inline quick-add with minimal fields and a sensible
>   default duration; tapping a task opens a dedicated editor. Include
>   task name and allocated duration. Keep completion distinct from edit.
> - Add a three-dot Edit/Delete menu per task. Support drag-and-drop
>   priority ordering; do not add up/down buttons.
> - Completion removes from Active and provides a temporary Undo that
>   restores prior status and queue position. Do not invent timeout or
>   shared-snackbar semantics for completion Undo; report the unresolved
>   design point if implementation requires it.
> - Deleting current task pauses Pomodoro, promotes next task, and shows
>   Undo. Undo restores exact position, prior current-task state,
>   remaining countdown, and accumulated focus time; Pomodoro remains
>   paused. Deleting a non-current task does not pause Pomodoro.
> - Deletion Undo is one-level only: a single snackbar, latest deletion
>   only, 5-second timeout. A later deletion replaces the earlier undo
>   opportunity and resets the timeout. No stacked snackbars or undo
>   history. Style it in Tawt's monochrome language.
> - If reorder changes the first task while focus is running, preserve
>   old task timing, make the new first task current, and pause Pomodoro.
>   Do not start the new task until Play is pressed. If the first task
>   does not change, do not pause.
>
> **Constraints:** preserve Riverpod 3 and existing architecture; no new
> dependencies; do not implement the task timing modes in this phase; do
> not rewrite timer engine/persistence; do not fabricate unresolved
> product choices; do not silently change data formats. Separate UI
> state from durable task domain state where appropriate, but propose
> any domain changes before implementing them.
>
> **Tests and report:** add widget/navigation tests for back behavior and
> timer preservation; task list ordering/current-task behavior; edit vs
> complete; deletion and Undo; current-task deletion pause/restore;
> non-current deletion without pause; latest-only replacement and 5s
> timeout (use a controllable clock); reorder interruption; and layout
> overflow. Test keyboard transitions, both themes, portrait/landscape,
> text scaling, and narrow/expanded constraints. Report changed files,
> tests, screenshots, unresolved decisions, and real-device checks still
> required.

## Mahin's testing in Phase 1B

- Navigate Focus → Tasks → back using visible back, Android gesture, and
  system button; confirm the Pomodoro state is unchanged.
- Open Settings, edit a field with keyboard open/close, and check for
  jumping, clipping, focus loss, or delayed text.
- Check Focus in portrait and landscape, light and dark. Verify timer
  hierarchy, vertical controls where intended, mode selector, safe
  areas, and no overflow.
- Add, edit, reorder, complete, and delete tasks. Confirm first Active
  item is always current and there is no separate selection state.
- Delete current task while running; confirm pause, promotion, and Undo
  restoring exact order/timing without resuming.
- Delete a non-current task while running; confirm Pomodoro continues.
- Delete C then D quickly; confirm only D is undoable. Confirm a new
  deletion resets the 5-second window.
- Drag a different task to the top during focus; confirm interruption
  and deferred start until Play. Drag without changing the first item;
  confirm no pause.
- Confirm completed tasks remain in Completed and Delete all asks for
  confirmation.

**Exit gate:** responsive layouts have no known overflow; navigation
works without timer loss; the agreed task workflows pass automated and
manual checks; no unapproved task timing semantics were introduced.

------------------------------------------------------------------------

# Phase 1C --- Task timing modes and focus-time accounting

## Summary

**Goal:** Implement the agreed global Timer/Stopwatch and Auto/Manual
advancement behavior, with accurate per-task focus accounting. This is
a domain and persistence phase, not a visual redesign.

### Required behavior

Implement the complete `Locked global task-timing behavior` section
above. In particular, distinguish estimated allocation, remaining
countdown, accumulated actual focus time, and overtime. Task time runs
only while Pomodoro is actively in a focus session. Breaks and paused
Pomodoro sessions stop task time.

### Nemotron prompt --- Phase 1C

> Implement Phase 1C of Tawt: global task timing modes, advancement
> behavior, and durable task focus-time accounting. Read all locked
> task timing and navigation decisions in `phases.md` first.
>
> **Plan before editing.** Trace current task models, repositories,
> notifier/provider flows, timer engine, persistence format, and every
> event that starts/pauses/resumes/completes/interrupts a task. Propose
> the smallest domain model and exact files. Identify data migration
> requirements and tests. Stop for approval before any destructive or
> incompatible migration, dependency addition, or broad rewrite.
>
> **Implement:**
> 1. Global task timer mode (Timer/Stopwatch) and advancement mode
>    (Auto/Manual), with Auto + Stopwatch unavailable and explained in
>    Settings. Keep settings global, not per-task.
> 2. Timer task mode: preserve allocated estimate, remaining countdown,
>    actual focused elapsed time, and overtime as distinct concepts.
>    Manual mode stays current at zero and counts overtime only during
>    active Pomodoro focus. Auto mode completes and advances at zero.
> 3. Stopwatch task mode: accumulate actual focused time until manual
>    completion. It is only selectable with Manual advancement.
> 4. Couple task timing to Pomodoro focus state only. No separate task
>    pause control. Never accrue during breaks or paused sessions.
> 5. Manual completion advances immediately. Start next task timing
>    immediately only if Pomodoro focus is running; otherwise wait until
>    focus resumes. Auto expiry advances without pausing Pomodoro. Empty
>    queue leaves Pomodoro running and Focus task area empty.
> 6. Early manual completion records actual elapsed focus only, not the
>    unused allocation. Editing estimate preserves actual elapsed;
>    recompute remaining or overtime according to the locked examples.
> 7. Preserve each task's remaining/elapsed state across switching,
>    reorder interruption, app lifecycle, and process restart.
> 8. Make completion/advancement idempotent so duplicate timer events
>    cannot complete or advance multiple tasks.
>
> **Reliability constraints:** use timestamp-based accounting and an
> injected/fake clock for tests. Do not count UI ticks. Define durable
> persistence/flush points so progress survives expected interruptions
> without writing excessively. Preserve backward compatibility with
> existing task data. Do not derive focus time from created-at or
> modified-at timestamps. No background service unless separately
> justified and approved.
>
> **Required tests:** Auto+Timer expiry and immediate advance; Manual+
> Timer expiry/overtime and no auto-completion; Manual+Stopwatch; no
> accumulation during breaks/paused states; pause/resume boundaries;
> early completion actual-time recording; allocation edit examples;
> interrupted task restore; switching away/back; process restart; empty
> queue; manual completion while focus running/paused/in break; duplicate
> expiry/completion events; migration from existing stored tasks. Use a
> fake clock.
>
> Report state model, invariants, migration strategy, exact changed files,
> tests, and any edge case needing product-owner decision. Do not make
> unapproved decisions about zero durations, limits, or notification
> wording.

## Mahin's testing in Phase 1C

Use test configuration or a dedicated debug-only short duration; do not
change production defaults merely for testing. Verify all four settings
combinations, including the disabled Stopwatch explanation in Auto.
Run a task across multiple Pomodoro focus sessions with a break between
them; confirm task time pauses during break and resumes on Play. Test
manual overtime, early completion, changing estimates, reorder
interruption, process restart, and empty queue. Compare displayed
actual focus time with a controlled test timeline.

**Exit gate:** task timing follows the approved state machine, all
accounting tests pass with a fake clock, persisted data survives tested
interruptions, and no task time accrues outside active Pomodoro focus.

------------------------------------------------------------------------

# Phase 2 --- Shared UI foundations and approved technology stack

## Summary

**Goal:** Establish conventions that future UI work can build on:
motion, responsive layout, assets, and rendering boundaries.

This is where package decisions from Phase 0B become actual changes. Do
not install every candidate. Adopt only the approved packages.

### Intended outcomes

-   Central motion tokens for durations, curves, and standard
    transitions.
-   Reduced-motion behavior.
-   Consistent responsive breakpoints and composition conventions.
-   A clear asset strategy for icons, fonts, SVG, and future Rive files.
-   A rendering boundary for future CustomPainter and shader effects.
-   No premature ambient-effect engine yet.

### Possible structure

Use this only if the accepted audit confirms the boundaries are useful:

``` text
lib/
  core/
    animation/
      motion_tokens.dart
      motion_preferences.dart
    layout/
      breakpoints.dart
    rendering/
      painters/
      shaders/
  features/
```

Do not create empty folders or generic managers without an actual
consumer.

## Nemotron prompt --- Phase 2

> Implement Phase 2 of Tawt: shared UI foundations.
>
> ### Preconditions
>
> The Phase 0 package evaluation and Phase 1 UI work have been reviewed
> and accepted. Use the approved dependency decisions only.
>
> ### First: plan
>
> Inspect current theme, layout, animation, asset, and dependency
> structures. List the exact files to add or modify and explain why each
> is needed. Do not create empty scaffolding.
>
> ### Scope
>
> 1.  Establish a small shared motion vocabulary for durations, curves,
>     and standard transition behavior.
> 2.  Establish reduced-motion handling using appropriate
>     platform/accessibility information.
> 3.  Establish responsive layout conventions and shared breakpoints
>     only where multiple features need them.
> 4.  Document or implement the asset conventions for fonts, icons, SVG,
>     and future Rive assets.
> 5.  Establish a minimal rendering boundary for future CustomPainter
>     and shader work without implementing ambient effects.
> 6.  Apply the shared conventions to a small number of representative
>     components only if doing so proves the design works.
>
> ### Constraints
>
> -   Preserve Riverpod 3.
> -   Do not add packages beyond the approved list.
> -   Prefer Flutter SDK capabilities.
> -   Avoid a global animation framework that hides ordinary Flutter
>     APIs.
> -   Do not centralize every one-off animation.
> -   Do not create speculative plugin wrappers or generic effect
>     registries.
> -   Do not change timer behavior.
> -   Keep the system testable and straightforward for a Flutter
>     developer to maintain.
>
> ### Required output
>
> -   Architecture and file changes.
> -   Explanation of the public APIs and intended usage.
> -   Tests for motion preferences and any responsive helpers.
> -   A small usage example from a real Tawt component.
> -   Dependency changes and why they were necessary.
> -   `flutter analyze` and test results.
> -   Any limitations or decisions deferred.
>
> Stop and ask if the implementation requires an unapproved package or
> broader architectural change.

## Mahin's testing in Phase 2

-   Check that existing screens still look the same unless intentionally
    migrated.
-   Toggle reduced motion at the OS level, if supported, and verify that
    nonessential movement is reduced.
-   Check that the new tokens are actually used by components rather
    than existing only as unused constants.
-   Confirm responsive breakpoints work at widths around their
    thresholds.
-   Verify fonts and SVG assets render correctly on Android and web if
    web is in scope.
-   Check that no new package causes build or startup regressions.

## What to look for in Nemotron's output

Good: - Small number of useful shared APIs. - Clear examples of how a
feature consumes them. - No large abstraction over Flutter's native
animation system. - Reduced-motion behavior has a real implementation
and test. - Package list matches approved decisions.

Red flags: - A universal animation controller or effect engine before
there are enough use cases. - An abstract responsive framework that
merely wraps `LayoutBuilder`. - Installing Rive and shader-related
packages when Flutter already supplies the relevant APIs. - A large
directory tree full of empty files. - Migrating every widget just to
prove the new system exists.

**Exit gate:** Shared conventions are implemented, tested, documented by
usage, and do not add unnecessary complexity.

------------------------------------------------------------------------

# Phase 3 --- Interaction responsiveness and performance

## Summary

**Goal:** Make typing, tapping, opening panels, and navigating feel
immediate.

This phase focuses on perceived responsiveness and measured rendering
performance. It must not become a broad visual redesign.

### Priority areas from the earlier audit

Revalidate these against the current code:

-   Task draft input updates global Riverpod state on each keystroke.
-   The whole task panel may subscribe to a broad task state object.
-   Task lists may be eagerly constructed.
-   Focus-time changes may trigger persistence every second.
-   Layout structures may perform avoidable intrinsic measurement.
-   Modal transitions may use inconsistent defaults.

### Measurement principle

Do not accept "it feels faster" as the only evidence. Establish a
repeatable baseline and compare after the change.

Reference frame budgets:

-   60 Hz: about 16.67 ms per frame.
-   90 Hz: about 11.11 ms per frame.
-   120 Hz: about 8.33 ms per frame.

## Nemotron prompt --- Phase 3

> Implement Phase 3 of Tawt: interaction responsiveness and performance
> improvements.
>
> ### Preconditions
>
> Phase 1 and Phase 2 are accepted. The current code and performance
> baseline must be inspected again.
>
> ### First: baseline and plan
>
> Identify the most relevant interaction paths and their current
> rebuild/state/layout behavior. Do not claim measured latency unless
> actual profiling data exists.
>
> Provide: - Suspected bottlenecks with code references. - Confirmed
> bottlenecks with evidence. - A proposed measurement method. - Exact
> files to change. - Expected behavior before and after.
>
> ### Scope
>
> Prioritize: 1. Keep transient text-field drafts local to the widget
> when global state is not needed on each keystroke. 2. Narrow Riverpod
> subscriptions so unrelated parts of the task panel do not rebuild
> unnecessarily. 3. Use lazy list construction where appropriate. 4.
> Separate task-row rendering from parent-level state where it provides
> a real benefit. 5. Review persistence frequency and avoid unnecessary
> writes, without risking loss of meaningful progress. 6. Inspect layout
> and paint costs; change IntrinsicHeight, clipping, opacity, shadows,
> or other patterns only when justified. 7. Ensure controls provide
> prompt visual feedback.
>
> ### Constraints
>
> -   Preserve visible behavior and accessibility.
> -   Do not introduce a new state-management package.
> -   Do not add micro-optimizations without evidence.
> -   Do not change timer accuracy or completion semantics.
> -   If changing persistence cadence, define when pending data is
>     flushed and how interruptions are handled. Coordinate with the
>     timer reliability work rather than making an unsafe partial
>     change.
> -   Do not claim a measured speedup without comparable profile-mode
>     measurements.
>
> ### Verification
>
> Add or update tests for state behavior. Run analyzer and relevant
> tests. If DevTools profiling is unavailable, state that clearly and
> provide a reproducible profiling procedure for the developer.
>
> Report the diff, rebuild scope before/after where measurable,
> persistence behavior, test results, and any remaining performance
> hypotheses.

## Mahin's testing in Phase 3

1.  Open task entry and type quickly. Look for dropped characters,
    cursor jumps, delayed text, keyboard flicker, or focus loss.
2.  Add, edit, complete, and delete several tasks.
3.  Scroll a longer task list. Look for hitching or delayed taps.
4.  Open and close task selection repeatedly.
5.  Tap timer controls while an animation or task list is updating.
6.  Run a focus session and check that progress is not lost after
    expected lifecycle interruptions.
7.  If possible, record a profile-mode DevTools session and compare
    UI/raster frame charts.

## What to look for in Nemotron's output

-   It distinguishes input latency from frame rendering jank.
-   It can explain exactly which provider subscriptions caused rebuilds.
-   It does not remove useful state updates just to reduce rebuild
    counts.
-   It does not trade persistence reliability for fewer writes.
-   It does not claim a performance improvement without measurements.
-   It reports whether the issue is on the UI thread, raster thread,
    storage path, or unknown.

**Exit gate:** Interactions remain correct, input is responsive, tests
pass, and performance claims are backed by evidence or explicitly
labelled as unmeasured.

------------------------------------------------------------------------

# Phase 4 --- Timer and persistence reliability

## Summary

**Goal:** Make timer state and focus progress reliable across app
lifecycle changes, process termination, and repeated completion events.

This phase is intentionally separate from UI work because timer
correctness is central to Tawt.

### Areas to resolve

-   Cold restoration of a session that expired while the process was
    dead.
-   Distinguishing paused, running, interrupted, and expired sessions.
-   Idempotent completion so the same session cannot be completed twice.
-   Timestamp-based remaining-time calculation.
-   Lifecycle reconciliation on resume.
-   Safe persistence batching and flush behavior.
-   Tests using injected clocks rather than waiting for real time.

## Nemotron prompt --- Phase 4

> Implement Phase 4 of Tawt: timer and persistence reliability.
>
> ### Preconditions
>
> Review the accepted Phase 0 audit and current timer implementation. Do
> not assume the old findings are still present.
>
> ### Critical principle
>
> Timer correctness must be based on timestamps and persisted state, not
> on the number of UI frames or timer ticks that occurred while the app
> was active.
>
> ### Scope
>
> 1.  Model and test the distinction between running, paused, expired,
>     and interrupted/restored sessions as appropriate to the current
>     product behavior.
> 2.  Ensure a session that expires while the process is terminated is
>     restored as expired/completed according to the intended semantics,
>     not silently reset to a full duration.
> 3.  Make completion handling idempotent.
> 4.  Ensure pause/resume and lifecycle reconciliation use a consistent
>     time source.
> 5.  Review remaining-seconds rounding behavior and boundary
>     conditions.
> 6.  If persistence batching is required, define safe flush points and
>     interruption behavior.
> 7.  Preserve dependency injection for clock and timer scheduling where
>     it exists.
>
> ### Constraints
>
> -   Do not make UI rendering the source of truth for elapsed time.
> -   Do not introduce a background service unless the product
>     requirement and platform constraints justify it.
> -   Do not change session semantics silently. Ask for clarification if
>     the intended behavior is ambiguous.
> -   Do not perform destructive data migrations.
> -   If persisted data format must change, propose a
>     backward-compatible migration and tests before implementing it.
>
> ### Required tests
>
> Use a fake/injected clock to test: - Start then pause. - Start then
> resume. - Expiration while app remains active. - Expiration while
> process is unavailable. - Restore before expiration. - Restore after
> expiration. - Duplicate completion events. - Clock boundary and
> rounding cases. - Persistence interruption and flush behavior.
>
> Provide state-transition reasoning, changed files, tests, migration
> implications, and unresolved product decisions.

## Mahin's testing in Phase 4

-   Start a short test session and pause/resume it repeatedly.
-   Background the app and return.
-   Force-stop/relaunch during a running session, then inspect
    restoration.
-   Repeat with a session that should have expired while the app was
    closed.
-   Confirm task focus progress is not duplicated.
-   Confirm completion sound/notification does not fire multiple times.
-   Check that a manually paused session does not unexpectedly continue.

Use short test durations only in a test configuration or settings; do
not change production defaults solely for testing.

## What to look for in Nemotron's output

-   Explicit state-transition model.
-   Tests based on a fake clock.
-   Idempotent completion behavior.
-   Backward-compatible persistence handling.
-   No frame-driven timer logic.
-   No claim that process-death behavior was verified merely by unit
    tests.

**Exit gate:** Domain tests cover lifecycle and restoration cases;
manual Android tests confirm the expected user-facing behavior.

------------------------------------------------------------------------

# Phase 5 --- Native Android experience

## Summary

**Goal:** Make Android system integration deliberate and dependable.

This includes notifications, permission flows, system UI behavior,
lifecycle boundaries, and optional keep-screen-awake functionality.

### Areas

-   Notification permission handling across Android versions.
-   Notification channels and user-visible settings.
-   Exact alarm capability, only if exact scheduling is truly required.
-   Completion notification reliability.
-   Ongoing notification/progress capability, if product requirements
    justify it.
-   App lifecycle and process restoration.
-   Optional keep-screen-awake setting.
-   Flutter/Kotlin boundary and platform-channel contracts if native
    APIs are needed.

Do not equate a scheduled completion notification with a continuously
updated notification. They are separate behaviors with different OS
constraints.

## Nemotron prompt --- Phase 5

> Implement Phase 5 of Tawt: native Android integration.
>
> ### Preconditions
>
> Timer behavior and persistence semantics have been accepted. Inspect
> the current Android manifest, Gradle files, Kotlin entry point,
> notification service, and Flutter lifecycle handling.
>
> ### First: requirements and platform audit
>
> For each proposed Android capability, identify: - User-visible
> requirement. - Relevant Android API and OS-version differences. -
> Permission or special-access requirement. - Whether an existing
> Flutter plugin already supports it. - Whether Kotlin/platform-channel
> code is genuinely necessary. - Failure and denial behavior.
>
> Do not assume permissions are granted because they are declared in the
> manifest.
>
> ### Scope
>
> Based on approved requirements: 1. Make notification permission
> handling explicit and user-friendly. 2. Verify notification channel
> behavior. 3. Implement exact-alarm capability checks only if exact
> scheduling is a confirmed requirement. 4. Evaluate and, if approved,
> implement ongoing timer notification/progress behavior with realistic
> Android limitations. 5. Ensure lifecycle transitions do not corrupt
> timer state. 6. Evaluate an optional keep-screen-awake setting for
> active focus sessions. 7. Keep platform-channel interfaces narrow,
> typed, documented, and testable if native code is required.
>
> ### Constraints
>
> -   Do not request permissions without explaining the feature benefit
>     to the user.
> -   Do not add broad background services without a product
>     requirement.
> -   Do not bypass Android battery or permission controls.
> -   Do not assume notification updates can occur indefinitely or at
>     arbitrary frequency.
> -   Do not add packages without checking compatibility and approval.
> -   Preserve web behavior and isolate Android-specific code.
>
> ### Verification
>
> Provide a matrix of Android versions and permission states tested or
> requiring manual testing. Report exact devices/emulators, OS versions,
> and outcomes. Distinguish emulator evidence from real-device evidence.

## Mahin's testing in Phase 5

Test on a real Android device where possible:

-   Fresh install with notification permission not yet granted.
-   Permission granted.
-   Permission denied.
-   Permission later revoked in system settings.
-   Focus session completion while app is foregrounded.
-   Completion while app is backgrounded.
-   Device locked during a session.
-   App force-stopped and relaunched.
-   Battery saver or relevant system restrictions enabled.
-   Keep-screen-awake enabled and disabled.

For ongoing notifications, check whether information is accurate and
useful, not merely whether a notification appears. Verify behavior on
the Android versions Tawt intends to support.

## What to look for in Nemotron's output

-   Permission checks and denial paths are explicit.
-   Exact alarms are not treated as universally available.
-   Native code is added only for a justified capability.
-   Android-specific behavior is isolated from web.
-   Notification frequency respects platform constraints and battery
    impact.
-   The report clearly identifies OS-version limitations.

**Exit gate:** Required native behaviors work under granted and denied
permission states on target Android versions, with documented
limitations.

------------------------------------------------------------------------

# Phase 6 --- Tawt Atmospheres: particles, shaders, and Rive

## Summary

**Goal:** Introduce optional ambient environments without compromising
Tawt's minimal interface, performance, or battery life.

This is an exploratory feature phase. It should happen only after core
interaction and timer reliability are stable.

### Rendering responsibilities

  -----------------------------------------------------------------------
  Technology              Use it for              Avoid using it for
  ----------------------- ----------------------- -----------------------
  CustomPainter /         Rain, snow, leaves,     Complex authored
  particle simulation     fireflies               interactive
                                                  illustrations

  FragmentProgram / GLSL  Procedural pixel        Every moving object by
                          effects, distortion,    default
                          lighting, gradients     

  Rive                    Authored vector scenes  Simple buttons or
                          and state-driven        ordinary panel
                          interactive animations  transitions

  Native Flutter          UI transitions and      Replacing a dedicated
  animation APIs          simple motion           renderer when it is
                                                  genuinely needed
  -----------------------------------------------------------------------

### Initial scope

Start with one small prototype, not a complete effects catalogue.

Recommended first prototype: **gentle falling leaves** or **light
rain**.

The prototype should prove: - Rendering is isolated from interactive
UI. - Particle count is bounded. - Motion pauses when the app is
backgrounded or the screen is not visible. - The user can disable the
effect. - Intensity can be controlled. - The timer and controls remain
responsive. - The effect does not obscure text or controls.

Only after that prototype is measured should additional environments be
considered.

## Nemotron prompt --- Phase 6A: Ambient renderer design

> Design the technical architecture for Tawt's optional ambient
> environment system. This is a design and prototype-planning task; do
> not build a complete feature catalogue.
>
> ### Product concept
>
> Tawt may offer optional, subtle focus environments such as rain,
> falling autumn leaves, snow, and fireflies. They are visual
> customizations, not productivity logic.
>
> ### Evaluate rendering choices
>
> -   CustomPainter and a bounded particle simulation.
> -   Flutter FragmentProgram shaders.
> -   Rive for authored interactive scenes.
>
> Explain the appropriate use cases and trade-offs. Do not force all
> effects through one technology.
>
> ### Architecture requirements
>
> Propose a minimal subsystem that: - Is independent of timer business
> logic. - Has a clear enable/disable state. - Supports a selected
> environment and bounded intensity. - Pauses when not visible or when
> the app is backgrounded. - Respects reduced-motion preferences. - Has
> performance safeguards and graceful fallback. - Keeps rendering work
> separate from controls and text.
>
> Include resource lifecycle, ticker management, shader loading/caching,
> particle allocation strategy, and error/fallback behavior where
> relevant.
>
> ### Constraints
>
> -   Do not install a particle package unless you demonstrate a clear
>     benefit over a small native implementation.
> -   Do not add Rive solely to render particles.
> -   Do not use a shader merely because it is more technically
>     impressive.
> -   Do not create a generic plugin framework or an overbuilt effect
>     registry.
> -   Do not make ambient rendering a dependency of the focus timer.
> -   Do not enable effects by default.
>
> ### Output
>
> Provide an architecture diagram, a first-prototype recommendation,
> estimated complexity, platform considerations, test strategy, and
> exact files/packages proposed. Wait for approval before
> implementation.

## Nemotron prompt --- Phase 6B: First ambient prototype

> Implement one approved Tawt ambient-effect prototype only.
>
> ### Preconditions
>
> The Phase 6A architecture has been reviewed and approved. The chosen
> first effect and renderer are explicitly specified by the product
> owner.
>
> ### Requirements
>
> -   Implement only the selected effect.
> -   Keep it optional and disabled by default.
> -   Bound particle count or rendering complexity.
> -   Reuse objects and avoid unnecessary per-frame allocations.
> -   Isolate the renderer from the timer and interactive controls.
> -   Pause rendering when not visible or when the app is backgrounded.
> -   Respect reduced-motion behavior.
> -   Ensure text and controls remain readable.
> -   Provide a simple intensity setting only if it can be implemented
>     cleanly.
> -   Include a graceful no-effect fallback.
>
> ### Verification
>
> Add tests for settings and lifecycle/state behavior where practical.
> Provide a manual profiling procedure. Do not claim battery or
> frame-rate improvements without measurements.
>
> Report the implementation, limitations, profiling evidence, and
> whether the prototype is ready for more environments.

## Mahin's testing in Phase 6

-   Toggle the effect on and off repeatedly.
-   Switch intensity settings.
-   Open task panels and interact with timer controls while the effect
    is running.
-   Background and resume the app.
-   Navigate away from and back to the focus screen.
-   Enable reduced motion and confirm behavior changes appropriately.
-   Check text readability and contrast.
-   Profile on a modest Android device if possible.
-   Compare the app with the effect disabled and enabled.
-   Leave a focus session running for a longer period and watch for
    heat, battery drain, or degraded responsiveness.

For Rive: - Confirm assets load correctly. - Confirm state-machine
inputs respond to the intended application state. - Confirm animation
stops or pauses when no longer visible. - Keep Rive content optional and
avoid embedding essential app behavior in an animation asset.

For shaders: - Confirm shader compilation/loading failures have a
fallback. - Test on actual target devices. - Confirm shader
instances/programs are reused appropriately. - Avoid full-screen effects
unless the visual benefit justifies the cost.

## What to look for in Nemotron's output

-   The renderer choice matches the effect.
-   The environment is a separate subsystem.
-   Timer logic remains untouched.
-   Particle counts and resource use are bounded.
-   Lifecycle pause/resume is addressed.
-   Shader caching and fallback are considered.
-   The agent does not claim all devices support identical shader
    behavior.
-   The result is subtle and does not undermine Tawt's focus-first
    design.

**Exit gate:** One ambient prototype is optional, measurable,
lifecycle-aware, and does not degrade core interactions. Additional
effects require separate approval.

------------------------------------------------------------------------

# Phase 7 --- Final polish and release readiness

## Summary

**Goal:** Consolidate the work, remove regressions, verify accessibility
and cross-platform behavior, and prepare a release candidate.

### Areas

-   Visual consistency across screens.
-   Typography, spacing, contrast, and touch targets.
-   Keyboard, focus, and semantics behavior.
-   Reduced-motion and accessibility.
-   Responsive layouts across representative sizes.
-   Performance and memory.
-   Timer and persistence regression suite.
-   Android permissions and notifications.
-   Web-specific behavior and fallback.
-   Dependency and license review.
-   Build reproducibility.

## Nemotron prompt --- Phase 7

> Perform a release-readiness audit of Tawt. Do not perform broad
> refactors or add features.
>
> ### Scope
>
> 1.  Review visual consistency across focus, tasks, timer, and
>     settings.
> 2.  Review accessibility semantics, text scaling, focus navigation,
>     contrast, and touch targets.
> 3.  Verify reduced-motion behavior.
> 4.  Review responsive behavior at representative widths and
>     orientations.
> 5.  Review timer, persistence, lifecycle, and notification regression
>     tests.
> 6.  Review performance evidence for core interactions and any ambient
>     effects.
> 7.  Review dependency changes, licenses, platform compatibility, and
>     unused packages.
> 8.  Verify Android and web builds for the supported target
>     configuration.
>
> ### Constraints
>
> -   Audit first; do not silently fix everything.
> -   Report issues by severity and provide evidence.
> -   Do not weaken tests or analysis rules.
> -   Do not remove a dependency without checking actual usage.
> -   Do not change persisted data formats.
> -   Ask approval before any fix that changes behavior or architecture.
>
> ### Output
>
> Provide: - Release-readiness checklist. - Critical/high/medium/low
> defects. - Test matrix with pass/fail/not-tested status. - Build and
> analyzer results. - Performance evidence and gaps. - Dependency
> audit. - Remaining risks and a recommendation: ready / ready with
> known limitations / not ready.
>
> Do not claim a platform or device was tested unless it was actually
> tested.

## Mahin's testing in Phase 7

Perform a complete user journey:

1.  Launch the app fresh.
2.  Switch light/dark themes.
3.  Rotate or resize the app.
4.  Create and select tasks.
5.  Start, pause, resume, reset, and complete a focus session.
6.  Background and reopen the app.
7.  Verify task progress and timer state.
8.  Test notifications and permission states.
9.  Enable and disable any ambient environment.
10. Check reduced motion and text scaling.
11. Use the app for a longer session.
12. Check that the app remains responsive and that no important content
    is obscured.

## What to look for in Nemotron's output

-   Every claim has evidence or is marked not tested.
-   The report includes a realistic platform/device matrix.
-   No unrelated refactor is slipped into final polish.
-   Critical and high defects are resolved or explicitly accepted.
-   The app remains coherent with ambient effects disabled.
-   Build success is not presented as proof of runtime correctness.

**Exit gate:** Release-readiness report accepted; all critical/high
issues resolved or explicitly documented as release blockers/accepted
risks.

------------------------------------------------------------------------

# Cross-phase acceptance checklist

Use this after every implementation phase.

## Agent report

-   [ ] Nemotron inspected the current branch.
-   [ ] Planned scope was approved.
-   [ ] Changed files are listed.
-   [ ] Every material change has a reason.
-   [ ] Unrelated files were not modified.
-   [ ] Dependencies were not added without approval.
-   [ ] Tests and commands are reported accurately.
-   [ ] Unverified behavior is clearly labelled.
-   [ ] Known limitations and regressions are disclosed.

## Repository

-   [ ] Diff reviewed.
-   [ ] No accidental deletions or unrelated formatting churn.
-   [ ] No secrets or local environment files introduced.
-   [ ] No destructive data operation occurred.
-   [ ] A checkpoint exists before the next phase.

## App behavior

-   [ ] Relevant manual tests completed.
-   [ ] Light and dark themes checked where relevant.
-   [ ] Portrait and landscape checked where relevant.
-   [ ] Keyboard, safe area, and system bars checked where relevant.
-   [ ] Core timer and task workflows still work.
-   [ ] Performance claims have evidence or are explicitly unmeasured.

------------------------------------------------------------------------

# Final operating principle

Do not rush through the phases. The point of this plan is to reduce
rework and protect the quality of the application.

A phase should be small enough that Mahin can understand what changed,
verify it, and confidently approve it before the next phase begins.

**Inspect → Plan → Approve → Implement → Test → Review → Accept.**
