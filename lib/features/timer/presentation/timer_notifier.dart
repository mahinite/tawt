import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../shared/providers/app_providers.dart';
import '../../../shared/recovery/app_state_coordinator.dart';
import '../../../shared/recovery/persisted_app_state.dart';
import '../../settings/domain/settings.dart';
import '../../settings/presentation/settings_notifier.dart';
import '../../tasks/domain/task.dart';
import '../../tasks/domain/task_timing.dart';
import '../../tasks/presentation/tasks_notifier.dart';
import '../domain/timer_engine.dart';
import '../domain/timer_mode.dart';
import '../domain/timer_state.dart';

final timerProvider =
    NotifierProvider<TimerNotifier, TimerState>(TimerNotifier.new);

class TimerNotifier extends Notifier<TimerState> {
  late TimerEngine _engine;
  int? _pendingTransitionCutoffMs;
  TasksTransform? _pendingTasksTransform;

  @override
  TimerState build() {
    final recovery = ref.read(hydratedAppStateProvider);
    final clock = ref.read(clockProvider);

    _pendingTransitionCutoffMs = null;
    _pendingTasksTransform = null;

    _engine = TimerEngine(
      clock: clock,
      getTimerState: () => state,
      setTimerState: _onEngineStateChanged,
      getSettings: () => ref.read(settingsProvider),
      onSessionComplete: (_) {},
      onPomodoroTick: _handlePomodoroTick,
      onFlushTaskTime: _handleFlushTaskTime,
      onPlayCompletionSound: () {
        ref.read(soundServiceProvider).playCompletionChime();
      },
      onScheduleChanged: (endTimestampMs, mode) {
        final notifications = ref.read(notificationServiceProvider);
        if (endTimestampMs == null) {
          notifications.cancelScheduled();
        } else {
          notifications.scheduleSessionEnd(
            endTimestampMs: endTimestampMs,
            completedMode: mode,
          );
        }
      },
    );

    ref.listen<Settings>(settingsProvider, (prev, next) {
      if (prev == null) return;
      final durationChanged = prev.pomodoroLength != next.pomodoroLength ||
          prev.shortBreakLength != next.shortBreakLength ||
          prev.longBreakLength != next.longBreakLength;
      if (durationChanged) {
        _engine.syncWithSettings();
      }
    });

    final coordinator = ref.read(appStateCoordinatorProvider);
    coordinator.addStateListener(_onAggregateSynced);
    ref.onDispose(() {
      coordinator.removeStateListener(_onAggregateSynced);
      _engine.dispose();
    });
    return AppStateCoordinator.timerStateFromRecord(recovery.state.timer);
  }

  void _onAggregateSynced(
    PersistedAppState authoritative, {
    required bool isRollback,
  }) {
    if (!ref.mounted) return;
    final nextTimer = AppStateCoordinator.timerStateFromRecord(
      authoritative.timer,
    );
    final prev = state;
    final structuralChanged = prev.mode != nextTimer.mode ||
        prev.running != nextTimer.running ||
        prev.cycleCount != nextTimer.cycleCount ||
        prev.startTimestampMs != nextTimer.startTimestampMs ||
        prev.endTimestampMs != nextTimer.endTimestampMs;

    if (!structuralChanged && nextTimer.running && prev.running) {
      // Preserve live countdown ticks on async checkpoint confirmation or an
      // unrelated task-only rollback.
      return;
    }

    state = nextTimer;

    if (isRollback && prev.running != nextTimer.running) {
      final notifications = ref.read(notificationServiceProvider);
      if (!nextTimer.running) {
        notifications.cancelScheduled();
      } else if (nextTimer.endTimestampMs != null) {
        notifications.scheduleSessionEnd(
          endTimestampMs: nextTimer.endTimestampMs!,
          completedMode: nextTimer.mode,
        );
      }
    }
  }

  void start() {
    ref.read(tasksProvider.notifier);
    ref.read(notificationServiceProvider).requestPermissionsIfNeeded();
    _engine.start();
  }

  void pause() {
    ref.read(tasksProvider.notifier);
    _engine.pause();
  }

  void toggle() {
    if (state.running) {
      pause();
    } else {
      start();
    }
  }

  void reset() {
    ref.read(tasksProvider.notifier);
    _engine.reset();
  }

  void skip() {
    ref.read(tasksProvider.notifier);
    _engine.skip();
  }

  void switchMode(TimerMode mode) {
    ref.read(tasksProvider.notifier);
    _engine.switchMode(mode);
  }

  void resetCycleCount() => _engine.resetCycleCount();

  void reconcileWithClock() {
    ref.read(tasksProvider.notifier);
    _engine.reconcileWithClock();
  }

  /// Pauses a running Pomodoro because a task mutation changed or removed the
  /// active head task.
  ///
  /// When [tasksTransform] is provided, the task update and paused timer
  /// boundary are committed together in one atomic aggregate transaction.
  void pauseForTaskInterruption({
    int? cutoffMs,
    TasksTransform? tasksTransform,
  }) {
    if (state.running && state.mode == TimerMode.pomodoro) {
      if (cutoffMs != null) {
        _pendingTransitionCutoffMs = cutoffMs;
      }
      if (tasksTransform != null) {
        final previous = _pendingTasksTransform;
        _pendingTasksTransform = previous == null
            ? tasksTransform
            : (tasks) => tasksTransform(previous(tasks));
      }
      _engine.pause();
    }
  }

  /// Commits a consistent running or paused aggregate boundary transaction
  /// through [appStateCoordinatorProvider].
  ///
  /// When [tasksTransform] is provided, it executes against the latest
  /// persisted task list inside [AppStateStore]'s lock so unrelated concurrent
  /// task edits are never overwritten.
  void commitBoundary({
    required int checkpointMs,
    TimerState? timerStateOverride,
    TasksTransform? tasksTransform,
    bool preserveActiveInterval = false,
    String? activeIntervalTaskId,
    int? activeIntervalStartMs,
  }) {
    final coordinator = ref.read(appStateCoordinatorProvider);
    final timerState = timerStateOverride ?? state;
    final timerRecord = AppStateCoordinator.timerRecordFromState(
      timerState,
      fallbackStartMs: checkpointMs,
    );

    final int? effectiveCheckpointMs;
    if (timerRecord.isRunning) {
      final startMs = timerRecord.sessionStartMs!;
      effectiveCheckpointMs = checkpointMs < startMs ? startMs : checkpointMs;
    } else {
      effectiveCheckpointMs = null;
    }

    final prevScheduledCheckpointMs = coordinator.lastCheckpointMs;
    coordinator.noteScheduledCheckpointMs(effectiveCheckpointMs);

    final future = coordinator.commitBoundary(
      transform: (current) {
        final nextTasks =
            tasksTransform != null ? tasksTransform(current.tasks) : current.tasks;

        final ActiveIntervalRecord? nextInterval;
        if (!timerRecord.isRunning || timerRecord.mode != TimerMode.pomodoro) {
          nextInterval = null;
        } else if (preserveActiveInterval) {
          nextInterval = AppStateCoordinator.buildValidatedInterval(
            timer: timerRecord,
            checkpointMs: effectiveCheckpointMs,
            tasks: nextTasks,
            taskId: current.activeInterval?.taskId,
            anchorMs: current.activeInterval?.anchorMs,
          );
        } else {
          nextInterval = AppStateCoordinator.buildValidatedInterval(
            timer: timerRecord,
            checkpointMs: effectiveCheckpointMs,
            tasks: nextTasks,
            taskId: activeIntervalTaskId,
            anchorMs: activeIntervalStartMs,
          );
        }

        return current.copyWith(
          schemaVersion: PersistedAppState.currentSchemaVersion,
          revision: current.revision,
          checkpointMs: () => effectiveCheckpointMs,
          tasks: nextTasks,
          activeInterval: () => nextInterval,
          timer: timerRecord,
        );
      },
    );

    coordinator.dispatch(
      future.catchError((Object error) {
        if (coordinator.lastCheckpointMs == effectiveCheckpointMs) {
          coordinator.noteScheduledCheckpointMs(prevScheduledCheckpointMs);
        }
        throw error;
      }),
    );
  }

  void _onEngineStateChanged(TimerState nextState) {
    final prevState = state;
    final justStarted = nextState.running && !prevState.running;
    final cycleChangedWhileRunning = nextState.running &&
        prevState.running &&
        nextState.cycleCount != prevState.cycleCount &&
        nextState.mode == prevState.mode &&
        nextState.startTimestampMs == prevState.startTimestampMs &&
        nextState.endTimestampMs == prevState.endTimestampMs;

    final shouldPersist = nextState.mode != prevState.mode ||
        nextState.running != prevState.running ||
        nextState.cycleCount != prevState.cycleCount ||
        nextState.endTimestampMs != prevState.endTimestampMs ||
        !nextState.running;

    state = nextState;

    if (!shouldPersist) {
      return;
    }

    final coordinator = ref.read(appStateCoordinatorProvider);
    final tasksNotifier = ref.read(tasksProvider.notifier);

    if (justStarted) {
      final startMs =
          nextState.startTimestampMs ?? ref.read(clockProvider).nowMs();
      if (nextState.mode == TimerMode.pomodoro) {
        final started = tasksNotifier.startActiveInterval(atMs: startMs);
        commitBoundary(
          checkpointMs: startMs,
          timerStateOverride: nextState,
          activeIntervalTaskId: started.taskId,
          activeIntervalStartMs: started.anchorMs,
        );
      } else {
        commitBoundary(
          checkpointMs: startMs,
          timerStateOverride: nextState,
          activeIntervalTaskId: null,
          activeIntervalStartMs: null,
        );
      }
      return;
    }

    if (!nextState.running) {
      final cutoffMs =
          _pendingTransitionCutoffMs ?? ref.read(clockProvider).nowMs();
      final pendingTransform = _pendingTasksTransform;
      _pendingTransitionCutoffMs = null;
      _pendingTasksTransform = null;

      commitBoundary(
        checkpointMs: cutoffMs,
        timerStateOverride: nextState,
        tasksTransform: pendingTransform,
        activeIntervalTaskId: null,
        activeIntervalStartMs: null,
      );
      return;
    }

    if (cycleChangedWhileRunning) {
      // Preserve current tasks, activeInterval, and checkpointMs so un-flushed
      // task time is never prematurely credited.
      final future = coordinator.commitTimerOnly((current) {
        return current.timer.copyWith(cycleCount: nextState.cycleCount);
      });
      coordinator.dispatch(future);
      return;
    }

    // Other running state mutation without restarting: keep the existing
    // checkpointMs and activeInterval intact.
    final startMs =
        nextState.startTimestampMs ?? ref.read(clockProvider).nowMs();
    final safeCheckpointMs =
        coordinator.lastCheckpointMs != null &&
                coordinator.lastCheckpointMs! >= startMs
            ? coordinator.lastCheckpointMs!
            : startMs;
    commitBoundary(
      checkpointMs: safeCheckpointMs,
      timerStateOverride: nextState,
      preserveActiveInterval: true,
    );
  }

  void _handleFlushTaskTime(int? endTimestampMs, bool clearInterval) {
    final nowMs = ref.read(clockProvider).nowMs();
    final cutoffMs =
        endTimestampMs != null ? math.min(nowMs, endTimestampMs) : nowMs;
    final tasksNotifier = ref.read(tasksProvider.notifier);

    if (clearInterval) {
      _pendingTransitionCutoffMs = cutoffMs;
      final flushResult = tasksNotifier.flushActiveInterval(
        maxEndMs: endTimestampMs,
        keepRunning: false,
        overrideNowMs: cutoffMs,
        persist: false,
      );
      if (flushResult != null) {
        final previous = _pendingTasksTransform;
        _pendingTasksTransform = previous == null
            ? flushResult.tasksTransform
            : (tasks) => flushResult.tasksTransform(previous(tasks));
      }
      return;
    }

    final flushResult = tasksNotifier.flushActiveInterval(
      maxEndMs: endTimestampMs,
      keepRunning: true,
      overrideNowMs: cutoffMs,
      persist: false,
    );
    final coordinator = ref.read(appStateCoordinatorProvider);
    if (flushResult != null || coordinator.lastCheckpointMs != cutoffMs) {
      commitBoundary(
        checkpointMs: cutoffMs,
        tasksTransform: flushResult?.tasksTransform,
        preserveActiveInterval: flushResult == null,
        activeIntervalTaskId: flushResult?.nextActiveTaskId,
        activeIntervalStartMs: flushResult?.nextActiveStartMs,
      );
    }
  }

  void _handlePomodoroTick(int remainingSeconds, int cycleCount) {
    if (!state.running ||
        state.mode != TimerMode.pomodoro ||
        remainingSeconds <= 0) {
      return;
    }

    final tasksState = ref.read(tasksProvider);
    if (tasksState.hasActiveInterval) {
      ref
          .read(tasksProvider.notifier)
          .checkpointIfDue(maxEndMs: state.endTimestampMs);
      return;
    }

    // Even with an empty task queue, advance the aggregate checkpoint every 30s
    // so cold-start timer recovery remains bounded to one checkpoint interval.
    final nowMs = ref.read(clockProvider).nowMs();
    final cutoffMs = state.endTimestampMs != null
        ? math.min(nowMs, state.endTimestampMs!)
        : nowMs;
    final coordinator = ref.read(appStateCoordinatorProvider);
    final anchorMs =
        coordinator.lastCheckpointMs ?? state.startTimestampMs ?? cutoffMs;
    if (TaskTiming.computeElapsedMs(anchorMs: anchorMs, nowMs: cutoffMs) >=
        TasksNotifier.checkpointIntervalMs) {
      commitBoundary(
        checkpointMs: cutoffMs,
        activeIntervalTaskId: null,
        activeIntervalStartMs: null,
      );
    }
  }
}

/// Pure function transforming the latest persisted task list inside
/// [AppStateStore]'s lock.
typedef TasksTransform = List<Task> Function(List<Task> currentTasks);
