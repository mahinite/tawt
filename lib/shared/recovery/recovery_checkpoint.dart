import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../features/settings/domain/settings.dart';
import '../../features/tasks/domain/task.dart';
import '../../features/tasks/domain/task_repository.dart';
import '../../features/tasks/domain/task_timing.dart';
import '../../features/timer/data/timer_repository.dart';
import '../../features/timer/domain/timer_engine.dart';
import '../../features/timer/domain/timer_mode.dart';
import '../../features/timer/domain/timer_state.dart';

/// Durable, single-key commit marker representing a mutually consistent
/// recovery boundary shared by both timer recovery and task-focus accounting.
@immutable
class RecoveryCheckpoint {
  const RecoveryCheckpoint({
    this.version = currentVersion,
    required this.revision,
    required this.checkpointMs,
    required this.timerMode,
    required this.timerRunning,
    required this.cycleCount,
    required this.remainingSecondsAtCheckpoint,
    this.sessionStartMs,
    this.sessionEndMs,
    this.activeTaskId,
    this.activeTaskAnchorMs,
    required this.taskSnapshotRevision,
    required this.timerSnapshotRevision,
  });

  static const int currentVersion = 1;

  final int version;
  final int revision;
  final int checkpointMs;
  final TimerMode timerMode;
  final bool timerRunning;
  final int cycleCount;
  final int remainingSecondsAtCheckpoint;
  final int? sessionStartMs;
  final int? sessionEndMs;
  final String? activeTaskId;
  final int? activeTaskAnchorMs;
  final int taskSnapshotRevision;
  final int timerSnapshotRevision;

  Map<String, dynamic> toJson() => {
        'version': version,
        'revision': revision,
        'checkpointMs': checkpointMs,
        'timerMode': timerMode.id,
        'timerRunning': timerRunning,
        'cycleCount': cycleCount,
        'remainingSecondsAtCheckpoint': remainingSecondsAtCheckpoint,
        'sessionStartMs': sessionStartMs,
        'sessionEndMs': sessionEndMs,
        'activeTaskId': activeTaskId,
        'activeTaskAnchorMs': activeTaskAnchorMs,
        'taskSnapshotRevision': taskSnapshotRevision,
        'timerSnapshotRevision': timerSnapshotRevision,
      };

  /// Returns `null` if the payload is missing required fields, uses an unknown
  /// schema version, or violates structural/timing invariants.
  static RecoveryCheckpoint? tryFromJson(Map<String, dynamic> json) {
    final version = json['version'];
    final revision = json['revision'];
    final checkpointMs = json['checkpointMs'];
    final rawMode = json['timerMode'];
    final timerRunning = json['timerRunning'];
    final cycleCount = json['cycleCount'];
    final remainingSeconds = json['remainingSecondsAtCheckpoint'];
    final taskRev = json['taskSnapshotRevision'];
    final timerRev = json['timerSnapshotRevision'];

    if (version != currentVersion ||
        !_isNonNegativeInt(revision) ||
        !_isNonNegativeInt(checkpointMs) ||
        !_isValidModeId(rawMode) ||
        timerRunning is! bool ||
        !_isNonNegativeInt(cycleCount) ||
        !_isNonNegativeInt(remainingSeconds) ||
        !_isNonNegativeInt(taskRev) ||
        !_isNonNegativeInt(timerRev)) {
      return null;
    }

    final timerMode = TimerMode.fromId(rawMode as String);
    final rawStart = json['sessionStartMs'];
    final rawEnd = json['sessionEndMs'];
    final int? sessionStartMs;
    final int? sessionEndMs;

    if (timerRunning) {
      if (!_isNonNegativeInt(rawStart) || !_isNonNegativeInt(rawEnd)) {
        return null;
      }
      sessionStartMs = (rawStart as num).toInt();
      sessionEndMs = (rawEnd as num).toInt();
      if (sessionEndMs < sessionStartMs ||
          (checkpointMs as num).toInt() < sessionStartMs) {
        return null;
      }
    } else {
      if (rawStart != null && !_isNonNegativeInt(rawStart)) return null;
      if (rawEnd != null && !_isNonNegativeInt(rawEnd)) return null;
      sessionStartMs = rawStart == null ? null : (rawStart as num).toInt();
      sessionEndMs = rawEnd == null ? null : (rawEnd as num).toInt();
      if (sessionStartMs != null &&
          sessionEndMs != null &&
          sessionEndMs < sessionStartMs) {
        return null;
      }
    }

    final rawTaskId = json['activeTaskId'];
    final rawAnchorMs = json['activeTaskAnchorMs'];
    final String? activeTaskId;
    final int? activeTaskAnchorMs;

    if (rawTaskId == null && rawAnchorMs == null) {
      activeTaskId = null;
      activeTaskAnchorMs = null;
    } else if (rawTaskId is String &&
        rawTaskId.isNotEmpty &&
        _isNonNegativeInt(rawAnchorMs)) {
      if (!timerRunning || timerMode != TimerMode.pomodoro) {
        return null;
      }
      activeTaskId = rawTaskId;
      activeTaskAnchorMs = (rawAnchorMs as num).toInt();
    } else {
      return null;
    }

    return RecoveryCheckpoint(
      version: currentVersion,
      revision: (revision as num).toInt(),
      checkpointMs: (checkpointMs as num).toInt(),
      timerMode: timerMode,
      timerRunning: timerRunning,
      cycleCount: (cycleCount as num).toInt(),
      remainingSecondsAtCheckpoint: (remainingSeconds as num).toInt(),
      sessionStartMs: sessionStartMs,
      sessionEndMs: sessionEndMs,
      activeTaskId: activeTaskId,
      activeTaskAnchorMs: activeTaskAnchorMs,
      taskSnapshotRevision: (taskRev as num).toInt(),
      timerSnapshotRevision: (timerRev as num).toInt(),
    );
  }

  static bool _isNonNegativeInt(Object? value) {
    return value is int && value >= 0;
  }

  static bool _isValidModeId(Object? value) {
    return value == TimerMode.pomodoro.id ||
        value == TimerMode.shortBreak.id ||
        value == TimerMode.longBreak.id;
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is RecoveryCheckpoint &&
            other.version == version &&
            other.revision == revision &&
            other.checkpointMs == checkpointMs &&
            other.timerMode == timerMode &&
            other.timerRunning == timerRunning &&
            other.cycleCount == cycleCount &&
            other.remainingSecondsAtCheckpoint ==
                remainingSecondsAtCheckpoint &&
            other.sessionStartMs == sessionStartMs &&
            other.sessionEndMs == sessionEndMs &&
            other.activeTaskId == activeTaskId &&
            other.activeTaskAnchorMs == activeTaskAnchorMs &&
            other.taskSnapshotRevision == taskSnapshotRevision &&
            other.timerSnapshotRevision == timerSnapshotRevision;
  }

  @override
  int get hashCode => Object.hash(
        version,
        revision,
        checkpointMs,
        timerMode,
        timerRunning,
        cycleCount,
        remainingSecondsAtCheckpoint,
        sessionStartMs,
        sessionEndMs,
        activeTaskId,
        activeTaskAnchorMs,
        taskSnapshotRevision,
        timerSnapshotRevision,
      );
}

abstract interface class RecoveryCheckpointRepository {
  /// Returns the latest valid committed [RecoveryCheckpoint], or `null` if
  /// missing, corrupt, or structurally invalid.
  RecoveryCheckpoint? load();

  Future<void> save(RecoveryCheckpoint checkpoint);
}

class SharedPrefsRecoveryCheckpointRepository
    implements RecoveryCheckpointRepository {
  SharedPrefsRecoveryCheckpointRepository(this._prefs);

  static const String storageKey = 'tawt-recovery-checkpoint';

  final SharedPreferences _prefs;
  int _writeRevision = 0;
  Future<void> _saveChain = Future<void>.value();

  @override
  RecoveryCheckpoint? load() {
    final raw = _prefs.getString(storageKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      return RecoveryCheckpoint.tryFromJson(decoded);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> save(RecoveryCheckpoint checkpoint) {
    final encoded = jsonEncode(checkpoint.toJson());
    final writeRev = ++_writeRevision;
    _saveChain = _saveChain.catchError((_) {}).then((_) async {
      if (writeRev != _writeRevision) return;
      await _prefs.setString(storageKey, encoded);
    });
    return _saveChain;
  }
}

/// Strictly ordered 3-step writer ensuring a [RecoveryCheckpoint] is only
/// committed after both its task and timer snapshots have finished persisting.
///
/// Any superseded commit is skipped before writing a stale checkpoint.
class CheckpointCommitter {
  CheckpointCommitter({
    required this.taskRepository,
    required this.timerRepository,
    required this.checkpointRepository,
  });

  final TaskRepository taskRepository;
  final TimerRepository timerRepository;
  final RecoveryCheckpointRepository checkpointRepository;

  int _latestSeq = 0;
  bool _pendingTaskPersist = false;
  Future<void> _chain = Future<void>.value();

  Future<void> commit({
    required TasksSnapshot tasksSnapshot,
    required TimerSnapshot timerSnapshot,
    required RecoveryCheckpoint checkpoint,
    bool persistTasks = true,
  }) {
    final seq = ++_latestSeq;
    if (persistTasks) {
      _pendingTaskPersist = true;
    }
    _chain = _chain.catchError((_) {}).then((_) async {
      if (seq != _latestSeq) return;
      final shouldPersistTasks = persistTasks || _pendingTaskPersist;
      if (shouldPersistTasks) {
        _pendingTaskPersist = false;
        try {
          await taskRepository.save(tasksSnapshot);
        } catch (_) {
          _pendingTaskPersist = true;
          rethrow;
        }
        if (seq != _latestSeq) return;
      }
      await timerRepository.save(
        timerSnapshot.state,
        snapshotRevision: timerSnapshot.snapshotRevision,
      );
      if (seq != _latestSeq) return;
      await checkpointRepository.save(checkpoint);
    });
    return _chain;
  }
}

enum ColdStartRecoveryStatus {
  clean,
  recoveredFromCheckpoint,
  recoveredConservatively,
}

@immutable
class ColdStartRecoveryResult {
  const ColdStartRecoveryResult({
    required this.status,
    required this.tasksSnapshot,
    required this.timerSnapshot,
    required this.checkpointRevision,
    required this.effectiveCutoffMs,
    required this.newlyExpiredTaskIds,
    required this.needsPersist,
    this.nextCheckpoint,
  });

  final ColdStartRecoveryStatus status;
  final TasksSnapshot tasksSnapshot;
  final TimerSnapshot timerSnapshot;
  final int checkpointRevision;
  final int? effectiveCutoffMs;
  final List<String> newlyExpiredTaskIds;
  final bool needsPersist;
  final RecoveryCheckpoint? nextCheckpoint;
}

/// Pure cold-start recovery resolver shared by both timer and task providers.
///
/// Always recovers conservatively: never consumes timer time or credits task
/// focus beyond the single committed [RecoveryCheckpoint.checkpointMs].
abstract final class RecoveryCoordinator {
  static ColdStartRecoveryResult resolve({
    required RecoveryCheckpoint? checkpoint,
    required TasksSnapshot tasksSnapshot,
    required TimerSnapshot? timerSnapshot,
    required Settings settings,
    required int nowMs,
  }) {
    final rawTimer = timerSnapshot?.state;
    final currentTaskRev = tasksSnapshot.snapshotRevision;
    final currentTimerRev = timerSnapshot?.snapshotRevision ?? 0;

    if (checkpoint == null ||
        checkpoint.taskSnapshotRevision > currentTaskRev ||
        checkpoint.timerSnapshotRevision > currentTimerRev) {
      return _resolveConservativeFallback(
        tasksSnapshot: tasksSnapshot,
        rawTimer: rawTimer,
        settings: settings,
        currentTaskRev: currentTaskRev,
        currentTimerRev: currentTimerRev,
        checkpointRevision: checkpoint?.revision ?? 0,
        nowMs: nowMs,
      );
    }

    final validCheckpoint = checkpoint;

    if (validCheckpoint.timerRunning) {
      final sessionEndMs = validCheckpoint.sessionEndMs;
      if (sessionEndMs == null) {
        return _resolveConservativeFallback(
          tasksSnapshot: tasksSnapshot,
          rawTimer: rawTimer,
          settings: settings,
          currentTaskRev: currentTaskRev,
          currentTimerRev: currentTimerRev,
          checkpointRevision: validCheckpoint.revision,
          nowMs: nowMs,
        );
      }
      final effectiveCutoffMs =
          math.min(validCheckpoint.checkpointMs, sessionEndMs);

      final fullDuration =
          TimerEngine.durationMinutesFor(validCheckpoint.timerMode, settings) *
              60;
      final remainingSeconds = _computeRemainingSeconds(
        sessionEndMs: sessionEndMs,
        cutoffMs: effectiveCutoffMs,
        fullDuration: fullDuration,
      );

      final restoredTimer = TimerState(
        mode: validCheckpoint.timerMode,
        remainingSeconds: remainingSeconds,
        running: false,
        cycleCount: validCheckpoint.cycleCount,
      );

      final recoveryTasks = _recoverTasksUpToCutoff(
        tasksSnapshot: tasksSnapshot,
        timerMode: validCheckpoint.timerMode,
        settings: settings,
        cutoffMs: effectiveCutoffMs,
      );

      final nextTaskRev = currentTaskRev + 1;
      final nextTimerRev = currentTimerRev + 1;
      final nextCheckpointRev = validCheckpoint.revision + 1;

      final nextTasksSnapshot = TasksSnapshot(
        tasks: recoveryTasks.tasks,
        activeIntervalTaskId: null,
        activeIntervalStartMs: null,
        snapshotRevision: nextTaskRev,
      );
      final nextTimerSnapshot = TimerSnapshot(
        state: restoredTimer,
        snapshotRevision: nextTimerRev,
      );
      final nextCheckpoint = RecoveryCheckpoint(
        revision: nextCheckpointRev,
        checkpointMs: effectiveCutoffMs,
        timerMode: restoredTimer.mode,
        timerRunning: false,
        cycleCount: restoredTimer.cycleCount,
        remainingSecondsAtCheckpoint: restoredTimer.remainingSeconds,
        taskSnapshotRevision: nextTaskRev,
        timerSnapshotRevision: nextTimerRev,
      );

      return ColdStartRecoveryResult(
        status: ColdStartRecoveryStatus.recoveredFromCheckpoint,
        tasksSnapshot: nextTasksSnapshot,
        timerSnapshot: nextTimerSnapshot,
        checkpointRevision: nextCheckpointRev,
        effectiveCutoffMs: effectiveCutoffMs,
        newlyExpiredTaskIds: recoveryTasks.newlyExpiredTaskIds,
        needsPersist: true,
        nextCheckpoint: nextCheckpoint,
      );
    }

    // Valid paused checkpoint. Prefer the conservative paused timer state even
    // if rawTimer still looks running from a mid-write crash.
    final fullDuration =
        TimerEngine.durationMinutesFor(validCheckpoint.timerMode, settings) *
            60;
    final pausedRemaining = validCheckpoint.remainingSecondsAtCheckpoint
        .clamp(0, 90 * 60);
    final restoredTimer = TimerState(
      mode: validCheckpoint.timerMode,
      remainingSeconds: pausedRemaining > 0 ? pausedRemaining : fullDuration,
      running: false,
      cycleCount: validCheckpoint.cycleCount,
    );

    final hadStaleAnchor = tasksSnapshot.activeIntervalTaskId != null ||
        tasksSnapshot.activeIntervalStartMs != null;
    final hadRunningRawTimer = rawTimer?.running ?? false;

    if (!hadStaleAnchor && !hadRunningRawTimer) {
      return ColdStartRecoveryResult(
        status: ColdStartRecoveryStatus.clean,
        tasksSnapshot: TasksSnapshot(
          tasks: tasksSnapshot.tasks,
          snapshotRevision: currentTaskRev,
        ),
        timerSnapshot: TimerSnapshot(
          state: rawTimer != null
              ? rawTimer.copyWith(
                  running: false,
                  startTimestampMs: () => null,
                  endTimestampMs: () => null,
                )
              : restoredTimer,
          snapshotRevision: currentTimerRev,
        ),
        checkpointRevision: validCheckpoint.revision,
        effectiveCutoffMs: validCheckpoint.checkpointMs,
        newlyExpiredTaskIds: const [],
        needsPersist: false,
      );
    }

    final nextTaskRev = hadStaleAnchor ? currentTaskRev + 1 : currentTaskRev;
    final nextTimerRev = hadRunningRawTimer ? currentTimerRev + 1 : currentTimerRev;
    final nextCheckpointRev = validCheckpoint.revision + 1;

    final nextTasksSnapshot = TasksSnapshot(
      tasks: tasksSnapshot.tasks,
      snapshotRevision: nextTaskRev,
    );
    final nextTimerSnapshot = TimerSnapshot(
      state: restoredTimer,
      snapshotRevision: nextTimerRev,
    );
    final nextCheckpoint = RecoveryCheckpoint(
      revision: nextCheckpointRev,
      checkpointMs: validCheckpoint.checkpointMs,
      timerMode: restoredTimer.mode,
      timerRunning: false,
      cycleCount: restoredTimer.cycleCount,
      remainingSecondsAtCheckpoint: restoredTimer.remainingSeconds,
      taskSnapshotRevision: nextTaskRev,
      timerSnapshotRevision: nextTimerRev,
    );

    return ColdStartRecoveryResult(
      status: ColdStartRecoveryStatus.recoveredFromCheckpoint,
      tasksSnapshot: nextTasksSnapshot,
      timerSnapshot: nextTimerSnapshot,
      checkpointRevision: nextCheckpointRev,
      effectiveCutoffMs: validCheckpoint.checkpointMs,
      newlyExpiredTaskIds: const [],
      needsPersist: true,
      nextCheckpoint: nextCheckpoint,
    );
  }

  static ColdStartRecoveryResult _resolveConservativeFallback({
    required TasksSnapshot tasksSnapshot,
    required TimerState? rawTimer,
    required Settings settings,
    required int currentTaskRev,
    required int currentTimerRev,
    required int checkpointRevision,
    required int nowMs,
  }) {
    final restoredMode = rawTimer?.mode ?? TimerMode.pomodoro;
    final fullDuration =
        TimerEngine.durationMinutesFor(restoredMode, settings) * 60;
    final rawRemaining = rawTimer?.remainingSeconds ?? fullDuration;
    final safeRemaining =
        rawRemaining > 0 ? rawRemaining.clamp(0, 90 * 60) : fullDuration;

    // Conservative fallback: never consume wall-clock time or invent task focus
    // when no valid consistent checkpoint is available.
    final restoredTimer = TimerState(
      mode: restoredMode,
      remainingSeconds: safeRemaining,
      running: false,
      cycleCount: rawTimer?.cycleCount ?? 0,
    );

    final hadAnyDirtyState = (rawTimer?.running ?? false) ||
        tasksSnapshot.activeIntervalTaskId != null ||
        tasksSnapshot.activeIntervalStartMs != null;

    if (!hadAnyDirtyState && rawTimer == null && tasksSnapshot.tasks.isEmpty) {
      return ColdStartRecoveryResult(
        status: ColdStartRecoveryStatus.clean,
        tasksSnapshot: TasksSnapshot(
          tasks: tasksSnapshot.tasks,
          snapshotRevision: currentTaskRev,
        ),
        timerSnapshot: TimerSnapshot(
          state: restoredTimer,
          snapshotRevision: currentTimerRev,
        ),
        checkpointRevision: checkpointRevision,
        effectiveCutoffMs: null,
        newlyExpiredTaskIds: const [],
        needsPersist: false,
      );
    }

    final nextTaskRev = currentTaskRev + 1;
    final nextTimerRev = currentTimerRev + 1;
    final nextCheckpointRev = checkpointRevision + 1;

    final nextTasksSnapshot = TasksSnapshot(
      tasks: tasksSnapshot.tasks,
      activeIntervalTaskId: null,
      activeIntervalStartMs: null,
      snapshotRevision: nextTaskRev,
    );
    final nextTimerSnapshot = TimerSnapshot(
      state: restoredTimer,
      snapshotRevision: nextTimerRev,
    );
    final nextCheckpoint = RecoveryCheckpoint(
      revision: nextCheckpointRev,
      checkpointMs: nowMs,
      timerMode: restoredTimer.mode,
      timerRunning: false,
      cycleCount: restoredTimer.cycleCount,
      remainingSecondsAtCheckpoint: restoredTimer.remainingSeconds,
      taskSnapshotRevision: nextTaskRev,
      timerSnapshotRevision: nextTimerRev,
    );

    return ColdStartRecoveryResult(
      status: ColdStartRecoveryStatus.recoveredConservatively,
      tasksSnapshot: nextTasksSnapshot,
      timerSnapshot: nextTimerSnapshot,
      checkpointRevision: nextCheckpointRev,
      effectiveCutoffMs: null,
      newlyExpiredTaskIds: const [],
      needsPersist: true,
      nextCheckpoint: nextCheckpoint,
    );
  }

  static ({List<Task> tasks, List<String> newlyExpiredTaskIds})
      _recoverTasksUpToCutoff({
    required TasksSnapshot tasksSnapshot,
    required TimerMode timerMode,
    required Settings settings,
    required int cutoffMs,
  }) {
    final anchorTaskId = tasksSnapshot.activeIntervalTaskId;
    final anchorStartMs = tasksSnapshot.activeIntervalStartMs;

    if (timerMode != TimerMode.pomodoro ||
        anchorTaskId == null ||
        anchorStartMs == null) {
      return (tasks: tasksSnapshot.tasks, newlyExpiredTaskIds: const []);
    }

    // If the task snapshot was already flushed at or past the committed
    // checkpoint cutoff, never credit again.
    if (anchorStartMs >= cutoffMs) {
      return (tasks: tasksSnapshot.tasks, newlyExpiredTaskIds: const []);
    }

    final pending = [...tasksSnapshot.tasks]
      ..sort((a, b) => a.priority.compareTo(b.priority));
    final activeQueue =
        pending.where((t) => t.status == TaskStatus.active).toList();

    if (activeQueue.isEmpty || activeQueue.first.id != anchorTaskId) {
      return (tasks: tasksSnapshot.tasks, newlyExpiredTaskIds: const []);
    }

    final result = TaskTiming.applyTimestamps(
      activeQueue:
          activeQueue.map((t) => t.toTimingEntry()).toList(growable: false),
      mode: settings.taskTimerMode,
      autoAdvanceTask: settings.autoAdvanceTask,
      anchorMs: anchorStartMs,
      nowMs: cutoffMs,
    );

    final completedById = <String, TaskTimingEntry>{
      for (final entry in result.completedTasks) entry.id: entry,
    };
    final updatedById = <String, TaskTimingEntry>{
      for (final entry in result.updatedQueue) entry.id: entry,
    };

    final updatedTasks = tasksSnapshot.tasks.map((task) {
      final completed = completedById[task.id];
      if (completed != null) {
        return task.copyWith(
          focusedMs: completed.normalizedFocusedMs,
          status: TaskStatus.completed,
          completedAtMs: () => cutoffMs,
          updatedAtMs: () => cutoffMs,
        );
      }

      final updated = updatedById[task.id];
      if (updated != null && updated.normalizedFocusedMs != task.focusedMs) {
        return task.copyWith(
          focusedMs: updated.normalizedFocusedMs,
          updatedAtMs: () => cutoffMs,
        );
      }

      return task;
    }).toList(growable: false);

    return (
      tasks: updatedTasks,
      newlyExpiredTaskIds: result.newlyExpiredTaskIds,
    );
  }

  static int _computeRemainingSeconds({
    required int sessionEndMs,
    required int cutoffMs,
    required int fullDuration,
  }) {
    final diffMs = sessionEndMs - cutoffMs;
    if (diffMs <= 0) return fullDuration;
    final remaining = diffMs ~/ 1000;
    return remaining > 0 ? remaining.clamp(0, 90 * 60) : fullDuration;
  }
}
