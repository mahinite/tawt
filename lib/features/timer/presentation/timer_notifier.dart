import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../shared/providers/app_providers.dart';
import '../../../shared/recovery/recovery_checkpoint.dart';
import '../../settings/domain/settings.dart';
import '../../settings/presentation/settings_notifier.dart';
import '../../tasks/domain/task_repository.dart';
import '../../tasks/domain/task_timing.dart';
import '../../tasks/presentation/tasks_notifier.dart';
import '../data/timer_repository.dart';
import '../domain/timer_engine.dart';
import '../domain/timer_mode.dart';
import '../domain/timer_state.dart';

final timerProvider =
    NotifierProvider<TimerNotifier, TimerState>(TimerNotifier.new);

class TimerNotifier extends Notifier<TimerState> {
  late TimerEngine _engine;
  int _snapshotRevision = 0;
  int _checkpointRevision = 0;
  int? _lastCheckpointMs;
  int? _pendingTransitionCutoffMs;

  @override
  TimerState build() {
    final recovery = ref.read(coldStartRecoveryProvider);
    final clock = ref.read(clockProvider);

    _snapshotRevision = recovery.timerSnapshot.snapshotRevision;
    _checkpointRevision = recovery.checkpointRevision;
    _lastCheckpointMs = recovery.effectiveCutoffMs;
    _pendingTransitionCutoffMs = null;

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

    ref.onDispose(_engine.dispose);
    return recovery.timerSnapshot.state;
  }

  int get snapshotRevision => _snapshotRevision;

  int get checkpointRevision => _checkpointRevision;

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

  void pauseForTaskInterruption() {
    if (state.running && state.mode == TimerMode.pomodoro) {
      _engine.pause();
    }
  }

  /// Persists the task snapshot, timer snapshot, and unified recovery
  /// checkpoint in strict crash-safe order using a single [checkpointMs].
  void commitUnifiedCheckpoint({
    required int checkpointMs,
    required TasksSnapshot tasksSnapshot,
    bool persistTasks = true,
  }) {
    final timerState = state;
    final int effectiveCheckpointMs;
    final int? sessionStartMs;
    final int? sessionEndMs;
    final int remainingSecondsAtCheckpoint;

    if (timerState.running) {
      final startMs = timerState.startTimestampMs ?? checkpointMs;
      final endMs = timerState.endTimestampMs ??
          (startMs + timerState.remainingSeconds * 1000);
      sessionStartMs = startMs;
      sessionEndMs = endMs;
      effectiveCheckpointMs = checkpointMs < startMs ? startMs : checkpointMs;
      final diffMs = endMs - effectiveCheckpointMs;
      remainingSecondsAtCheckpoint = diffMs <= 0 ? 0 : diffMs ~/ 1000;
    } else {
      sessionStartMs = null;
      sessionEndMs = null;
      effectiveCheckpointMs = checkpointMs < 0 ? 0 : checkpointMs;
      remainingSecondsAtCheckpoint = timerState.remainingSeconds < 0
          ? 0
          : timerState.remainingSeconds;
    }

    final includeTaskAnchor = timerState.running &&
        timerState.mode == TimerMode.pomodoro &&
        tasksSnapshot.activeIntervalTaskId != null &&
        tasksSnapshot.activeIntervalTaskId!.isNotEmpty &&
        tasksSnapshot.activeIntervalStartMs != null;

    final nextTimerRev = ++_snapshotRevision;
    final nextCheckpointRev = ++_checkpointRevision;
    _lastCheckpointMs = effectiveCheckpointMs;

    final checkpoint = RecoveryCheckpoint(
      revision: nextCheckpointRev,
      checkpointMs: effectiveCheckpointMs,
      timerMode: timerState.mode,
      timerRunning: timerState.running,
      cycleCount: timerState.cycleCount,
      remainingSecondsAtCheckpoint: remainingSecondsAtCheckpoint,
      sessionStartMs: sessionStartMs,
      sessionEndMs: sessionEndMs,
      activeTaskId:
          includeTaskAnchor ? tasksSnapshot.activeIntervalTaskId : null,
      activeTaskAnchorMs:
          includeTaskAnchor ? tasksSnapshot.activeIntervalStartMs : null,
      taskSnapshotRevision: tasksSnapshot.snapshotRevision,
      timerSnapshotRevision: nextTimerRev,
    );

    ref.read(checkpointCommitterProvider).commit(
          tasksSnapshot: tasksSnapshot,
          timerSnapshot: TimerSnapshot(
            state: timerState,
            snapshotRevision: nextTimerRev,
          ),
          checkpoint: checkpoint,
          persistTasks: persistTasks,
        );
  }

  void _onEngineStateChanged(TimerState nextState) {
    final prevState = state;
    final justStarted = nextState.running && !prevState.running;
    final shouldPersist = nextState.mode != prevState.mode ||
        nextState.running != prevState.running ||
        nextState.cycleCount != prevState.cycleCount ||
        nextState.endTimestampMs != prevState.endTimestampMs ||
        !nextState.running;

    state = nextState;

    if (!shouldPersist) {
      return;
    }

    final tasksNotifier = ref.read(tasksProvider.notifier);

    if (justStarted) {
      final startMs =
          nextState.startTimestampMs ?? ref.read(clockProvider).nowMs();
      if (nextState.mode == TimerMode.pomodoro) {
        final tasksSnapshot = tasksNotifier.startActiveInterval(
          atMs: startMs,
          persist: false,
        );
        commitUnifiedCheckpoint(
          checkpointMs: startMs,
          tasksSnapshot: tasksSnapshot,
          persistTasks: true,
        );
      } else {
        commitUnifiedCheckpoint(
          checkpointMs: startMs,
          tasksSnapshot: tasksNotifier.currentSnapshot(),
          persistTasks: false,
        );
      }
      return;
    }

    if (!nextState.running) {
      final cutoffMs =
          _pendingTransitionCutoffMs ?? ref.read(clockProvider).nowMs();
      _pendingTransitionCutoffMs = null;
      commitUnifiedCheckpoint(
        checkpointMs: cutoffMs,
        tasksSnapshot: tasksNotifier.currentSnapshot(),
        persistTasks: true,
      );
      return;
    }

    // Running state mutated without restarting (e.g., cycleCount reset).
    // Preserve the last flushed boundary so un-flushed task time is not
    // prematurely credited on crash recovery.
    final startMs =
        nextState.startTimestampMs ?? ref.read(clockProvider).nowMs();
    final safeCheckpointMs =
        _lastCheckpointMs != null && _lastCheckpointMs! >= startMs
            ? _lastCheckpointMs!
            : startMs;
    commitUnifiedCheckpoint(
      checkpointMs: safeCheckpointMs,
      tasksSnapshot: tasksNotifier.currentSnapshot(),
      persistTasks: false,
    );
  }

  void _handleFlushTaskTime(int? endTimestampMs, bool clearInterval) {
    final nowMs = ref.read(clockProvider).nowMs();
    final cutoffMs =
        endTimestampMs != null ? math.min(nowMs, endTimestampMs) : nowMs;
    final tasksNotifier = ref.read(tasksProvider.notifier);

    if (clearInterval) {
      _pendingTransitionCutoffMs = cutoffMs;
      tasksNotifier.flushActiveInterval(
        maxEndMs: endTimestampMs,
        keepRunning: false,
        overrideNowMs: cutoffMs,
        persist: false,
      );
      return;
    }

    final updatedSnapshot = tasksNotifier.flushActiveInterval(
      maxEndMs: endTimestampMs,
      keepRunning: true,
      overrideNowMs: cutoffMs,
      persist: false,
    );
    if (updatedSnapshot != null || _lastCheckpointMs != cutoffMs) {
      commitUnifiedCheckpoint(
        checkpointMs: cutoffMs,
        tasksSnapshot: updatedSnapshot ?? tasksNotifier.currentSnapshot(),
        persistTasks: updatedSnapshot != null,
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

    // Even with an empty task queue, advance the unified checkpoint every 30s
    // so cold-start timer recovery remains bounded to one checkpoint interval.
    final nowMs = ref.read(clockProvider).nowMs();
    final cutoffMs = state.endTimestampMs != null
        ? math.min(nowMs, state.endTimestampMs!)
        : nowMs;
    final anchorMs = _lastCheckpointMs ?? state.startTimestampMs ?? cutoffMs;
    if (TaskTiming.computeElapsedMs(anchorMs: anchorMs, nowMs: cutoffMs) >=
        TasksNotifier.checkpointIntervalMs) {
      commitUnifiedCheckpoint(
        checkpointMs: cutoffMs,
        tasksSnapshot: ref.read(tasksProvider.notifier).currentSnapshot(),
        persistTasks: false,
      );
    }
  }
}
