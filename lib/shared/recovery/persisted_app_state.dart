import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../core/constants/app_constants.dart';
import '../../features/tasks/domain/task.dart';
import '../../features/timer/domain/timer_mode.dart';

/// Maximum supported remaining timer duration in seconds.
const int maxPersistedRemainingSeconds = AppConstants.maxDurationMinutes * 60;

/// Active task focus anchor stored inside [PersistedAppState].
///
/// Only valid when the aggregate timer is actively running in
/// [TimerMode.pomodoro] and [taskId] refers to the current head active task.
@immutable
final class ActiveIntervalRecord {
  const ActiveIntervalRecord({
    required this.taskId,
    required this.anchorMs,
  });

  final String taskId;
  final int anchorMs;

  Map<String, dynamic> toJson() => {
        'taskId': taskId,
        'anchorMs': anchorMs,
      };

  static ActiveIntervalRecord? tryFromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final taskId = raw['taskId'];
    final anchorMs = raw['anchorMs'];
    if (taskId is! String || taskId.trim().isEmpty) return null;
    if (anchorMs is! int || anchorMs < 0) return null;
    return ActiveIntervalRecord(
      taskId: taskId,
      anchorMs: anchorMs,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is ActiveIntervalRecord &&
            other.taskId == taskId &&
            other.anchorMs == anchorMs;
  }

  @override
  int get hashCode => Object.hash(taskId, anchorMs);

  @override
  String toString() =>
      'ActiveIntervalRecord(taskId: $taskId, anchorMs: $anchorMs)';
}

/// Persisted timer snapshot stored inside [PersistedAppState].
///
/// Preserves [remainingSeconds] == `0` so expired sessions can recover paused
/// at `00:00` without silently inventing a new session.
@immutable
final class PersistedTimerRecord {
  const PersistedTimerRecord({
    required this.mode,
    required this.isRunning,
    required this.cycleCount,
    required this.remainingSeconds,
    this.sessionStartMs,
    this.sessionEndMs,
  });

  final TimerMode mode;
  final bool isRunning;
  final int cycleCount;
  final int remainingSeconds;
  final int? sessionStartMs;
  final int? sessionEndMs;

  PersistedTimerRecord copyWith({
    TimerMode? mode,
    bool? isRunning,
    int? cycleCount,
    int? remainingSeconds,
    int? Function()? sessionStartMs,
    int? Function()? sessionEndMs,
  }) {
    return PersistedTimerRecord(
      mode: mode ?? this.mode,
      isRunning: isRunning ?? this.isRunning,
      cycleCount: cycleCount ?? this.cycleCount,
      remainingSeconds: remainingSeconds ?? this.remainingSeconds,
      sessionStartMs:
          sessionStartMs != null ? sessionStartMs() : this.sessionStartMs,
      sessionEndMs: sessionEndMs != null ? sessionEndMs() : this.sessionEndMs,
    );
  }

  Map<String, dynamic> toJson() => {
        'mode': mode.id,
        'isRunning': isRunning,
        'cycleCount': cycleCount,
        'remainingSeconds': remainingSeconds,
        'sessionStartMs': sessionStartMs,
        'sessionEndMs': sessionEndMs,
      };

  static PersistedTimerRecord? tryFromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;

    final rawMode = raw['mode'];
    if (rawMode is! String || !_isValidTimerModeId(rawMode)) return null;

    final isRunning = raw['isRunning'];
    if (isRunning is! bool) return null;

    final cycleCount = raw['cycleCount'];
    if (cycleCount is! int || cycleCount < 0) return null;

    final remainingSeconds = raw['remainingSeconds'];
    if (remainingSeconds is! int ||
        remainingSeconds < 0 ||
        remainingSeconds > maxPersistedRemainingSeconds) {
      return null;
    }

    final rawStart = raw['sessionStartMs'];
    final rawEnd = raw['sessionEndMs'];

    if (isRunning) {
      if (rawStart is! int || rawStart < 0) return null;
      if (rawEnd is! int || rawEnd < 0) return null;
      if (rawEnd < rawStart) return null;
      return PersistedTimerRecord(
        mode: TimerMode.fromId(rawMode),
        isRunning: true,
        cycleCount: cycleCount,
        remainingSeconds: remainingSeconds,
        sessionStartMs: rawStart,
        sessionEndMs: rawEnd,
      );
    }

    // Paused timer must never retain running-session timestamps.
    if (rawStart != null || rawEnd != null) return null;

    return PersistedTimerRecord(
      mode: TimerMode.fromId(rawMode),
      isRunning: false,
      cycleCount: cycleCount,
      remainingSeconds: remainingSeconds,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is PersistedTimerRecord &&
            other.mode == mode &&
            other.isRunning == isRunning &&
            other.cycleCount == cycleCount &&
            other.remainingSeconds == remainingSeconds &&
            other.sessionStartMs == sessionStartMs &&
            other.sessionEndMs == sessionEndMs;
  }

  @override
  int get hashCode => Object.hash(
        mode,
        isRunning,
        cycleCount,
        remainingSeconds,
        sessionStartMs,
        sessionEndMs,
      );

  @override
  String toString() =>
      'PersistedTimerRecord(mode: $mode, isRunning: $isRunning, '
      'cycleCount: $cycleCount, remainingSeconds: $remainingSeconds, '
      'sessionStartMs: $sessionStartMs, sessionEndMs: $sessionEndMs)';
}

/// Single authoritative aggregate record combining timer state, task queue,
/// active focus interval anchor, and shared recovery checkpoint boundary.
///
/// Persisting all recovery-critical state under one versioned key eliminates
/// multi-key tearing and split-brain revision skew between tasks and timer.
@immutable
final class PersistedAppState {
  PersistedAppState({
    this.schemaVersion = currentSchemaVersion,
    required this.revision,
    required this.checkpointMs,
    required List<Task> tasks,
    this.activeInterval,
    required this.timer,
    this.activePlanGeneration = noPlanGeneration,
    this.cancelledThroughPlanGeneration = noPlanGeneration,
    this.lastTaskEventSeq = 0,
    this.lastTimerEventSeq = 0,
  }) : tasks = List<Task>.unmodifiable(tasks);

  static const int currentSchemaVersion = 3;
  static const String storageKey = 'tawt-state-v3';
  static const int v2SchemaVersion = 2;
  static const String v2StorageKey = 'tawt-state-v2';
  static const int noPlanGeneration = -1;

  final int schemaVersion;
  final int revision;
  final int? checkpointMs;
  final List<Task> tasks;
  final ActiveIntervalRecord? activeInterval;
  final PersistedTimerRecord timer;
  final int activePlanGeneration;
  final int cancelledThroughPlanGeneration;
  final int lastTaskEventSeq;
  final int lastTimerEventSeq;

  factory PersistedAppState.initial({
    int pomodoroMinutes = 25,
    int revision = 0,
  }) {
    final safeMinutes = pomodoroMinutes.clamp(
      AppConstants.minDurationMinutes,
      AppConstants.maxDurationMinutes,
    );
    return PersistedAppState(
      revision: revision < 0 ? 0 : revision,
      checkpointMs: null,
      tasks: const <Task>[],
      activeInterval: null,
      timer: PersistedTimerRecord(
        mode: TimerMode.pomodoro,
        isRunning: false,
        cycleCount: 0,
        remainingSeconds: safeMinutes * 60,
      ),
      activePlanGeneration: noPlanGeneration,
      cancelledThroughPlanGeneration: noPlanGeneration,
      lastTaskEventSeq: 0,
      lastTimerEventSeq: 0,
    );
  }

  /// Highest native event sequence durably applied/consumed across both task
  /// and timer domains. Never acknowledge past this value.
  int get ackableEventSeq => math.min(lastTaskEventSeq, lastTimerEventSeq);

  /// Highest plan generation known to this aggregate (active or cancelled).
  int get highestKnownPlanGeneration =>
      math.max(activePlanGeneration, cancelledThroughPlanGeneration);

  List<Task> get pendingTasks {
    final copy = [...tasks];
    copy.sort((a, b) => a.priority.compareTo(b.priority));
    return copy.where((t) => t.status == TaskStatus.active).toList();
  }

  Task? get headActiveTask {
    final pending = pendingTasks;
    return pending.isEmpty ? null : pending.first;
  }

  PersistedAppState copyWith({
    int? schemaVersion,
    int? revision,
    int? Function()? checkpointMs,
    List<Task>? tasks,
    ActiveIntervalRecord? Function()? activeInterval,
    PersistedTimerRecord? timer,
    int? activePlanGeneration,
    int? cancelledThroughPlanGeneration,
    int? lastTaskEventSeq,
    int? lastTimerEventSeq,
  }) {
    return PersistedAppState(
      schemaVersion: schemaVersion ?? this.schemaVersion,
      revision: revision ?? this.revision,
      checkpointMs:
          checkpointMs != null ? checkpointMs() : this.checkpointMs,
      tasks: tasks ?? this.tasks,
      activeInterval:
          activeInterval != null ? activeInterval() : this.activeInterval,
      timer: timer ?? this.timer,
      activePlanGeneration: activePlanGeneration ?? this.activePlanGeneration,
      cancelledThroughPlanGeneration:
          cancelledThroughPlanGeneration ?? this.cancelledThroughPlanGeneration,
      lastTaskEventSeq: lastTaskEventSeq ?? this.lastTaskEventSeq,
      lastTimerEventSeq: lastTimerEventSeq ?? this.lastTimerEventSeq,
    );
  }

  Map<String, dynamic> toJson() => {
        'schemaVersion': schemaVersion,
        'revision': revision,
        'checkpointMs': checkpointMs,
        'tasks': tasks.map((t) => t.toJson()).toList(growable: false),
        'activeInterval': activeInterval?.toJson(),
        'timer': timer.toJson(),
        'activePlanGeneration': activePlanGeneration,
        'cancelledThroughPlanGeneration': cancelledThroughPlanGeneration,
        'lastTaskEventSeq': lastTaskEventSeq,
        'lastTimerEventSeq': lastTimerEventSeq,
      };

  /// Returns a validation error message if [state] violates any aggregate
  /// structural or timestamp invariant, or `null` when valid.
  static String? validate(PersistedAppState state) {
    if (state.schemaVersion != currentSchemaVersion) {
      return 'Unsupported schemaVersion: ${state.schemaVersion}';
    }
    if (state.revision < 0) {
      return 'revision must be non-negative';
    }
    if (state.activePlanGeneration < noPlanGeneration) {
      return 'activePlanGeneration must be >= $noPlanGeneration';
    }
    if (state.cancelledThroughPlanGeneration < noPlanGeneration) {
      return 'cancelledThroughPlanGeneration must be >= $noPlanGeneration';
    }
    if (state.activePlanGeneration != noPlanGeneration &&
        state.activePlanGeneration <= state.cancelledThroughPlanGeneration) {
      return 'activePlanGeneration must be > cancelledThroughPlanGeneration when active';
    }
    if (state.lastTaskEventSeq < 0) {
      return 'lastTaskEventSeq must be non-negative';
    }
    if (state.lastTimerEventSeq < 0) {
      return 'lastTimerEventSeq must be non-negative';
    }
    if (state.timer.cycleCount < 0) {
      return 'timer.cycleCount must be non-negative';
    }
    if (state.timer.remainingSeconds < 0 ||
        state.timer.remainingSeconds > maxPersistedRemainingSeconds) {
      return 'timer.remainingSeconds out of range: ${state.timer.remainingSeconds}';
    }

    final seenIds = <String>{};
    for (final task in state.tasks) {
      if (task.id.trim().isEmpty) {
        return 'task.id must be non-empty';
      }
      if (!seenIds.add(task.id)) {
        return 'Duplicate task.id: ${task.id}';
      }
      if (task.title.trim().isEmpty) {
        return 'task.title must be non-empty for ${task.id}';
      }
      if (task.targetMinutes < 1 || task.targetMinutes > 1440) {
        return 'task.targetMinutes out of range for ${task.id}: ${task.targetMinutes}';
      }
      if (task.focusedMs < 0) {
        return 'task.focusedMs must be non-negative for ${task.id}';
      }
      if (task.createdAtMs < 0) {
        return 'task.createdAtMs must be non-negative for ${task.id}';
      }
      if (task.completedAtMs != null && task.completedAtMs! < 0) {
        return 'task.completedAtMs must be non-negative for ${task.id}';
      }
      if (task.updatedAtMs != null && task.updatedAtMs! < 0) {
        return 'task.updatedAtMs must be non-negative for ${task.id}';
      }
    }

    if (state.checkpointMs != null && state.checkpointMs! < 0) {
      return 'checkpointMs must be non-negative';
    }

    if (state.timer.isRunning) {
      final startMs = state.timer.sessionStartMs;
      final endMs = state.timer.sessionEndMs;
      final cpMs = state.checkpointMs;
      if (startMs == null || endMs == null) {
        return 'Running timer requires sessionStartMs and sessionEndMs';
      }
      if (startMs < 0 || endMs < 0) {
        return 'Running timer session timestamps must be non-negative';
      }
      if (endMs < startMs) {
        return 'sessionEndMs must be >= sessionStartMs';
      }
      if (cpMs == null) {
        return 'Running timer requires checkpointMs';
      }
      if (cpMs < startMs) {
        return 'checkpointMs must be >= sessionStartMs';
      }
    } else {
      if (state.timer.sessionStartMs != null ||
          state.timer.sessionEndMs != null) {
        return 'Paused timer must not retain session timestamps';
      }
      if (state.activeInterval != null) {
        return 'Paused timer must not retain an activeInterval';
      }
    }

    final interval = state.activeInterval;
    if (interval != null) {
      if (state.timer.mode != TimerMode.pomodoro) {
        return 'Non-Pomodoro timer must not retain an activeInterval';
      }
      if (interval.taskId.trim().isEmpty) {
        return 'activeInterval.taskId must be non-empty';
      }
      if (interval.anchorMs < 0) {
        return 'activeInterval.anchorMs must be non-negative';
      }
      final startMs = state.timer.sessionStartMs;
      final cpMs = state.checkpointMs;
      if (startMs != null && interval.anchorMs < startMs) {
        return 'activeInterval.anchorMs must be >= sessionStartMs';
      }
      if (cpMs != null && interval.anchorMs > cpMs) {
        return 'activeInterval.anchorMs must be <= checkpointMs';
      }

      Task? matchingTask;
      for (final task in state.tasks) {
        if (task.id == interval.taskId) {
          matchingTask = task;
          break;
        }
      }
      if (matchingTask == null) {
        return 'activeInterval references nonexistent task: ${interval.taskId}';
      }
      if (matchingTask.status != TaskStatus.active) {
        return 'activeInterval references non-active task: ${interval.taskId}';
      }
      final head = state.headActiveTask;
      if (head == null || head.id != interval.taskId) {
        return 'activeInterval must reference the current first active task';
      }
    }

    return null;
  }

  /// Strictly parses and validates a persisted v3 JSON aggregate.
  ///
  /// Returns `null` for unsupported schema versions (including v2), missing
  /// required fields, invalid types, or contradictory timer/task/interval or
  /// background-generation/watermark invariants.
  static PersistedAppState? tryFromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;

    final schemaVersion = raw['schemaVersion'];
    if (schemaVersion is! int || schemaVersion != currentSchemaVersion) {
      return null;
    }

    final activePlanGeneration = raw['activePlanGeneration'];
    if (activePlanGeneration is! int ||
        activePlanGeneration < noPlanGeneration) {
      return null;
    }

    final cancelledThroughPlanGeneration =
        raw['cancelledThroughPlanGeneration'];
    if (cancelledThroughPlanGeneration is! int ||
        cancelledThroughPlanGeneration < noPlanGeneration) {
      return null;
    }

    final lastTaskEventSeq = raw['lastTaskEventSeq'];
    if (lastTaskEventSeq is! int || lastTaskEventSeq < 0) {
      return null;
    }

    final lastTimerEventSeq = raw['lastTimerEventSeq'];
    if (lastTimerEventSeq is! int || lastTimerEventSeq < 0) {
      return null;
    }

    return _tryParseAggregateBody(
      raw,
      activePlanGeneration: activePlanGeneration,
      cancelledThroughPlanGeneration: cancelledThroughPlanGeneration,
      lastTaskEventSeq: lastTaskEventSeq,
      lastTimerEventSeq: lastTimerEventSeq,
    );
  }

  /// Strictly parses a read-only legacy v2 aggregate (`tawt-state-v2`) and
  /// lifts it into an in-memory v3 [PersistedAppState] with safe defaults for
  /// the four background-recovery fields (`-1`, `-1`, `0`, `0`).
  ///
  /// Returns `null` if [raw] is not a valid `schemaVersion == 2` aggregate.
  static PersistedAppState? tryFromV2Json(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;

    final schemaVersion = raw['schemaVersion'];
    if (schemaVersion is! int || schemaVersion != v2SchemaVersion) {
      return null;
    }

    return _tryParseAggregateBody(
      raw,
      activePlanGeneration: noPlanGeneration,
      cancelledThroughPlanGeneration: noPlanGeneration,
      lastTaskEventSeq: 0,
      lastTimerEventSeq: 0,
    );
  }

  static PersistedAppState? _tryParseAggregateBody(
    Map<String, dynamic> raw, {
    required int activePlanGeneration,
    required int cancelledThroughPlanGeneration,
    required int lastTaskEventSeq,
    required int lastTimerEventSeq,
  }) {
    final revision = raw['revision'];
    if (revision is! int || revision < 0) return null;

    final rawCheckpointMs = raw['checkpointMs'];
    final int? checkpointMs;
    if (rawCheckpointMs == null) {
      checkpointMs = null;
    } else if (rawCheckpointMs is int && rawCheckpointMs >= 0) {
      checkpointMs = rawCheckpointMs;
    } else {
      return null;
    }

    final rawTasks = raw['tasks'];
    if (rawTasks is! List) return null;

    final tasks = <Task>[];
    for (final item in rawTasks) {
      final parsedTask = _tryParseTaskStrict(item);
      if (parsedTask == null) return null;
      tasks.add(parsedTask);
    }

    final rawInterval = raw['activeInterval'];
    final ActiveIntervalRecord? activeInterval;
    if (rawInterval == null) {
      activeInterval = null;
    } else {
      activeInterval = ActiveIntervalRecord.tryFromJson(rawInterval);
      if (activeInterval == null) return null;
    }

    final timer = PersistedTimerRecord.tryFromJson(raw['timer']);
    if (timer == null) return null;

    final candidate = PersistedAppState(
      schemaVersion: currentSchemaVersion,
      revision: revision,
      checkpointMs: checkpointMs,
      tasks: tasks,
      activeInterval: activeInterval,
      timer: timer,
      activePlanGeneration: activePlanGeneration,
      cancelledThroughPlanGeneration: cancelledThroughPlanGeneration,
      lastTaskEventSeq: lastTaskEventSeq,
      lastTimerEventSeq: lastTimerEventSeq,
    );

    if (validate(candidate) != null) return null;
    return candidate;
  }

  static Task? _tryParseTaskStrict(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;

    final id = raw['id'];
    if (id is! String || id.trim().isEmpty) return null;

    final title = raw['title'];
    if (title is! String || title.trim().isEmpty) return null;

    final targetMinutes = raw['targetMinutes'];
    if (targetMinutes is! int || targetMinutes < 1 || targetMinutes > 1440) {
      return null;
    }

    final focusedMs = raw['focusedMs'];
    if (focusedMs is! int || focusedMs < 0) return null;

    final rawStatus = raw['status'];
    if (rawStatus is! String ||
        (rawStatus != TaskStatus.active.id &&
            rawStatus != TaskStatus.completed.id)) {
      return null;
    }

    final priority = raw['priority'];
    if (priority is! int) return null;

    final createdAt = raw['createdAt'];
    if (createdAt is! int || createdAt < 0) return null;

    final rawCompletedAt = raw['completedAt'];
    final int? completedAt;
    if (rawCompletedAt == null) {
      completedAt = null;
    } else if (rawCompletedAt is int && rawCompletedAt >= 0) {
      completedAt = rawCompletedAt;
    } else {
      return null;
    }

    final rawUpdatedAt = raw['updatedAt'];
    final int? updatedAt;
    if (rawUpdatedAt == null) {
      updatedAt = null;
    } else if (rawUpdatedAt is int && rawUpdatedAt >= 0) {
      updatedAt = rawUpdatedAt;
    } else {
      return null;
    }

    final rawProjectId = raw['projectId'];
    final String? projectId;
    if (rawProjectId == null) {
      projectId = null;
    } else if (rawProjectId is String) {
      projectId = rawProjectId;
    } else {
      return null;
    }

    return Task(
      id: id,
      title: title,
      targetMinutes: targetMinutes,
      focusedMs: focusedMs,
      status: TaskStatus.fromId(rawStatus),
      priority: priority,
      createdAtMs: createdAt,
      completedAtMs: completedAt,
      updatedAtMs: updatedAt,
      projectId: projectId,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is PersistedAppState &&
            other.schemaVersion == schemaVersion &&
            other.revision == revision &&
            other.checkpointMs == checkpointMs &&
            _listEquals(other.tasks, tasks) &&
            other.activeInterval == activeInterval &&
            other.timer == timer &&
            other.activePlanGeneration == activePlanGeneration &&
            other.cancelledThroughPlanGeneration ==
                cancelledThroughPlanGeneration &&
            other.lastTaskEventSeq == lastTaskEventSeq &&
            other.lastTimerEventSeq == lastTimerEventSeq;
  }

  @override
  int get hashCode => Object.hash(
        schemaVersion,
        revision,
        checkpointMs,
        Object.hashAll(tasks),
        activeInterval,
        timer,
        activePlanGeneration,
        cancelledThroughPlanGeneration,
        lastTaskEventSeq,
        lastTimerEventSeq,
      );

  @override
  String toString() =>
      'PersistedAppState(schemaVersion: $schemaVersion, revision: $revision, '
      'checkpointMs: $checkpointMs, tasks: ${tasks.length}, '
      'activeInterval: $activeInterval, timer: $timer, '
      'activePlanGeneration: $activePlanGeneration, '
      'cancelledThroughPlanGeneration: $cancelledThroughPlanGeneration, '
      'lastTaskEventSeq: $lastTaskEventSeq, '
      'lastTimerEventSeq: $lastTimerEventSeq)';
}

bool _isValidTimerModeId(String id) {
  return id == TimerMode.pomodoro.id ||
      id == TimerMode.shortBreak.id ||
      id == TimerMode.longBreak.id;
}

bool _listEquals<T>(List<T> a, List<T> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
