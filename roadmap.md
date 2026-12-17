# Tawt --- Engineering Roadmap

**Document status:** Working technical direction\
**Project:** Tawt\
**Primary platform:** Android, with Flutter Web and responsive layouts
in scope\
**Implementation model:** Nemotron executes narrowly scoped engineering
tasks; Mahin approves scope and verifies results; ChatGPT acts as
technical lead, reviewer, and prompt engineer.

------------------------------------------------------------------------

## 1. Product and engineering direction

Tawt is a focused productivity workspace built around tasks, focus
sessions, and a timer. Its interface should feel immediate, calm,
deliberate, and dependable. Visual sophistication is welcome, but it
must never come at the expense of usability, timer correctness,
responsiveness, battery life, or accessibility.

The goal is not to maximize the number of effects or dependencies. The
goal is to build a coherent Flutter application whose foundations make
future capabilities straightforward rather than expensive to retrofit.

### Product principles

1.  **Immediate interaction:** taps, typing, navigation, and controls
    should acknowledge input promptly.
2.  **Quiet visual hierarchy:** the timer and current task remain the
    primary focus.
3.  **Responsive composition:** layouts adapt to available space, not
    merely device orientation.
4.  **Motion with purpose:** animation communicates state, continuity,
    and feedback; it is not decoration by default.
5.  **Optional atmosphere:** ambient effects may enrich a focus session
    but must remain optional, subtle, and independent of timer logic.
6.  **Reliable timekeeping:** timer accuracy must not depend on how
    frequently Flutter renders frames.
7.  **Platform respect:** Android permissions, system bars, lifecycle,
    notifications, and battery behavior must be handled deliberately.
8.  **Progressive complexity:** establish useful abstractions when a
    real feature needs them; do not build speculative frameworks.

------------------------------------------------------------------------

## 1.1 Locked product behavior: Focus, tasks, and task timing

The following behavior has been explicitly approved and is the product
source of truth for implementation. Detailed acceptance tests and
Nemotron work orders are in `phases.md`.

### Navigation and task organization

- Mobile Tasks and Settings are full-screen pages/routes. Back navigation
  (visible control, Android gesture/button, accessibility) returns to
  Focus without resetting the Pomodoro. Desktop/web may use an adapted
  presentation.
- The first item in the ordered Active task list is the current task;
  list order is the single source of truth. Tapping a task row does not
  select it. Tapping the Focus current-task display opens Tasks.
- Tasks has Active and Completed tabs. Completed tasks remain until
  deleted. Active tasks support inline quick-add, dedicated editing, a
  three-dot Edit/Delete menu, distinct completion, and drag-and-drop
  priority ordering. No up/down buttons.
- Completing a task removes it from Active and offers temporary Undo.
  Completed tasks can be deleted individually or through confirmed
  Delete all.
- Deleting the current task pauses Pomodoro and promotes the next task.
  Undo restores the task at its exact former position and restores the
  prior current-task state and timing data; Pomodoro remains paused.
  Deleting a non-current task does not pause Pomodoro.
- Deletion uses one latest-only Undo snackbar with a 5-second timeout.
  A new deletion replaces the previous deletion's undo opportunity and
  restarts the timeout. No visual stacking or undo history.
- Dragging a different task to the top while focus is running interrupts
  the old current task, preserves its timing, makes the new first task
  current, and pauses Pomodoro. The new task starts/resumes only after
  the user presses Play. Reordering without changing the first task does
  not pause. This is distinct from completion/auto-advance.

### Global task timing and advancement

Two global settings, in order: (1) Timer or Stopwatch; (2) Auto advance
or Manual advance. Auto advance supports Timer only; Stopwatch is
disabled with an explanation in Auto mode. Manual advance supports both.

- Task timing accrues only during active Pomodoro focus, never during
  breaks or while paused. Main Pomodoro Play/Pause controls task timing;
  there is no separate task pause control.
- Auto + Timer completes and advances the task at allocation expiry
  without pausing Pomodoro. The next task starts immediately; an empty
  queue leaves Pomodoro running.
- Manual + Timer stays on the task at zero, notifies the user, and
  displays overtime (`+MM:SS`) accumulated only during active focus.
  The user completes it manually.
- Manual + Stopwatch accumulates focus time until manual completion.
- Manual completion advances immediately. The next task starts only if
  Pomodoro focus is running; otherwise it waits for the next Play.
- Early completion records actual focused time, discarding unused
  allocation. Allocation edits preserve elapsed focus time; remaining
  time is recalculated and may become overtime. Estimated and actual
  duration remain separate for future statistics.
- Per-task remaining countdown and actual focused time survive task
  switching, reorder interruption, and app/session restoration. Use
  durable timestamp-based accounting, not UI tick counts or creation
  timestamps. Completion/advancement must be idempotent.

Unresolved details (completion-Undo timeout/snackbar interaction, exact
notification/sound copy, duration bounds/zero-duration policy, additional
task properties, and some paused/break deletion/reorder edge cases) are
intentionally left open. Do not silently invent them; see `phases.md`.

------------------------------------------------------------------------

## 2. Current baseline

The existing project is a Flutter/Dart application with an established
feature-oriented structure.

Known technologies and architecture include:

-   Flutter and Dart.
-   Riverpod 3 for state management.
-   SharedPreferences for current persistence.
-   `flutter_local_notifications`, `timezone`, and `audioplayers`.
-   Feature areas for focus, tasks, timer, and settings.
-   Existing theme and typography infrastructure.
-   Kotlin Android entry point through `FlutterActivity`.

The current structure already separates much of the application by
feature and, in some areas, by data, domain, and presentation. The
intended direction is to preserve and improve this structure rather than
replace it wholesale.

### Previously identified engineering concerns

These are findings from an earlier repository review and should be
revalidated against the current branch before implementation:

  -----------------------------------------------------------------------
  Concern                 Previous assessment     Why it matters
  ----------------------- ----------------------- -----------------------
  Timer restoration after Potential correctness   An expired running
  process death           defect                  session may restore as
                                                  a fresh full-duration
                                                  session instead of
                                                  being recognized as
                                                  expired.

  Task focus-time         Potential excessive     Focus deltas may be
  persistence             writes                  persisted every second,
                                                  creating unnecessary
                                                  storage work.

  Notification            Startup sequencing      Awaiting nonessential
  initialization          concern                 initialization before
                                                  `runApp()` may delay
                                                  the first frame.

  Exact alarm capability  Permission/capability   A manifest declaration
                          concern                 alone does not
                                                  guarantee the app can
                                                  schedule exact alarms.

  Ongoing timer           Capability gap          A scheduled completion
  notification                                    alert is not the same
                                                  as a live, ongoing
                                                  progress notification.

  Task input rebuilds     UI performance concern  Draft text may update
                                                  Riverpod state on every
                                                  keystroke and rebuild a
                                                  larger portion of the
                                                  task panel.

  Task list construction  Scalability concern     Eager construction and
                                                  shrink-wrapped lists
                                                  may become costly as
                                                  task counts grow.

  Motion conventions      Not yet centralized     Individual components
                                                  may develop
                                                  inconsistent durations
                                                  and curves.

  Responsive landscape    Known UI defect         The focus screen does
  layout                                          not yet use a
                                                  deliberate two-zone
                                                  composition in
                                                  landscape.
  -----------------------------------------------------------------------

Do not assume any item above is still present or unchanged. Phase 0 must
confirm each against the current repository and runtime.

------------------------------------------------------------------------

## 3. Target technical direction

### 3.1 State and application architecture

-   Retain Riverpod 3 unless a measured, concrete limitation justifies
    reconsideration.
-   Keep business rules out of presentation widgets.
-   Keep timer calculations and persistence independent from frame
    rendering.
-   Prefer immutable state and narrow provider subscriptions.
-   Keep feature-specific implementation inside its feature.
-   Put shared infrastructure in `core/` or `shared/` only when it is
    genuinely shared.
-   Avoid duplicate sources of truth.
-   Introduce repositories and abstractions to solve real testability or
    platform-boundary needs, not as ceremony.

### 3.2 UI, layout, and motion

Use Flutter's built-in layout and animation systems as the foundation.

**Preferred native capabilities:** - `LayoutBuilder`, `MediaQuery`,
`Flexible`, `Expanded`, slivers, and composition-based layouts. -
`AnimationController`, `CurvedAnimation`, `Tween`, `AnimatedBuilder`,
implicit animations, and Flutter's simulation APIs. - `CustomPainter`
for custom 2D rendering. - `FragmentProgram` for custom fragment
shaders. - `Ticker` / `TickerProvider` for controlled animation timing.

A shared motion system should define a small, consistent vocabulary: -
Motion durations. - Curves and spring behavior. - Standard transition
patterns. - Reduced-motion behavior. - Interaction feedback conventions.

The shared system should make common behavior consistent without
preventing a component from using a justified custom animation.

### 3.3 Approved package and technology decisions

Phase 0B is closed. These are decisions, not a fresh evaluation list.
Do not reopen them without new evidence or an explicit product-owner
request.

| Technology | Approved direction |
| --- | --- |
| Native Flutter animation APIs | Use for ordinary UI motion: `AnimationController`, `Tween`, curves, `AnimatedBuilder`, implicit animations, tickers, and simulations. |
| `animations` | Deferred; reconsider only if a real navigation transition requires it. |
| `flutter_animate` / `flutter_animate_plus` | Deferred; do not add during Phases 0–4. |
| Rive | Conditional future option for authored, state-driven vector scenes; not ordinary controls. |
| `CustomPainter` + ticker | Native foundation for appropriate particle/custom 2D effects. |
| `FragmentProgram` / GLSL | Native Flutter shader workflow for procedural/pixel effects. Declare `.frag` assets under `flutter.shaders` and load with `FragmentProgram.fromAsset()`. |
| Shader fallback | A CPU/`CustomPainter` fallback must be explicitly implemented when needed; it is not automatic. Profile rather than assuming shaders are faster. |
| `flutter_svg` | Deferred until SVG assets are actually required by the asset pipeline. |
| `wakelock_plus` | Deferred until keep-awake is an approved requirement and actual SDK, minSdk, and Android build compatibility are verified. |
| `dynamic_color` | Rejected; it conflicts with the intentionally monochrome visual direction. |
| `flutter_hooks` | Not needed; Riverpod 3 does not require it. |
| Universal environment renderer / Flame / particle framework | Not approved. Keep renderers independent; share only proven common preferences, lifecycle, and reduced-motion behavior. |

No new dependencies in Phases 0–4. Any later exception requires an
explicit proposal with maintenance, license, platform, SDK, transitive
dependency, and measurable-benefit analysis before installation.

### 3.4 Ambient Environment system

A future optional feature family may be called **Tawt Atmospheres** or
**Ambient Environments**.

Possible environments: - Rain. - Falling autumn leaves. - Snow. -
Fireflies. - Calm atmospheric lighting or gradients.

This is a rendering subsystem, not part of timer business logic.

Potential rendering approaches: - **CustomPainter / particle
simulation:** moving leaves, raindrops, snowflakes, fireflies. -
**Fragment shaders:** procedural textures, subtle distortion, lighting,
ripples, and pixel-level effects. - **Rive:** authored animated scenes
or interactive illustrations.

A single environment does not need all three technologies. Select the
simplest rendering approach that produces the desired result.

The environment system should eventually support: - None / disabled. -
Environment selection. - Intensity or density. - Speed where
appropriate. - Opacity where appropriate. - Reduced-motion and
performance modes. - Lifecycle pause/resume. - Bounded resource use.

Ambient effects must: - Be off by default until their usability and
performance are proven. - Never obscure controls, text, or important
status information. - Never affect timer accuracy. - Pause when the app
is backgrounded or the relevant view is not visible. - Avoid unnecessary
allocations and full-screen rebuilds. - Be tested on modest Android
hardware as well as a desktop development machine.

### 3.5 Native Android integration

Use Flutter plugins where they are reliable and sufficient. Use Kotlin
and platform channels when a capability genuinely requires native
Android APIs or the existing plugin does not provide the required
control.

Areas to evaluate: - System bar appearance and edge-to-edge behavior. -
Notification permissions and notification channels. - Exact alarm
capability and user-facing permission flow, if needed. - Timer
completion notification reliability. - Ongoing notification/progress
behavior and Android version limitations. - App lifecycle and
process-death recovery. - Optional keep-screen-awake behavior.

Do not add native code simply because it is possible. Each native
integration needs a clear platform requirement, a fallback, and a test
plan.

------------------------------------------------------------------------

## 4. Phased roadmap

The detailed execution prompts, user testing instructions, and review
criteria live in [`phases.md`](phases.md). The sequence below is the
high-level plan. Phases 1B and 1C were added after the initial baseline
plan to capture the approved task workflow and timing model; they must
precede shared foundations and performance cleanup because those later
phases should optimize a settled interaction model.

  -----------------------------------------------------------------------
  Phase                   Name                    Main outcome
  ----------------------- ----------------------- -----------------------
  0                       Baseline audit and      Verified codebase
                          decisions               understanding and
                                                  approved technology
                                                  decisions (closed)

  1                       UI correctness and      Correct system bars,
                          responsive composition  edge-to-edge behavior,
                                                  and initial two-zone
                                                  landscape foundation

  1B                      Focus and task UX       Deliberate landscape
                                                  Focus design, stable
                                                  keyboard behavior,
                                                  full-screen navigation,
                                                  task list/editor, queue,
                                                  completion and deletion
                                                  Undo

  1C                      Task timing and        Global Timer/Stopwatch
                          accounting              and Auto/Manual rules,
                                                  accurate task focus
                                                  accounting and durable
                                                  restoration

  2                       Shared UI foundations  Motion/reduced-motion
                                                  conventions, responsive
                                                  tokens, and rendering
                                                  boundaries

  3                       Interaction             Measured input and UI
                          responsiveness          performance; narrowed
                                                  rebuilds and safe
                                                  persistence cadence

  4                       Timer and persistence   Pomodoro lifecycle,
                          reliability             cold restore, and
                                                  idempotent completion

  5                       Native Android          Reliable permissions,
                          experience              notifications, lifecycle
                                                  and approved native
                                                  capabilities

  6                       Tawt Atmospheres        Optional, bounded
                                                  particles, shaders, and
                                                  conditional Rive visuals

  7                       Final polish and        Accessibility, visual
                          release readiness       consistency, regression
                                                  coverage and platform
                                                  verification
  -----------------------------------------------------------------------

Phases can overlap in planning, but implementation should remain scoped.
If Phase 0 discovers a critical timer correctness defect, it may be
promoted ahead of visual work.

------------------------------------------------------------------------

## 5. Quality gates

A phase is not complete because the agent says it is complete. It is
complete when its acceptance criteria are met and evidence is available.

### Code quality

-   `flutter analyze` has no new errors or unexplained warnings.
-   Relevant unit and widget tests pass.
-   No unrelated files are modified.
-   No unexplained dependencies are added.
-   Formatting is consistent with the repository.

### UI quality

-   Light and dark themes are checked.
-   Portrait and landscape are checked.
-   Small and large available widths are checked.
-   System bars, safe areas, gesture insets, and keyboard behavior are
    checked where relevant.
-   Interactive controls have clear affordances and immediate feedback.

### Performance quality

-   Measure in profile or release mode, not only debug mode.
-   Use Flutter DevTools to inspect frame timing, rebuilds, layout,
    paint, memory, and CPU where relevant.
-   Do not claim a performance improvement without before/after evidence
    or a clearly stated, testable reason.
-   Check behavior at the target device's refresh rate.
-   Check that optional effects do not interfere with interaction.

### Reliability

-   Timer behavior is tested across pause/resume, app backgrounding,
    process termination, restoration, and completion.
-   Persistence is tested for interruptions and repeated completion
    events.
-   Notifications are tested on real Android devices where emulator
    behavior is insufficient.
-   Permissions denied, granted, and revoked are considered.

### Change safety

-   Review the diff before accepting it.
-   Confirm that user data and unrelated settings are untouched.
-   Keep a known-good commit or branch before substantial
    implementation.
-   Ask for approval before destructive operations, broad refactors, or
    dependency migrations.

------------------------------------------------------------------------

## 6. Performance targets and measurement

Treat these as diagnostic reference budgets, not guarantees:

  Refresh rate     Approximate frame budget
  -------------- --------------------------
  60 Hz                            16.67 ms
  90 Hz                            11.11 ms
  120 Hz                            8.33 ms

A frame budget is shared by UI and raster work. A smooth animation can
still feel poor if the app delays input handling or blocks the UI
isolate.

Measure at least: - Tap-to-visible-feedback latency. - Text-entry
responsiveness. - Modal and panel transition smoothness. - Scroll
performance. - UI and raster frame times. - CPU and memory during
ambient effects. - Battery impact during longer focus sessions.

Do not optimize solely for synthetic frame-rate numbers. Perceived
responsiveness and correct behavior matter too.

------------------------------------------------------------------------

## 7. Risk register

  -----------------------------------------------------------------------
  Risk                                Mitigation
  ----------------------------------- -----------------------------------
  Agent makes broad unrelated         Narrow phase prompts, file scope,
  refactors                           explicit no-go areas, diff review

  Package incompatibility             Compatibility audit before
                                      installation; one dependency at a
                                      time

  Timer regressions during UI work    Keep timer domain isolated; add
                                      regression tests before changing
                                      related code

  Visual effects reduce usability     Optional settings, restrained
                                      defaults, clear content hierarchy

  Ambient effects drain battery       Bounded particles, lifecycle pause,
                                      intensity controls, real-device
                                      testing

  Shader behavior differs by          Capability testing, graceful
  platform/device                     fallback, no shader requirement for
                                      core UI

  Responsive fixes break another form Test width constraints, not only
  factor                              orientation

  Persistence changes lose data       Migration plan, backup/rollback
                                      strategy, interruption tests

  Notification assumptions are wrong  Test actual Android permission and
                                      OS behavior on target versions
  -----------------------------------------------------------------------

------------------------------------------------------------------------

## 8. Definition of done for Tawt

Tawt is ready for a release candidate when:

-   Core timer and task workflows are reliable.
-   Timer state survives expected lifecycle interruptions correctly.
-   Light and dark themes are readable and visually consistent.
-   Portrait, landscape, and different window sizes have intentional
    layouts.
-   Controls are clearly interactive and provide immediate feedback.
-   Input and navigation feel responsive on representative devices.
-   Animations are consistent and respect reduced-motion settings.
-   Ambient environments are optional, bounded, and do not degrade core
    interactions.
-   Android notifications and permissions behave correctly on supported
    OS versions.
-   Tests, analysis, and manual verification are documented.
-   No unresolved critical or high-severity defects remain.

------------------------------------------------------------------------

## 9. Working agreement

The development loop is:

**Inspect → Report → Review → Approve → Implement → Test → Review diff →
Accept**

Nemotron is the implementation agent, not the product owner. It must not
silently expand scope or make product decisions that affect UX,
dependencies, architecture, data, or platform behavior.

Mahin approves scope and performs the requested manual checks. ChatGPT
helps translate goals into precise prompts, review the agent's findings,
and decide what should happen next.

When uncertain, stop and report the uncertainty rather than guessing.

**The guiding principle: make Tawt feel effortless because its
engineering is disciplined, not because it is overloaded with effects or
abstractions.**
