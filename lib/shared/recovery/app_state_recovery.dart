import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../core/constants/app_constants.dart';
import '../../features/settings/domain/settings.dart';
import '../../features/tasks/data/task_repository_impl.dart';
import '../../features/tasks/domain/task.dart';
import '../../features/tasks/domain/task_timing.dart';
import '../../features/timer/data/timer_repository.dart';
import '../../features/timer/domain/timer_mode.dart';
import '../../features/timer/domain/timer_state.dart';
import 'app_state_store.dart';
import 'persisted_app_state.dart';
import 'recovery_checkpoint.dart';

enum RecoveryOutcome {
  initializedEmpty,
  cleanPaused,
  recoveredFromRunningAggregate,
  migratedFromV2Aggregate,
  migratedPrePhase1,
  migratedFromValidPhase1Checkpoint,
  migratedConservativelyFromMismatchedPhase1,
  recoveredFromCorruptAggregateWithV2Fallback,
  recoveredFromCorruptAggregateWithLegacyTasks,
  recoveredFromCorruptAggregateClean,
}

/// Raw legacy payloads inspected read-only during migration or corrupt
/// aggregate fallback. Legacy keys are never modified or deleted here.
@immutable
final class LegacyPersistedData {
  const LegacyPersistedData({
    this.rawV2AggregateJson,
    this.rawTasksJson,
    this.rawTimerJson,
    this.rawCheckpointJson,
  });

  factory LegacyPersistedData.fromBackend(KeyValueStorageBackend backend) {
    return LegacyPersistedData(
      rawV2AggregateJson: backend.readString(PersistedAppState.v2StorageKey),
      rawTasksJson: backend.readString(SharedPrefsTaskRepository.storageKey),
      rawTimerJson: backend.readString(SharedPrefsTimerRepository.storageKey),
      rawCheckpointJson:
          backend.readString(SharedPrefsRecoveryCheckpointRepository.storageKey),
    );
  }

  final String? rawV2AggregateJson;
  final String? rawTasksJson;
  final String? rawTimerJson;
  final String? rawCheckpointJson;

  bool get hasAnyData =>
      _isNonEmpty(rawV2AggregateJson) ||
      _isNonEmpty(rawTasksJson) ||
      _isNonEmpty(rawTimerJson) ||
      _isNonEmpty(rawCheckpointJson);
}

@immutable
final class AppStateRecoveryResolution {
  AppStateRecoveryResolution({
    required this.outcome,
    required this.state,
    required this.effectiveCutoffMs,
    required List<String> newlyExpiredTaskIds,
    required this.needsPersist,
    this.diagnostics,
  }) : newlyExpiredTaskIds = List<String>.unmodifiable(newlyExpiredTaskIds);

  final RecoveryOutcome outcome;
  final PersistedAppState state;

  /// Shared cutoff used to recover both timer remaining time and task focused
  /// time when recovering from a valid running aggregate or matching Phase 1
  /// checkpoint. `null` for paused, empty, or conservative fallback paths.
  final int? effectiveCutoffMs;
  final List<String> newlyExpiredTaskIds;
  final bool needsPersist;
  final String? diagnostics;

  AppStateRecoveryResolution copyWith({
    PersistedAppState? state,
    bool? needsPersist,
  }) {
    return AppStateRecoveryResolution(
      outcome: outcome,
      state: state ?? this.state,
      effectiveCutoffMs: effectiveCutoffMs,
      newlyExpiredTaskIds: newlyExpiredTaskIds,
      needsPersist: needsPersist ?? this.needsPersist,
      diagnostics: diagnostics,
    );
  }
}

/// Pure, side-effect-free cold-start recovery and legacy migration resolver for
/// [PersistedAppState].
///
/// Guarantees:
/// - Timer and task accounting always share a single `effectiveCutoffMs`.
/// - Expired sessions (`diffMs <= 0`) recover paused at `00:00` with their
///   original mode and cycle count — never silently inventing a new session.
/// - Positive sub-second remaining durations ceil up to `1` second rather than
///   truncating to `0`.
/// - Legacy Phase 1 running checkpoints are only trusted on exact task revision,
///   timer revision, and active-interval anchor agreement.
abstract final class AppStateRecoveryResolver {
  /// Converts remaining milliseconds to whole display seconds using ceiling
  /// rounding for positive values so `400 ms` becomes `1` second and `0 ms`
  /// stays `0` seconds.
  static int remainingSecondsFromMs(int diffMs) {
    if (diffMs <= 0) return 0;
    final ceilSeconds = (diffMs + 999) ~/ 1000;
    return ceilSeconds.clamp(0, maxPersistedRemainingSeconds);
  }

  /// Resolves the deterministic cold-start state from the loaded aggregate and
  /// any available legacy payloads without mutating storage.
  static AppStateRecoveryResolution resolve({
    required AppStateLoadResult aggregateLoad,
    required LegacyPersistedData legacyData,
    required Settings settings,
  }) {
    if (aggregateLoad.isFound) {
      return _resolveFromValidAggregate(
        aggregate: aggregateLoad.state!,
        settings: settings,
      );
    }

    if (aggregateLoad.isCorrupt) {
      return _resolveFromCorruptAggregate(
        legacyData: legacyData,
        settings: settings,
      );
    }

    if (!legacyData.hasAnyData) {
      return AppStateRecoveryResolution(
        outcome: RecoveryOutcome.initializedEmpty,
        state: PersistedAppState.initial(
          pomodoroMinutes: settings.pomodoroLength,
        ),
        effectiveCutoffMs: null,
        newlyExpiredTaskIds: const <String>[],
        needsPersist: false,
      );
    }

    final migratedV2 = _parseLegacyV2Aggregate(legacyData.rawV2AggregateJson);
    if (migratedV2 != null) {
      return _migrateFromV2(
        v2Aggregate: migratedV2,
        settings: settings,
      );
    }

    return _migrateFromLegacy(
      legacyData: legacyData,
      settings: settings,
    );
  }

  /// Resolves cold-start recovery and persists the resulting aggregate inside
  /// [store]'s exclusive lock so recovery cannot race with concurrent
  /// mutations. Propagates any storage failure so callers can never mistake a
  /// failed recovery write for a successful recovery.
  static Future<AppStateRecoveryResolution> recoverAndPersist({
    required AppStateStore store,
    required KeyValueStorageBackend legacyBackend,
    required Settings settings,
  }) async {
    AppStateRecoveryResolution? captured;
    final persisted = await store.recover((loaded) {
      final resolution = resolve(
        aggregateLoad: loaded,
        legacyData: LegacyPersistedData.fromBackend(legacyBackend),
        settings: settings,
      );
      captured = resolution;
      return resolution.needsPersist ? resolution.state : null;
    });

    final resolution = captured!;
    if (persisted == null) {
      return resolution;
    }

    return resolution.copyWith(
      state: persisted,
      needsPersist: false,
    );
  }

  /// Pure helper that conservatively pauses a running [aggregate] at
  /// `min(checkpointMs, sessionEndMs)`, sharing that cutoff between timer
  /// remaining seconds and task focus accounting while strictly preserving all
  /// four v3 background-recovery fields (`activePlanGeneration`,
  /// `cancelledThroughPlanGeneration`, `lastTaskEventSeq`, `lastTimerEventSeq`).
  static ({
    PersistedAppState state,
    int? effectiveCutoffMs,
    List<String> newlyExpiredTaskIds,
    String? diagnostics,
  }) conservativePauseFromAggregate({
    required PersistedAppState aggregate,
    required Settings settings,
    int? revisionOverride,
  }) {
    final nextRevision = revisionOverride ?? (aggregate.revision + 1);

    if (!aggregate.timer.isRunning) {
      return (
        state: aggregate.copyWith(
          schemaVersion: PersistedAppState.currentSchemaVersion,
          revision: nextRevision,
          checkpointMs: () => null,
          activeInterval: () => null,
          timer: aggregate.timer.copyWith(
            isRunning: false,
            sessionStartMs: () => null,
            sessionEndMs: () => null,
          ),
        ),
        effectiveCutoffMs: null,
        newlyExpiredTaskIds: const <String>[],
        diagnostics: null,
      );
    }

    final checkpointMs = aggregate.checkpointMs;
    final sessionEndMs = aggregate.timer.sessionEndMs;
    if (checkpointMs == null || sessionEndMs == null) {
      // Defensive guard against in-memory unvalidated instances.
      final paused = aggregate.copyWith(
        schemaVersion: PersistedAppState.currentSchemaVersion,
        revision: nextRevision,
        checkpointMs: () => null,
        activeInterval: () => null,
        timer: aggregate.timer.copyWith(
          isRunning: false,
          sessionStartMs: () => null,
          sessionEndMs: () => null,
        ),
      );
      return (
        state: paused,
        effectiveCutoffMs: null,
        newlyExpiredTaskIds: const <String>[],
        diagnostics: 'Running aggregate lacked checkpointMs or sessionEndMs',
      );
    }

    final effectiveCutoffMs = math.min(checkpointMs, sessionEndMs);
    final remainingSeconds =
        remainingSecondsFromMs(sessionEndMs - effectiveCutoffMs);

    final taskRecovery = _recoverTasksUpToCutoff(
      tasks: aggregate.tasks,
      activeInterval: aggregate.activeInterval,
      timerMode: aggregate.timer.mode,
      settings: settings,
      cutoffMs: effectiveCutoffMs,
    );

    final recoveredState = aggregate.copyWith(
      schemaVersion: PersistedAppState.currentSchemaVersion,
      revision: nextRevision,
      checkpointMs: () => null,
      tasks: taskRecovery.tasks,
      activeInterval: () => null,
      timer: PersistedTimerRecord(
        mode: aggregate.timer.mode,
        isRunning: false,
        cycleCount: aggregate.timer.cycleCount,
        remainingSeconds: remainingSeconds,
      ),
    );

    return (
      state: recoveredState,
      effectiveCutoffMs: effectiveCutoffMs,
      newlyExpiredTaskIds: taskRecovery.newlyExpiredTaskIds,
      diagnostics: null,
    );
  }

  static AppStateRecoveryResolution _resolveFromValidAggregate({
    required PersistedAppState aggregate,
    required Settings settings,
  }) {
    if (!aggregate.timer.isRunning) {
      return AppStateRecoveryResolution(
        outcome: RecoveryOutcome.cleanPaused,
        state: aggregate,
        effectiveCutoffMs: null,
        newlyExpiredTaskIds: const <String>[],
        needsPersist: false,
      );
    }

    final paused = conservativePauseFromAggregate(
      aggregate: aggregate,
      settings: settings,
    );

    return AppStateRecoveryResolution(
      outcome: RecoveryOutcome.recoveredFromRunningAggregate,
      state: paused.state,
      effectiveCutoffMs: paused.effectiveCutoffMs,
      newlyExpiredTaskIds: paused.newlyExpiredTaskIds,
      needsPersist: true,
      diagnostics: paused.diagnostics,
    );
  }

  static AppStateRecoveryResolution _migrateFromV2({
    required PersistedAppState v2Aggregate,
    required Settings settings,
  }) {
    final paused = conservativePauseFromAggregate(
      aggregate: v2Aggregate,
      settings: settings,
      revisionOverride: math.max(v2Aggregate.revision + 1, 1),
    );

    return AppStateRecoveryResolution(
      outcome: RecoveryOutcome.migratedFromV2Aggregate,
      state: paused.state,
      effectiveCutoffMs: paused.effectiveCutoffMs,
      newlyExpiredTaskIds: paused.newlyExpiredTaskIds,
      needsPersist: true,
      diagnostics: paused.diagnostics,
    );
  }

  static AppStateRecoveryResolution _resolveFromCorruptAggregate({
    required LegacyPersistedData legacyData,
    required Settings settings,
  }) {
    final v2Fallback = _parseLegacyV2Aggregate(legacyData.rawV2AggregateJson);
    if (v2Fallback != null) {
      final paused = conservativePauseFromAggregate(
        aggregate: v2Fallback,
        settings: settings,
        revisionOverride: math.max(v2Fallback.revision + 1, 1),
      );
      return AppStateRecoveryResolution(
        outcome: RecoveryOutcome.recoveredFromCorruptAggregateWithV2Fallback,
        state: paused.state,
        effectiveCutoffMs: paused.effectiveCutoffMs,
        newlyExpiredTaskIds: paused.newlyExpiredTaskIds,
        needsPersist: true,
        diagnostics:
            'v3 aggregate corrupt; recovered conservatively from valid read-only tawt-state-v2',
      );
    }

    final legacyTasks = _parseLegacyTasks(legacyData.rawTasksJson);
    final legacyTimer = _parseLegacyTimer(legacyData.rawTimerJson);

    final safeTimer = _conservativePausedTimer(
      legacyTimer?.state,
      settings: settings,
    );

    final rescuedTasks = legacyTasks?.tasks ?? const <Task>[];
    final hasValidLegacyTasks = legacyTasks != null;

    final recoveredState = PersistedAppState(
      revision: 1,
      checkpointMs: null,
      tasks: rescuedTasks,
      activeInterval: null,
      timer: safeTimer,
    );

    return AppStateRecoveryResolution(
      outcome: hasValidLegacyTasks
          ? RecoveryOutcome.recoveredFromCorruptAggregateWithLegacyTasks
          : RecoveryOutcome.recoveredFromCorruptAggregateClean,
      state: recoveredState,
      effectiveCutoffMs: null,
      newlyExpiredTaskIds: const <String>[],
      needsPersist: true,
      diagnostics: hasValidLegacyTasks
          ? 'Aggregate corrupt; rescued persisted legacy tasks without adding unverified focus time'
          : 'Aggregate corrupt; no valid legacy task list available',
    );
  }

  static AppStateRecoveryResolution _migrateFromLegacy({
    required LegacyPersistedData legacyData,
    required Settings settings,
  }) {
    final legacyTasks = _parseLegacyTasks(legacyData.rawTasksJson);
    final legacyTimer = _parseLegacyTimer(legacyData.rawTimerJson);
    final hasCheckpointPayload = _isNonEmpty(legacyData.rawCheckpointJson);

    if (!hasCheckpointPayload) {
      // Pre-Phase-1 migration: conservative, paused, zero invented focus time.
      final migratedState = PersistedAppState(
        revision: 1,
        checkpointMs: null,
        tasks: legacyTasks?.tasks ?? const <Task>[],
        activeInterval: null,
        timer: _conservativePausedTimer(
          legacyTimer?.state,
          settings: settings,
        ),
      );
      return AppStateRecoveryResolution(
        outcome: RecoveryOutcome.migratedPrePhase1,
        state: migratedState,
        effectiveCutoffMs: null,
        newlyExpiredTaskIds: const <String>[],
        needsPersist: true,
      );
    }

    final checkpoint = _parseLegacyCheckpoint(legacyData.rawCheckpointJson);
    final exactMatch = _validatePhase1Match(
      checkpoint: checkpoint,
      legacyTasks: legacyTasks,
      legacyTimer: legacyTimer,
    );

    if (!exactMatch.isTrusted) {
      final migratedState = PersistedAppState(
        revision: 1,
        checkpointMs: null,
        tasks: legacyTasks?.tasks ?? const <Task>[],
        activeInterval: null,
        timer: _conservativePausedTimer(
          legacyTimer?.state,
          settings: settings,
        ),
      );
      return AppStateRecoveryResolution(
        outcome: RecoveryOutcome.migratedConservativelyFromMismatchedPhase1,
        state: migratedState,
        effectiveCutoffMs: null,
        newlyExpiredTaskIds: const <String>[],
        needsPersist: true,
        diagnostics: exactMatch.reason,
      );
    }

    final validCheckpoint = checkpoint!;
    final validTasks = legacyTasks!;

    if (!validCheckpoint.timerRunning) {
      final safeRemaining = validCheckpoint.remainingSecondsAtCheckpoint
          .clamp(0, maxPersistedRemainingSeconds);
      final migratedState = PersistedAppState(
        revision: 1,
        checkpointMs: null,
        tasks: validTasks.tasks,
        activeInterval: null,
        timer: PersistedTimerRecord(
          mode: validCheckpoint.timerMode,
          isRunning: false,
          cycleCount: validCheckpoint.cycleCount,
          remainingSeconds: safeRemaining,
        ),
      );
      return AppStateRecoveryResolution(
        outcome: RecoveryOutcome.migratedFromValidPhase1Checkpoint,
        state: migratedState,
        effectiveCutoffMs: null,
        newlyExpiredTaskIds: const <String>[],
        needsPersist: true,
      );
    }

    final sessionEndMs = validCheckpoint.sessionEndMs!;
    final effectiveCutoffMs =
        math.min(validCheckpoint.checkpointMs, sessionEndMs);
    final remainingSeconds =
        remainingSecondsFromMs(sessionEndMs - effectiveCutoffMs);

    final interval = (validCheckpoint.activeTaskId != null &&
            validCheckpoint.activeTaskAnchorMs != null)
        ? ActiveIntervalRecord(
            taskId: validCheckpoint.activeTaskId!,
            anchorMs: validCheckpoint.activeTaskAnchorMs!,
          )
        : null;

    final taskRecovery = _recoverTasksUpToCutoff(
      tasks: validTasks.tasks,
      activeInterval: interval,
      timerMode: validCheckpoint.timerMode,
      settings: settings,
      cutoffMs: effectiveCutoffMs,
    );

    final migratedState = PersistedAppState(
      revision: 1,
      checkpointMs: null,
      tasks: taskRecovery.tasks,
      activeInterval: null,
      timer: PersistedTimerRecord(
        mode: validCheckpoint.timerMode,
        isRunning: false,
        cycleCount: validCheckpoint.cycleCount,
        remainingSeconds: remainingSeconds,
      ),
    );

    return AppStateRecoveryResolution(
      outcome: RecoveryOutcome.migratedFromValidPhase1Checkpoint,
      state: migratedState,
      effectiveCutoffMs: effectiveCutoffMs,
      newlyExpiredTaskIds: taskRecovery.newlyExpiredTaskIds,
      needsPersist: true,
    );
  }

  static ({bool isTrusted, String? reason}) _validatePhase1Match({
    required RecoveryCheckpoint? checkpoint,
    required _ParsedLegacyTasks? legacyTasks,
    required _ParsedLegacyTimer? legacyTimer,
  }) {
    if (checkpoint == null) {
      return (isTrusted: false, reason: 'Legacy RecoveryCheckpoint corrupt');
    }
    if (legacyTasks == null) {
      return (isTrusted: false, reason: 'Legacy tasks snapshot missing/corrupt');
    }
    if (legacyTimer == null) {
      return (isTrusted: false, reason: 'Legacy timer snapshot missing/corrupt');
    }
    if (checkpoint.taskSnapshotRevision != legacyTasks.snapshotRevision) {
      return (
        isTrusted: false,
        reason: 'Task snapshot revision mismatch '
            '(checkpoint=${checkpoint.taskSnapshotRevision}, '
            'tasks=${legacyTasks.snapshotRevision})',
      );
    }
    if (checkpoint.timerSnapshotRevision != legacyTimer.snapshotRevision) {
      return (
        isTrusted: false,
        reason: 'Timer snapshot revision mismatch '
            '(checkpoint=${checkpoint.timerSnapshotRevision}, '
            'timer=${legacyTimer.snapshotRevision})',
      );
    }
    if (legacyTasks.hadMalformedAnchor) {
      return (
        isTrusted: false,
        reason: 'Legacy tasks snapshot had a partial/malformed active anchor',
      );
    }
    if (checkpoint.activeTaskId != legacyTasks.activeIntervalTaskId ||
        checkpoint.activeTaskAnchorMs != legacyTasks.activeIntervalStartMs) {
      return (
        isTrusted: false,
        reason: 'Active interval anchor mismatch between checkpoint and tasks',
      );
    }
    if (checkpoint.timerMode != legacyTimer.state.mode ||
        checkpoint.cycleCount != legacyTimer.state.cycleCount) {
      return (
        isTrusted: false,
        reason: 'Timer mode or cycleCount mismatch between checkpoint and timer',
      );
    }

    if (checkpoint.timerRunning) {
      if (!legacyTimer.state.running) {
        return (
          isTrusted: false,
          reason:
              'Running Phase 1 checkpoint disagrees with paused timer snapshot',
        );
      }
      final startMs = checkpoint.sessionStartMs;
      final endMs = checkpoint.sessionEndMs;
      if (startMs == null || endMs == null) {
        return (
          isTrusted: false,
          reason: 'Running Phase 1 checkpoint missing session timestamps',
        );
      }
      if (startMs < 0 || endMs < 0 || endMs < startMs) {
        return (
          isTrusted: false,
          reason: 'Running Phase 1 checkpoint has invalid session timestamps',
        );
      }
      final timerStartMs = legacyTimer.state.startTimestampMs;
      final timerEndMs = legacyTimer.state.endTimestampMs;
      if (timerStartMs == null || timerEndMs == null) {
        return (
          isTrusted: false,
          reason: 'Legacy running timer snapshot missing session timestamps',
        );
      }
      if (timerStartMs < 0 || timerEndMs < 0 || timerEndMs < timerStartMs) {
        return (
          isTrusted: false,
          reason: 'Legacy running timer snapshot has invalid session timestamps',
        );
      }
      if (startMs != timerStartMs || endMs != timerEndMs) {
        return (
          isTrusted: false,
          reason: 'Session timestamp mismatch between checkpoint and timer '
              '(checkpoint=[$startMs, $endMs], '
              'timer=[$timerStartMs, $timerEndMs])',
        );
      }
      if (checkpoint.activeTaskId != null &&
          checkpoint.activeTaskAnchorMs != null) {
        final anchorMs = checkpoint.activeTaskAnchorMs!;
        if (anchorMs < startMs || anchorMs > checkpoint.checkpointMs) {
          return (
            isTrusted: false,
            reason:
                'Phase 1 active anchor timestamp outside session/checkpoint bounds',
          );
        }
        final pending = _pendingTasksFrom(legacyTasks.tasks);
        if (pending.isEmpty || pending.first.id != checkpoint.activeTaskId) {
          return (
            isTrusted: false,
            reason: 'Phase 1 active anchor does not match first active task',
          );
        }
      }
    } else if (legacyTimer.state.running) {
      return (
        isTrusted: false,
        reason: 'Paused Phase 1 checkpoint disagrees with running timer snapshot',
      );
    }

    return (isTrusted: true, reason: null);
  }

  static PersistedTimerRecord _conservativePausedTimer(
    TimerState? rawTimer, {
    required Settings settings,
  }) {
    if (rawTimer == null) {
      final safeMinutes = settings.pomodoroLength.clamp(
        AppConstants.minDurationMinutes,
        AppConstants.maxDurationMinutes,
      );
      return PersistedTimerRecord(
        mode: TimerMode.pomodoro,
        isRunning: false,
        cycleCount: 0,
        remainingSeconds: safeMinutes * 60,
      );
    }

    final safeCycleCount = rawTimer.cycleCount < 0 ? 0 : rawTimer.cycleCount;
    // Preserve exact 0 remaining instead of silently substituting fullDuration.
    final safeRemaining =
        rawTimer.remainingSeconds.clamp(0, maxPersistedRemainingSeconds);

    return PersistedTimerRecord(
      mode: rawTimer.mode,
      isRunning: false,
      cycleCount: safeCycleCount,
      remainingSeconds: safeRemaining,
    );
  }

  /// Pure shared helper that applies elapsed focus time between
  /// [activeInterval.anchorMs] and [cutoffMs] using [TaskTiming.applyTimestamps].
  ///
  /// Returns unchanged [tasks] when not in Pomodoro mode, when
  /// [activeInterval] is `null`, or when `activeInterval.anchorMs >= cutoffMs`.
  static ({List<Task> tasks, List<String> newlyExpiredTaskIds})
      recoverTasksUpToCutoff({
    required List<Task> tasks,
    required ActiveIntervalRecord? activeInterval,
    required TimerMode timerMode,
    required Settings settings,
    required int cutoffMs,
  }) =>
          _recoverTasksUpToCutoff(
            tasks: tasks,
            activeInterval: activeInterval,
            timerMode: timerMode,
            settings: settings,
            cutoffMs: cutoffMs,
          );

  static ({List<Task> tasks, List<String> newlyExpiredTaskIds})
      _recoverTasksUpToCutoff({
    required List<Task> tasks,
    required ActiveIntervalRecord? activeInterval,
    required TimerMode timerMode,
    required Settings settings,
    required int cutoffMs,
  }) {
    if (timerMode != TimerMode.pomodoro || activeInterval == null) {
      return (tasks: tasks, newlyExpiredTaskIds: const <String>[]);
    }
    if (activeInterval.anchorMs >= cutoffMs) {
      return (tasks: tasks, newlyExpiredTaskIds: const <String>[]);
    }

    final activeQueue = _pendingTasksFrom(tasks);
    if (activeQueue.isEmpty || activeQueue.first.id != activeInterval.taskId) {
      return (tasks: tasks, newlyExpiredTaskIds: const <String>[]);
    }

    final result = TaskTiming.applyTimestamps(
      activeQueue:
          activeQueue.map((t) => t.toTimingEntry()).toList(growable: false),
      mode: settings.taskTimerMode,
      autoAdvanceTask: settings.autoAdvanceTask,
      anchorMs: activeInterval.anchorMs,
      nowMs: cutoffMs,
    );

    final completedById = <String, TaskTimingEntry>{
      for (final entry in result.completedTasks) entry.id: entry,
    };
    final updatedById = <String, TaskTimingEntry>{
      for (final entry in result.updatedQueue) entry.id: entry,
    };

    final updatedTasks = tasks.map((task) {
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

  static PersistedAppState? _parseLegacyV2Aggregate(String? raw) {
    if (!_isNonEmpty(raw)) return null;
    try {
      final decoded = jsonDecode(raw!);
      return PersistedAppState.tryFromV2Json(decoded);
    } catch (_) {
      return null;
    }
  }

  static _ParsedLegacyTasks? _parseLegacyTasks(String? raw) {
    if (!_isNonEmpty(raw)) return null;
    try {
      final decoded = jsonDecode(raw!);
      if (decoded is! Map<String, dynamic>) return null;
      final rawList = decoded['tasks'];
      if (rawList is! List) return null;

      final parsed = <Task>[];
      final seenIds = <String>{};
      for (final item in rawList) {
        if (item is! Map<String, dynamic>) continue;
        try {
          final task = Task.fromJson(item);
          if (task.id.isEmpty || !seenIds.add(task.id)) continue;
          parsed.add(task);
        } catch (_) {
          // Skip malformed individual entries while preserving valid tasks.
        }
      }

      if (rawList.isNotEmpty && parsed.isEmpty) {
        return null;
      }

      final rawTaskId = decoded['activeIntervalTaskId'];
      final rawStartMs = decoded['activeIntervalStartMs'];
      final String? activeTaskId;
      final int? activeStartMs;
      final bool hadMalformedAnchor;

      if (rawTaskId == null && rawStartMs == null) {
        activeTaskId = null;
        activeStartMs = null;
        hadMalformedAnchor = false;
      } else if (rawTaskId is String &&
          rawTaskId.isNotEmpty &&
          rawStartMs is int &&
          rawStartMs >= 0) {
        activeTaskId = rawTaskId;
        activeStartMs = rawStartMs;
        hadMalformedAnchor = false;
      } else {
        activeTaskId = null;
        activeStartMs = null;
        hadMalformedAnchor = true;
      }

      final rawRev = decoded['snapshotRevision'];
      final snapshotRevision = rawRev is int && rawRev >= 0 ? rawRev : 0;

      return _ParsedLegacyTasks(
        tasks: parsed,
        activeIntervalTaskId: activeTaskId,
        activeIntervalStartMs: activeStartMs,
        hadMalformedAnchor: hadMalformedAnchor,
        snapshotRevision: snapshotRevision,
      );
    } catch (_) {
      return null;
    }
  }

  static _ParsedLegacyTimer? _parseLegacyTimer(String? raw) {
    if (!_isNonEmpty(raw)) return null;
    try {
      final decoded = jsonDecode(raw!);
      if (decoded is! Map<String, dynamic>) return null;

      final rawMode = decoded['mode'];
      if (rawMode is! String ||
          (rawMode != TimerMode.pomodoro.id &&
              rawMode != TimerMode.shortBreak.id &&
              rawMode != TimerMode.longBreak.id)) {
        return null;
      }

      final rawRemaining = decoded['remainingSeconds'];
      if (rawRemaining is! int || rawRemaining < 0) return null;

      final rawCycleCount = decoded['cycleCount'];
      final int cycleCount;
      if (rawCycleCount == null) {
        cycleCount = 0;
      } else if (rawCycleCount is int && rawCycleCount >= 0) {
        cycleCount = rawCycleCount;
      } else {
        return null;
      }

      final rawRunning = decoded['running'];
      if (rawRunning is! bool) return null;

      final rawStartMs = decoded['startTimestampMs'];
      final int? startTimestampMs;
      if (rawStartMs == null) {
        startTimestampMs = null;
      } else if (rawStartMs is int && rawStartMs >= 0) {
        startTimestampMs = rawStartMs;
      } else {
        return null;
      }

      final rawEndMs = decoded['endTimestampMs'];
      final int? endTimestampMs;
      if (rawEndMs == null) {
        endTimestampMs = null;
      } else if (rawEndMs is int && rawEndMs >= 0) {
        endTimestampMs = rawEndMs;
      } else {
        return null;
      }

      if (startTimestampMs != null &&
          endTimestampMs != null &&
          endTimestampMs < startTimestampMs) {
        return null;
      }

      final rawRev = decoded['snapshotRevision'];
      final snapshotRevision = rawRev is int && rawRev >= 0 ? rawRev : 0;

      return _ParsedLegacyTimer(
        state: TimerState(
          mode: TimerMode.fromId(rawMode),
          remainingSeconds: rawRemaining.clamp(0, maxPersistedRemainingSeconds),
          running: rawRunning,
          cycleCount: cycleCount,
          startTimestampMs: startTimestampMs,
          endTimestampMs: endTimestampMs,
        ),
        snapshotRevision: snapshotRevision,
      );
    } catch (_) {
      return null;
    }
  }

  static RecoveryCheckpoint? _parseLegacyCheckpoint(String? raw) {
    if (!_isNonEmpty(raw)) return null;
    try {
      final decoded = jsonDecode(raw!);
      if (decoded is! Map<String, dynamic>) return null;
      return RecoveryCheckpoint.tryFromJson(decoded);
    } catch (_) {
      return null;
    }
  }

  static List<Task> _pendingTasksFrom(List<Task> tasks) {
    final copy = [...tasks];
    copy.sort((a, b) => a.priority.compareTo(b.priority));
    return copy.where((t) => t.status == TaskStatus.active).toList();
  }
}

bool _isNonEmpty(String? value) => value != null && value.isNotEmpty;

@immutable
final class _ParsedLegacyTasks {
  const _ParsedLegacyTasks({
    required this.tasks,
    required this.activeIntervalTaskId,
    required this.activeIntervalStartMs,
    required this.hadMalformedAnchor,
    required this.snapshotRevision,
  });

  final List<Task> tasks;
  final String? activeIntervalTaskId;
  final int? activeIntervalStartMs;
  final bool hadMalformedAnchor;
  final int snapshotRevision;
}

@immutable
final class _ParsedLegacyTimer {
  const _ParsedLegacyTimer({
    required this.state,
    required this.snapshotRevision,
  });

  final TimerState state;
  final int snapshotRevision;
}
