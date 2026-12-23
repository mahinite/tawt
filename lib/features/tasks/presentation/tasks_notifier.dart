import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../core/constants/app_constants.dart';
import '../../../shared/providers/app_providers.dart';
import '../../../shared/recovery/app_state_coordinator.dart';
import '../../../shared/recovery/persisted_app_state.dart';
import '../../settings/domain/settings.dart';
import '../../settings/presentation/settings_notifier.dart';
import '../../timer/domain/timer_mode.dart';
import '../../timer/presentation/timer_notifier.dart';
import '../domain/task.dart';
import '../domain/task_timing.dart';

@immutable
class TasksState {
  const TasksState({
    required this.tasks,
    this.draftTitle = '',
    this.draftMinutes = '${AppConstants.defaultTaskMinutes}',
    this.activeIntervalTaskId,
    this.activeIntervalStartMs,
  });

  final List<Task> tasks;
  final String draftTitle;
  final String draftMinutes;
  final String? activeIntervalTaskId;
  final int? activeIntervalStartMs;

  bool get hasActiveInterval =>
      activeIntervalTaskId != null && activeIntervalStartMs != null;

  List<Task> get sortedTasks {
    final copy = [...tasks];
    copy.sort((a, b) => a.priority.compareTo(b.priority));
    return copy;
  }

  List<Task> get pendingTasks =>
      sortedTasks.where((t) => t.status == TaskStatus.active).toList();

  List<Task> get completedTasks =>
      sortedTasks.where((t) => t.status == TaskStatus.completed).toList();

  Task? get activeTask => pendingTasks.isEmpty ? null : pendingTasks.first;

  TasksState copyWith({
    List<Task>? tasks,
    String? draftTitle,
    String? draftMinutes,
    String? Function()? activeIntervalTaskId,
    int? Function()? activeIntervalStartMs,
  }) {
    return TasksState(
      tasks: tasks ?? this.tasks,
      draftTitle: draftTitle ?? this.draftTitle,
      draftMinutes: draftMinutes ?? this.draftMinutes,
      activeIntervalTaskId: activeIntervalTaskId != null
          ? activeIntervalTaskId()
          : this.activeIntervalTaskId,
      activeIntervalStartMs: activeIntervalStartMs != null
          ? activeIntervalStartMs()
          : this.activeIntervalStartMs,
    );
  }
}

/// Declarative task-interval flush specification evaluated against the latest
/// durable [PersistedAppState] inside the store's FIFO lock.
///
/// Prevents stale pre-lock flushes from overwriting focus time committed by
/// another serialized operation (such as foreground native-event replay).
@immutable
class TaskFlushSpec {
  const TaskFlushSpec({
    required this.expectedTaskId,
    required this.cutoffMs,
    required this.keepRunning,
    required this.taskTimerMode,
    required this.autoAdvanceTask,
  });

  final String expectedTaskId;
  final int cutoffMs;
  final bool keepRunning;
  final TaskTimerMode taskTimerMode;
  final bool autoAdvanceTask;

  /// Evaluates this flush against the authoritative durable [current] aggregate.
  ({
    bool didApply,
    List<Task> tasks,
    ActiveIntervalRecord? nextInterval,
  }) applyTo(PersistedAppState current) {
    final interval = current.activeInterval;
    if (!current.timer.isRunning ||
        current.timer.mode != TimerMode.pomodoro ||
        interval == null ||
        interval.taskId != expectedTaskId) {
      return (
        didApply: false,
        tasks: current.tasks,
        nextInterval: interval,
      );
    }

    final pending = TasksNotifier._pendingTasksFrom(current.tasks);
    if (pending.isEmpty || pending.first.id != expectedTaskId) {
      return (
        didApply: false,
        tasks: current.tasks,
        nextInterval: null,
      );
    }

    final effectiveAnchorMs = interval.anchorMs;
    if (effectiveAnchorMs >= cutoffMs) {
      return (
        didApply: false,
        tasks: current.tasks,
        nextInterval: keepRunning ? interval : null,
      );
    }

    final result = TaskTiming.applyTimestamps(
      activeQueue:
          pending.map((t) => t.toTimingEntry()).toList(growable: false),
      mode: taskTimerMode,
      autoAdvanceTask: autoAdvanceTask,
      anchorMs: effectiveAnchorMs,
      nowMs: cutoffMs,
    );

    final updatedTasks = TasksNotifier._applyQueueResultToTasks(
      currentTasks: current.tasks,
      result: result,
      timestampMs: cutoffMs,
    );

    final ActiveIntervalRecord? nextInterval =
        keepRunning && result.hasActiveTask
            ? ActiveIntervalRecord(
                taskId: result.updatedQueue.first.id,
                anchorMs: result.nextAnchorMs,
              )
            : null;

    return (
      didApply: result.elapsedMs > 0 ||
          result.completedTasks.isNotEmpty ||
          result.newlyExpiredTaskIds.isNotEmpty ||
          interval != nextInterval,
      tasks: updatedTasks,
      nextInterval: nextInterval,
    );
  }
}

/// Describes a task flush outcome whose durable update is re-evaluated against
/// the latest [PersistedAppState] inside [AppStateStore]'s lock.
@immutable
class TaskFlushResult {
  const TaskFlushResult({
    required this.flushSpec,
    required this.nextActiveTaskId,
    required this.nextActiveStartMs,
  });

  /// `null` when the optimistic anchor was mismatched and only needed clearing.
  final TaskFlushSpec? flushSpec;
  final String? nextActiveTaskId;
  final int? nextActiveStartMs;

  ({
    bool didApply,
    List<Task> tasks,
    ActiveIntervalRecord? nextInterval,
  }) applyTo(PersistedAppState current) {
    final spec = flushSpec;
    if (spec == null) {
      final interval = current.activeInterval;
      final isValidHeadInterval = current.timer.isRunning &&
          current.timer.mode == TimerMode.pomodoro &&
          interval != null &&
          current.headActiveTask?.id == interval.taskId;
      return (
        didApply: false,
        tasks: current.tasks,
        nextInterval: isValidHeadInterval ? interval : null,
      );
    }
    return spec.applyTo(current);
  }
}

@immutable
class _DeletedTaskRecord {
  const _DeletedTaskRecord({
    required this.task,
    required this.originalIndex,
  });

  final Task task;
  final int originalIndex;
}

final tasksProvider =
    NotifierProvider<TasksNotifier, TasksState>(TasksNotifier.new);

class TasksNotifier extends Notifier<TasksState> {
  static const _uuid = Uuid();
  static const int checkpointIntervalMs = 30 * Duration.millisecondsPerSecond;

  _DeletedTaskRecord? _lastDeletedTask;
  int _undoRevision = 0;

  List<String> _lastExpiredTaskIds = const [];
  int _expiryRevision = 0;

  bool get hasUndoRecord => _lastDeletedTask != null;
  int get undoRevision => _undoRevision;

  List<String> get lastExpiredTaskIds => _lastExpiredTaskIds;
  int get expiryRevision => _expiryRevision;

  @override
  TasksState build() {
    final recovery = ref.read(hydratedAppStateProvider);
    _lastExpiredTaskIds =
        List<String>.unmodifiable(recovery.newlyExpiredTaskIds);
    _expiryRevision = recovery.newlyExpiredTaskIds.isEmpty ? 0 : 1;

    ref.listen<Settings>(settingsProvider, _onSettingsChanged);

    final coordinator = ref.read(appStateCoordinatorProvider);
    coordinator.addStateListener(_onAggregateSynced);
    ref.onDispose(() => coordinator.removeStateListener(_onAggregateSynced));

    return TasksState(
      tasks: recovery.state.tasks,
      activeIntervalTaskId: recovery.state.activeInterval?.taskId,
      activeIntervalStartMs: recovery.state.activeInterval?.anchorMs,
    );
  }

  void _onAggregateSynced(
    PersistedAppState authoritative, {
    required bool isRollback,
  }) {
    if (!ref.mounted) return;
    state = state.copyWith(
      tasks: authoritative.tasks,
      activeIntervalTaskId: () => authoritative.activeInterval?.taskId,
      activeIntervalStartMs: () => authoritative.activeInterval?.anchorMs,
    );

    if (_lastDeletedTask != null &&
        authoritative.tasks.any((t) => t.id == _lastDeletedTask!.task.id)) {
      _lastDeletedTask = null;
    }
  }

  void setDraftTitle(String title) {
    state = state.copyWith(draftTitle: title);
  }

  void setDraftMinutes(String minutes) {
    state = state.copyWith(draftMinutes: minutes);
  }

  /// Starts a fresh in-memory active interval for the current head active task.
  ///
  /// Persistence is coordinated by the caller ([TimerNotifier.commitBoundary])
  /// so timer, active interval, tasks, and checkpointMs commit atomically.
  ({String? taskId, int? anchorMs}) startActiveInterval({required int atMs}) {
    final active = state.activeTask;
    if (active == null) {
      if (state.hasActiveInterval) {
        state = state.copyWith(
          activeIntervalTaskId: () => null,
          activeIntervalStartMs: () => null,
        );
      }
      return (taskId: null, anchorMs: null);
    }

    if (state.activeIntervalTaskId == active.id &&
        state.activeIntervalStartMs != null) {
      return (taskId: active.id, anchorMs: state.activeIntervalStartMs);
    }

    state = state.copyWith(
      activeIntervalTaskId: () => active.id,
      activeIntervalStartMs: () => atMs,
    );
    return (taskId: active.id, anchorMs: atMs);
  }

  /// Flushes accumulated task time against [TaskTiming] and returns a
  /// transform-based [TaskFlushResult] when state changed, or `null` when no
  /// flush update occurred.
  TaskFlushResult? flushActiveInterval({
    int? maxEndMs,
    bool keepRunning = false,
    int? overrideNowMs,
    bool persist = true,
  }) {
    final nowMs = overrideNowMs ?? ref.read(clockProvider).nowMs();
    return _flushInternal(
      nowMs: nowMs,
      maxEndMs: maxEndMs,
      keepRunning: keepRunning,
      persist: persist,
    );
  }

  /// Runs lightweight in-memory checks on timer ticks and persists a single
  /// aggregate boundary only when a task expires/advances or the 30-second
  /// coarse checkpoint interval is reached.
  void checkpointIfDue({int? maxEndMs}) {
    final anchorTaskId = state.activeIntervalTaskId;
    final anchorStartMs = state.activeIntervalStartMs;
    if (anchorTaskId == null || anchorStartMs == null) return;

    final nowMs = ref.read(clockProvider).nowMs();
    final cutoffMs = maxEndMs != null ? math.min(nowMs, maxEndMs) : nowMs;
    final pending = state.pendingTasks;

    if (pending.isEmpty || pending.first.id != anchorTaskId) {
      final runningPomodoro = _isPomodoroRunning();
      final flushResult = _flushInternal(
        nowMs: cutoffMs,
        maxEndMs: maxEndMs,
        keepRunning: runningPomodoro,
        persist: false,
      );
      if (flushResult != null) {
        if (runningPomodoro) {
          ref.read(timerProvider.notifier).commitBoundary(
                checkpointMs: cutoffMs,
                aggregateTasksTransform: (current) {
                  final flushed = flushResult.applyTo(current);
                  return (
                    tasks: flushed.tasks,
                    activeInterval: flushed.nextInterval,
                  );
                },
                skipIfAlreadyPaused: true,
              );
        } else {
          ref.read(timerProvider.notifier).commitBoundary(
                checkpointMs: cutoffMs,
                aggregateTasksTransform: (current) {
                  final flushed = flushResult.applyTo(current);
                  return (
                    tasks: flushed.tasks,
                    activeInterval: flushed.nextInterval,
                  );
                },
                preservePausedTimer: true,
                skipIfAlreadyPaused: true,
              );
        }
      }
      return;
    }

    final Settings settings = ref.read<Settings>(settingsProvider);
    final head = pending.first;
    final snapshot = TaskTiming.evaluateTaskAt(
      task: head.toTimingEntry(),
      mode: settings.taskTimerMode,
      autoAdvanceTask: settings.autoAdvanceTask,
      anchorMs: anchorStartMs,
      nowMs: cutoffMs,
    );

    final isTimer = settings.taskTimerMode == TaskTimerMode.timer;
    final autoExpired =
        isTimer && settings.autoAdvanceTask && snapshot.isExpired;
    final manualJustExpired = isTimer &&
        !settings.autoAdvanceTask &&
        head.focusedMs < head.targetMs &&
        snapshot.isExpired;
    final checkpointDue =
        TaskTiming.computeElapsedMs(anchorMs: anchorStartMs, nowMs: cutoffMs) >=
            checkpointIntervalMs;

    if (autoExpired || manualJustExpired || checkpointDue) {
      final flushResult = _flushInternal(
        nowMs: cutoffMs,
        maxEndMs: maxEndMs,
        keepRunning: true,
        persist: false,
      );
      if (flushResult != null) {
        ref.read(timerProvider.notifier).commitBoundary(
              checkpointMs: cutoffMs,
              aggregateTasksTransform: (current) {
                final flushed = flushResult.applyTo(current);
                return (
                  tasks: flushed.tasks,
                  activeInterval: flushed.nextInterval,
                );
              },
              preservePausedTimer: true,
              skipIfAlreadyPaused: true,
            );
      }
    }
  }

  void addTask({required String title, required int targetMinutes}) {
    final trimmed = title.trim();
    if (trimmed.isEmpty || targetMinutes <= 0) return;

    final nowMs = ref.read(clockProvider).nowMs();
    final hadActiveTask = state.activeTask != null;
    final nextPriority = state.tasks.isEmpty
        ? 0
        : state.tasks.map((t) => t.priority).reduce(math.max) + 1;

    final newTask = Task(
      id: _uuid.v4(),
      title: trimmed,
      targetMinutes: targetMinutes.clamp(
        AppConstants.minDurationMinutes,
        AppConstants.maxDurationMinutes,
      ),
      focusedMs: 0,
      status: TaskStatus.active,
      priority: nextPriority,
      createdAtMs: nowMs,
      updatedAtMs: nowMs,
    );

    final updatedTasks = [...state.tasks, newTask];
    final runningPomodoro = _isPomodoroRunning();
    final shouldStartInterval = !hadActiveTask && runningPomodoro;

    state = state.copyWith(
      tasks: updatedTasks,
      draftTitle: '',
      draftMinutes: '${AppConstants.defaultTaskMinutes}',
      activeIntervalTaskId: shouldStartInterval ? () => newTask.id : null,
      activeIntervalStartMs: shouldStartInterval ? () => nowMs : null,
    );

    List<Task> addTransform(List<Task> currentTasks) {
      if (currentTasks.any((t) => t.id == newTask.id)) {
        return currentTasks;
      }
      final priority = currentTasks.isEmpty
          ? newTask.priority
          : math.max(
              newTask.priority,
              currentTasks.map((t) => t.priority).reduce(math.max) + 1,
            );
      return [...currentTasks, newTask.copyWith(priority: priority)];
    }

    if (shouldStartInterval) {
      final timerState = ref.read(timerProvider);
      final cutoffMs = timerState.endTimestampMs != null
          ? math.min(nowMs, timerState.endTimestampMs!)
          : nowMs;
      final coordinator = ref.read(appStateCoordinatorProvider);
      final timerRecord = AppStateCoordinator.timerRecordFromState(
        timerState,
        fallbackStartMs: cutoffMs,
      );
      final effectiveCheckpointMs = timerRecord.isRunning
          ? math.max(cutoffMs, timerRecord.sessionStartMs!)
          : null;
      final prevCheckpointMs = coordinator.lastCheckpointMs;
      coordinator.noteScheduledCheckpointMs(effectiveCheckpointMs);

      final future = coordinator.commitBoundary(
        transform: (current) {
          final nextTasks = addTransform(current.tasks);
          if (current.timer.isRunning &&
              current.timer.mode == TimerMode.pomodoro &&
              current.activeInterval == null &&
              current.headActiveTask == null) {
            final startMs = current.timer.sessionStartMs!;
            final cpMs = math.max(cutoffMs, startMs);
            final interval = AppStateCoordinator.buildValidatedInterval(
              timer: current.timer,
              checkpointMs: cpMs,
              tasks: nextTasks,
              taskId: newTask.id,
              anchorMs: cpMs,
            );
            return current.copyWith(
              schemaVersion: PersistedAppState.currentSchemaVersion,
              revision: current.revision,
              checkpointMs: () => cpMs,
              tasks: nextTasks,
              activeInterval: () => interval,
              timer: timerRecord.isRunning &&
                      timerRecord.sessionStartMs == current.timer.sessionStartMs
                  ? current.timer
                      .copyWith(remainingSeconds: timerRecord.remainingSeconds)
                  : current.timer,
            );
          }
          return current.copyWith(tasks: nextTasks);
        },
      );
      coordinator.dispatch(
        future.catchError((Object error) {
          if (coordinator.lastCheckpointMs == effectiveCheckpointMs) {
            coordinator.noteScheduledCheckpointMs(prevCheckpointMs);
          }
          throw error;
        }),
      );
    } else {
      _commitTasksOnly(addTransform);
    }
  }

  void completeTask(String id) {
    final nowMs = ref.read(clockProvider).nowMs();
    final wasCurrentTask = state.activeTask?.id == id;
    final timerState = ref.read(timerProvider);
    final runningPomodoro =
        timerState.running && timerState.mode == TimerMode.pomodoro;
    final cutoffMs = runningPomodoro && timerState.endTimestampMs != null
        ? math.min(nowMs, timerState.endTimestampMs!)
        : nowMs;

    TaskFlushResult? flushResult;
    if (wasCurrentTask && state.hasActiveInterval) {
      flushResult = _flushInternal(
        nowMs: cutoffMs,
        maxEndMs: runningPomodoro ? timerState.endTimestampMs : null,
        keepRunning: false,
        persist: false,
      );
    }

    Task? target;
    for (final t in state.tasks) {
      if (t.id == id) {
        target = t;
        break;
      }
    }
    if (target == null) return;

    if (target.status == TaskStatus.completed) {
      if (wasCurrentTask) {
        _syncAnchorWithCurrentTimer(nowMs: cutoffMs);
        if (runningPomodoro) {
          final nextId = state.activeIntervalTaskId;
          final nextStartMs = state.activeIntervalStartMs;
          ref.read(timerProvider.notifier).commitBoundary(
                checkpointMs: cutoffMs,
                aggregateTasksTransform: (current) {
                  final base = flushResult != null
                      ? flushResult.applyTo(current).tasks
                      : current.tasks;
                  final interval =
                      nextId != null && nextStartMs != null
                          ? ActiveIntervalRecord(
                              taskId: nextId,
                              anchorMs: nextStartMs,
                            )
                          : null;
                  return (tasks: base, activeInterval: interval);
                },
                preservePausedTimer: true,
              );
          return;
        }
      }
      if (flushResult != null) {
        ref.read(timerProvider.notifier).commitBoundary(
              checkpointMs: cutoffMs,
              aggregateTasksTransform: (current) {
                final flushed = flushResult!.applyTo(current);
                return (
                  tasks: flushed.tasks,
                  activeInterval: flushed.nextInterval,
                );
              },
              preservePausedTimer: true,
              skipIfAlreadyPaused: true,
            );
      }
      return;
    }

    final updated = state.tasks.map((t) {
      if (t.id != id) return t;
      return t.copyWith(
        status: TaskStatus.completed,
        completedAtMs: () => cutoffMs,
        updatedAtMs: () => cutoffMs,
      );
    }).toList(growable: false);

    List<Task> markCompleted(List<Task> base) {
      return base.map((t) {
        if (t.id != id) return t;
        return t.copyWith(
          status: TaskStatus.completed,
          completedAtMs: () => cutoffMs,
          updatedAtMs: () => cutoffMs,
        );
      }).toList(growable: false);
    }

    if (!wasCurrentTask) {
      state = state.copyWith(tasks: updated);
      if (flushResult != null) {
        ref.read(timerProvider.notifier).commitBoundary(
              checkpointMs: cutoffMs,
              aggregateTasksTransform: (current) {
                final flushed = flushResult!.applyTo(current);
                return (
                  tasks: markCompleted(flushed.tasks),
                  activeInterval: flushed.nextInterval,
                );
              },
              preservePausedTimer: true,
            );
      } else {
        _commitTasksOnly(markCompleted);
      }
      return;
    }

    final pendingAfter = _pendingTasksFrom(updated);
    final shouldRunNext = runningPomodoro && pendingAfter.isNotEmpty;
    final nextActiveId = shouldRunNext ? pendingAfter.first.id : null;
    final nextActiveStartMs = shouldRunNext ? cutoffMs : null;

    state = state.copyWith(
      tasks: updated,
      activeIntervalTaskId: () => nextActiveId,
      activeIntervalStartMs: () => nextActiveStartMs,
    );

    if (runningPomodoro || flushResult != null) {
      ref.read(timerProvider.notifier).commitBoundary(
            checkpointMs: cutoffMs,
            aggregateTasksTransform: (current) {
              final flushed = flushResult != null
                  ? flushResult.applyTo(current)
                  : (
                      didApply: false,
                      tasks: current.tasks,
                      nextInterval: current.activeInterval,
                    );
              final nextTasks = markCompleted(flushed.tasks);
              final pendingInStore = _pendingTasksFrom(nextTasks);
              final ActiveIntervalRecord? interval =
                  current.timer.isRunning &&
                          current.timer.mode == TimerMode.pomodoro &&
                          pendingInStore.isNotEmpty
                      ? ActiveIntervalRecord(
                          taskId: pendingInStore.first.id,
                          anchorMs: cutoffMs,
                        )
                      : null;
              return (tasks: nextTasks, activeInterval: interval);
            },
            preservePausedTimer: true,
          );
    } else {
      _commitTasksOnly(markCompleted);
    }
  }

  void deleteTask(String id) {
    final initialIndex = state.tasks.indexWhere((t) => t.id == id);
    if (initialIndex == -1) return;

    final wasCurrentTask = state.activeTask?.id == id;
    final nowMs = ref.read(clockProvider).nowMs();
    final timerState = ref.read(timerProvider);
    final runningPomodoro =
        timerState.running && timerState.mode == TimerMode.pomodoro;
    final cutoffMs = runningPomodoro && timerState.endTimestampMs != null
        ? math.min(nowMs, timerState.endTimestampMs!)
        : nowMs;

    TaskFlushResult? flushResult;
    if (wasCurrentTask && state.hasActiveInterval) {
      flushResult = _flushInternal(
        nowMs: cutoffMs,
        maxEndMs: runningPomodoro ? timerState.endTimestampMs : null,
        keepRunning: false,
        persist: false,
      );
    }

    final taskIndex = state.tasks.indexWhere((t) => t.id == id);
    if (taskIndex == -1) return;

    final deletedTask = state.tasks[taskIndex];
    _lastDeletedTask = _DeletedTaskRecord(
      task: deletedTask,
      originalIndex: taskIndex,
    );
    _undoRevision++;

    final updated =
        state.tasks.where((t) => t.id != id).toList(growable: false);

    List<Task> removeDeleted(List<Task> base) {
      return base.where((t) => t.id != id).toList(growable: false);
    }

    ({List<Task> tasks, ActiveIntervalRecord? activeInterval})
        deleteAggregateTransform(PersistedAppState current) {
      final flushed = flushResult != null
          ? flushResult.applyTo(current)
          : (
              didApply: false,
              tasks: current.tasks,
              nextInterval: current.activeInterval,
            );
      return (
        tasks: removeDeleted(flushed.tasks),
        activeInterval: wasCurrentTask ? null : flushed.nextInterval,
      );
    }

    if (wasCurrentTask) {
      state = state.copyWith(
        tasks: updated,
        activeIntervalTaskId: () => null,
        activeIntervalStartMs: () => null,
      );
      if (runningPomodoro) {
        ref.read(timerProvider.notifier).pauseForTaskInterruption(
              cutoffMs: cutoffMs,
              aggregateTasksTransform: deleteAggregateTransform,
            );
      } else if (flushResult != null) {
        ref.read(timerProvider.notifier).commitBoundary(
              checkpointMs: cutoffMs,
              aggregateTasksTransform: deleteAggregateTransform,
              preservePausedTimer: true,
            );
      } else {
        _commitTasksOnly(removeDeleted);
      }
    } else {
      state = state.copyWith(tasks: updated);
      if (flushResult != null) {
        ref.read(timerProvider.notifier).commitBoundary(
              checkpointMs: cutoffMs,
              aggregateTasksTransform: deleteAggregateTransform,
              preservePausedTimer: true,
            );
      } else {
        _commitTasksOnly(removeDeleted);
      }
    }
  }

  void undoDeletion(int revision) {
    if (_lastDeletedTask == null) return;
    if (revision != _undoRevision) return;

    final activeIdBefore = state.activeTask?.id;
    final record = _lastDeletedTask!;
    final updatedTasks = [...state.tasks];
    final insertIndex = record.originalIndex.clamp(0, updatedTasks.length);
    updatedTasks.insert(insertIndex, record.task);

    final pendingAfter = _pendingTasksFrom(updatedTasks);
    final activeIdAfter = pendingAfter.isEmpty ? null : pendingAfter.first.id;
    final activeChanged = activeIdBefore != activeIdAfter;

    state = state.copyWith(
      tasks: updatedTasks,
      activeIntervalTaskId: activeChanged ? () => null : null,
      activeIntervalStartMs: activeChanged ? () => null : null,
    );

    final coordinator = ref.read(appStateCoordinatorProvider);
    final restoredTask = record.task;
    final originalIndex = record.originalIndex;

    List<Task> restoreTransform(List<Task> currentTasks) {
      if (currentTasks.any((t) => t.id == restoredTask.id)) {
        return currentTasks;
      }
      final next = [...currentTasks];
      final idx = originalIndex.clamp(0, next.length);
      next.insert(idx, restoredTask);
      return next;
    }

    if (activeChanged) {
      // Never auto-resume; clear activeInterval if restoring a task replaces
      // the current head active task while a timer is unexpectedly running.
      final future = coordinator.commitBoundary(
        transform: (current) {
          final nextTasks = restoreTransform(current.tasks);
          final nextInterval =
              AppStateCoordinator.buildValidatedInterval(
            timer: current.timer,
            checkpointMs: current.checkpointMs,
            tasks: nextTasks,
            taskId: current.activeInterval?.taskId,
            anchorMs: current.activeInterval?.anchorMs,
          );
          return current.copyWith(
            tasks: nextTasks,
            activeInterval: () => nextInterval,
          );
        },
      );
      coordinator.dispatch(future);
    } else {
      _commitTasksOnly(restoreTransform);
    }

    _lastDeletedTask = null;
  }

  void clearUndoRecord(int revision) {
    if (revision != _undoRevision) return;
    _lastDeletedTask = null;
  }

  void editTask(String id, String title, int targetMinutes) {
    final trimmed = title.trim();
    if (trimmed.isEmpty || targetMinutes <= 0) return;

    final nowMs = ref.read(clockProvider).nowMs();
    final isCurrentTask = state.activeTask?.id == id;
    final timerState = ref.read(timerProvider);
    final runningPomodoro =
        timerState.running && timerState.mode == TimerMode.pomodoro;
    final cutoffMs = runningPomodoro && timerState.endTimestampMs != null
        ? math.min(nowMs, timerState.endTimestampMs!)
        : nowMs;

    TaskFlushResult? flushResult;
    if (isCurrentTask && state.hasActiveInterval) {
      flushResult = _flushInternal(
        nowMs: cutoffMs,
        maxEndMs: runningPomodoro ? timerState.endTimestampMs : null,
        keepRunning: runningPomodoro,
        persist: false,
      );
    }

    Task? beforeEdit;
    for (final t in state.tasks) {
      if (t.id == id) {
        beforeEdit = t;
        break;
      }
    }
    if (beforeEdit == null) {
      if (flushResult != null) {
        ref.read(timerProvider.notifier).commitBoundary(
              checkpointMs: cutoffMs,
              aggregateTasksTransform: (current) {
                final flushed = flushResult!.applyTo(current);
                return (
                  tasks: flushed.tasks,
                  activeInterval: flushed.nextInterval,
                );
              },
              preservePausedTimer: true,
              skipIfAlreadyPaused: true,
            );
      }
      return;
    }

    final clampedMinutes = targetMinutes.clamp(
      AppConstants.minDurationMinutes,
      AppConstants.maxDurationMinutes,
    );

    final updatedTask = beforeEdit.copyWith(
      title: trimmed,
      targetMinutes: clampedMinutes,
      updatedAtMs: () => cutoffMs,
    );

    final updated = state.tasks
        .map((t) => t.id == id ? updatedTask : t)
        .toList(growable: false);

    state = state.copyWith(tasks: updated);

    List<Task> applyEdit(List<Task> base) {
      return base.map((t) {
        if (t.id != id) return t;
        return t.copyWith(
          title: trimmed,
          targetMinutes: clampedMinutes,
          updatedAtMs: () => cutoffMs,
        );
      }).toList(growable: false);
    }

    ({List<Task> tasks, ActiveIntervalRecord? activeInterval})
        editAggregateTransform(PersistedAppState current) {
      final flushed = flushResult != null
          ? flushResult.applyTo(current)
          : (
              didApply: false,
              tasks: current.tasks,
              nextInterval: current.activeInterval,
            );
      return (
        tasks: applyEdit(flushed.tasks),
        activeInterval: flushed.nextInterval,
      );
    }

    final Settings settings = ref.read<Settings>(settingsProvider);
    final isActiveAfterFlush = state.activeTask?.id == id;

    if (isActiveAfterFlush && settings.taskTimerMode == TaskTimerMode.timer) {
      if (settings.autoAdvanceTask) {
        if (updatedTask.focusedMs >= updatedTask.targetMs) {
          _completeExpiredWithZeroElapsed(
            nowMs: cutoffMs,
            settings: settings,
            keepRunning: runningPomodoro,
            priorAggregateTransform: editAggregateTransform,
          );
          return;
        }
      } else {
        final wasExpired = beforeEdit.focusedMs >= beforeEdit.targetMs;
        final isExpired = updatedTask.focusedMs >= updatedTask.targetMs;
        if (!wasExpired && isExpired) {
          _emitExpiryEvents(<String>[id]);
        }
      }
    }

    if (flushResult != null) {
      ref.read(timerProvider.notifier).commitBoundary(
            checkpointMs: cutoffMs,
            aggregateTasksTransform: editAggregateTransform,
            preservePausedTimer: true,
          );
    } else {
      _commitTasksOnly(applyEdit);
    }
  }

  void reorderTasks(int oldIndex, int newIndex) {
    if (oldIndex == newIndex) return;

    final pendingBefore = state.pendingTasks;
    if (oldIndex < 0 || oldIndex >= pendingBefore.length) return;
    if (newIndex < 0 || newIndex > pendingBefore.length) return;

    final firstActiveIdBefore =
        pendingBefore.isEmpty ? null : pendingBefore.first.id;
    final draggedId = pendingBefore[oldIndex].id;

    final simulated = [...pendingBefore];
    final draggedItem = simulated.removeAt(oldIndex);
    simulated.insert(newIndex, draggedItem);
    final firstActiveIdAfter = simulated.isEmpty ? null : simulated.first.id;
    final currentTaskChanged = firstActiveIdBefore != firstActiveIdAfter;

    final nowMs = ref.read(clockProvider).nowMs();
    final timerState = ref.read(timerProvider);
    final runningPomodoro =
        timerState.running && timerState.mode == TimerMode.pomodoro;
    final cutoffMs = runningPomodoro && timerState.endTimestampMs != null
        ? math.min(nowMs, timerState.endTimestampMs!)
        : nowMs;

    if (currentTaskChanged && runningPomodoro) {
      TaskFlushResult? flushResult;
      if (state.hasActiveInterval) {
        flushResult = _flushInternal(
          nowMs: cutoffMs,
          maxEndMs: timerState.endTimestampMs,
          keepRunning: false,
          persist: false,
        );
      }

      final pendingAfterFlush = state.pendingTasks;
      final currentIdx = pendingAfterFlush.indexWhere((t) => t.id == draggedId);
      final priorityUpdates = <String, int>{};
      final List<Task> updatedTasks;
      if (currentIdx == -1) {
        updatedTasks = state.tasks;
      } else {
        final reordered = _reorderPending(
          pending: pendingAfterFlush,
          oldIndex: currentIdx,
          newIndex: newIndex.clamp(0, pendingAfterFlush.length - 1),
        );
        for (var i = 0; i < reordered.length; i++) {
          priorityUpdates[reordered[i].id] = i;
        }
        updatedTasks = _applyPriorityMap(state.tasks, priorityUpdates, cutoffMs);
      }

      state = state.copyWith(
        tasks: updatedTasks,
        activeIntervalTaskId: () => null,
        activeIntervalStartMs: () => null,
      );

      ({List<Task> tasks, ActiveIntervalRecord? activeInterval})
          combinedTransform(PersistedAppState current) {
        final flushed = flushResult != null
            ? flushResult.applyTo(current)
            : (
                didApply: false,
                tasks: current.tasks,
                nextInterval: current.activeInterval,
              );
        final nextTasks = priorityUpdates.isEmpty
            ? flushed.tasks
            : _applyPriorityMap(flushed.tasks, priorityUpdates, cutoffMs);
        return (tasks: nextTasks, activeInterval: null);
      }

      ref.read(timerProvider.notifier).pauseForTaskInterruption(
            cutoffMs: cutoffMs,
            aggregateTasksTransform: combinedTransform,
          );
      return;
    }

    final reordered = _reorderPending(
      pending: pendingBefore,
      oldIndex: oldIndex,
      newIndex: newIndex,
    );
    final priorityUpdates = <String, int>{
      for (var i = 0; i < reordered.length; i++) reordered[i].id: i,
    };
    final updatedTasks = _applyPriorityMap(state.tasks, priorityUpdates, nowMs);

    state = state.copyWith(tasks: updatedTasks);
    _commitTasksOnly(
      (currentTasks) => _applyPriorityMap(currentTasks, priorityUpdates, nowMs),
    );
  }

  void deleteAllCompleted() {
    final updated = state.tasks
        .where((t) => t.status == TaskStatus.active)
        .toList(growable: false);

    state = state.copyWith(tasks: updated);
    _commitTasksOnly(
      (currentTasks) => currentTasks
          .where((t) => t.status == TaskStatus.active)
          .toList(growable: false),
    );
  }

  void moveTaskPriority(String id, {required bool moveUp}) {
    final sorted = state.sortedTasks;
    final idx = sorted.indexWhere((t) => t.id == id);
    if (idx == -1) return;

    final swapIdx = moveUp ? idx - 1 : idx + 1;
    if (swapIdx < 0 || swapIdx >= sorted.length) return;

    final t1 = sorted[idx];
    final t2 = sorted[swapIdx];
    final nowMs = ref.read(clockProvider).nowMs();
    final timerState = ref.read(timerProvider);
    final runningPomodoro =
        timerState.running && timerState.mode == TimerMode.pomodoro;
    final cutoffMs = runningPomodoro && timerState.endTimestampMs != null
        ? math.min(nowMs, timerState.endTimestampMs!)
        : nowMs;

    final headBefore = state.activeTask?.id;
    final priorityUpdates = <String, int>{
      t1.id: t2.priority,
      t2.id: t1.priority,
    };
    final simulated = _applyPriorityMap(state.tasks, priorityUpdates, nowMs);
    final pendingAfter = _pendingTasksFrom(simulated);
    final headAfter = pendingAfter.isEmpty ? null : pendingAfter.first.id;
    final headChanged = headBefore != headAfter;

    if (headChanged && runningPomodoro) {
      TaskFlushResult? flushResult;
      if (state.hasActiveInterval) {
        flushResult = _flushInternal(
          nowMs: cutoffMs,
          maxEndMs: timerState.endTimestampMs,
          keepRunning: false,
          persist: false,
        );
      }

      final updated = _applyPriorityMap(state.tasks, priorityUpdates, cutoffMs);
      state = state.copyWith(
        tasks: updated,
        activeIntervalTaskId: () => null,
        activeIntervalStartMs: () => null,
      );

      ({List<Task> tasks, ActiveIntervalRecord? activeInterval})
          combinedTransform(PersistedAppState current) {
        final flushed = flushResult != null
            ? flushResult.applyTo(current)
            : (
                didApply: false,
                tasks: current.tasks,
                nextInterval: current.activeInterval,
              );
        return (
          tasks: _applyPriorityMap(flushed.tasks, priorityUpdates, cutoffMs),
          activeInterval: null,
        );
      }

      ref.read(timerProvider.notifier).pauseForTaskInterruption(
            cutoffMs: cutoffMs,
            aggregateTasksTransform: combinedTransform,
          );
      return;
    }

    state = state.copyWith(tasks: simulated);
    _commitTasksOnly(
      (currentTasks) => _applyPriorityMap(currentTasks, priorityUpdates, nowMs),
    );
  }

  void _onSettingsChanged(Settings? prev, Settings next) {
    if (prev == null) return;
    final timingChanged = prev.taskTimerMode != next.taskTimerMode ||
        prev.autoAdvanceTask != next.autoAdvanceTask;
    if (!timingChanged) return;

    final nowMs = ref.read(clockProvider).nowMs();
    final timerState = ref.read(timerProvider);
    final runningPomodoro =
        timerState.running && timerState.mode == TimerMode.pomodoro;
    final cutoffMs = runningPomodoro && timerState.endTimestampMs != null
        ? math.min(nowMs, timerState.endTimestampMs!)
        : nowMs;

    // Flush any active interval under the previous mode before interpreting the
    // new mode so elapsed time is never credited under the wrong rules.
    TaskFlushResult? flushResult;
    if (state.hasActiveInterval) {
      flushResult = _flushInternal(
        nowMs: cutoffMs,
        maxEndMs: runningPomodoro ? timerState.endTimestampMs : null,
        keepRunning: runningPomodoro,
        persist: false,
        settingsOverride: prev,
      );
    }

    final active = state.activeTask;
    if (active != null &&
        next.taskTimerMode == TaskTimerMode.timer &&
        next.autoAdvanceTask &&
        active.focusedMs >= active.targetMs) {
      _completeExpiredWithZeroElapsed(
        nowMs: cutoffMs,
        settings: next,
        keepRunning: runningPomodoro,
        priorAggregateTransform: flushResult == null
            ? null
            : (current) {
                final flushed = flushResult!.applyTo(current);
                return (
                  tasks: flushed.tasks,
                  activeInterval: flushed.nextInterval,
                );
              },
      );
      return;
    }

    if (flushResult != null) {
      ref.read(timerProvider.notifier).commitBoundary(
            checkpointMs: cutoffMs,
            aggregateTasksTransform: (current) {
              final flushed = flushResult!.applyTo(current);
              return (
                tasks: flushed.tasks,
                activeInterval: flushed.nextInterval,
              );
            },
            preservePausedTimer: true,
            skipIfAlreadyPaused: true,
          );
    }

    if (active == null) return;

    if (next.taskTimerMode == TaskTimerMode.timer &&
        !next.autoAdvanceTask &&
        prev.taskTimerMode == TaskTimerMode.stopwatch) {
      final snapshot = TaskTiming.evaluateTask(
        task: active.toTimingEntry(),
        mode: next.taskTimerMode,
        autoAdvanceTask: false,
      );
      if (snapshot.isExpired) {
        _emitExpiryEvents(<String>[active.id]);
      }
    }
  }

  void _completeExpiredWithZeroElapsed({
    required int nowMs,
    required Settings settings,
    required bool keepRunning,
    AggregateTasksTransform? priorAggregateTransform,
  }) {
    final pending = state.pendingTasks;
    if (pending.isEmpty) return;

    final result = TaskTiming.applyElapsedMs(
      activeQueue:
          pending.map((t) => t.toTimingEntry()).toList(growable: false),
      mode: settings.taskTimerMode,
      autoAdvanceTask: settings.autoAdvanceTask,
      elapsedMs: 0,
      nextAnchorMs: nowMs,
    );

    final updatedTasks = _applyQueueResultToTasks(
      currentTasks: state.tasks,
      result: result,
      timestampMs: nowMs,
    );

    final shouldRunNext = keepRunning && result.hasActiveTask;
    final nextTaskId = shouldRunNext ? result.updatedQueue.first.id : null;
    final nextStartMs = shouldRunNext ? nowMs : null;

    state = state.copyWith(
      tasks: updatedTasks,
      activeIntervalTaskId: () => nextTaskId,
      activeIntervalStartMs: () => nextStartMs,
    );

    _emitExpiryEvents(result.newlyExpiredTaskIds);

    ({List<Task> tasks, ActiveIntervalRecord? activeInterval})
        combinedAggregateTransform(PersistedAppState current) {
      final base = priorAggregateTransform != null
          ? priorAggregateTransform(current)
          : (tasks: current.tasks, activeInterval: current.activeInterval);
      final pendingInStore = _pendingTasksFrom(base.tasks);
      if (pendingInStore.isEmpty) {
        return (tasks: base.tasks, activeInterval: null);
      }
      final storeResult = TaskTiming.applyElapsedMs(
        activeQueue: pendingInStore
            .map((t) => t.toTimingEntry())
            .toList(growable: false),
        mode: settings.taskTimerMode,
        autoAdvanceTask: settings.autoAdvanceTask,
        elapsedMs: 0,
        nextAnchorMs: nowMs,
      );
      final nextTasks = _applyQueueResultToTasks(
        currentTasks: base.tasks,
        result: storeResult,
        timestampMs: nowMs,
      );
      final ActiveIntervalRecord? nextInterval = keepRunning &&
              current.timer.isRunning &&
              current.timer.mode == TimerMode.pomodoro &&
              storeResult.hasActiveTask
          ? ActiveIntervalRecord(
              taskId: storeResult.updatedQueue.first.id,
              anchorMs: nowMs,
            )
          : null;
      return (tasks: nextTasks, activeInterval: nextInterval);
    }

    ref.read(timerProvider.notifier).commitBoundary(
          checkpointMs: nowMs,
          aggregateTasksTransform: combinedAggregateTransform,
          preservePausedTimer: true,
        );
  }

  TaskFlushResult? _flushInternal({
    required int nowMs,
    required int? maxEndMs,
    required bool keepRunning,
    bool persist = true,
    Settings? settingsOverride,
  }) {
    final anchorTaskId = state.activeIntervalTaskId;
    final anchorStartMs = state.activeIntervalStartMs;
    if (anchorTaskId == null || anchorStartMs == null) return null;

    final cutoffMs = maxEndMs != null ? math.min(nowMs, maxEndMs) : nowMs;
    final pending = state.pendingTasks;

    if (pending.isEmpty || pending.first.id != anchorTaskId) {
      state = state.copyWith(
        activeIntervalTaskId: () => null,
        activeIntervalStartMs: () => null,
      );
      const flushResult = TaskFlushResult(
        flushSpec: null,
        nextActiveTaskId: null,
        nextActiveStartMs: null,
      );
      if (persist) {
        ref.read(timerProvider.notifier).commitBoundary(
              checkpointMs: cutoffMs,
              aggregateTasksTransform: (current) {
                final flushed = flushResult.applyTo(current);
                return (
                  tasks: flushed.tasks,
                  activeInterval: flushed.nextInterval,
                );
              },
              preservePausedTimer: true,
              skipIfAlreadyPaused: true,
            );
      }
      return flushResult;
    }

    final Settings settings =
        settingsOverride ?? ref.read<Settings>(settingsProvider);
    final result = TaskTiming.applyTimestamps(
      activeQueue:
          pending.map((t) => t.toTimingEntry()).toList(growable: false),
      mode: settings.taskTimerMode,
      autoAdvanceTask: settings.autoAdvanceTask,
      anchorMs: anchorStartMs,
      nowMs: cutoffMs,
    );

    final updatedTasks = _applyQueueResultToTasks(
      currentTasks: state.tasks,
      result: result,
      timestampMs: cutoffMs,
    );

    final nextTaskId =
        keepRunning && result.hasActiveTask ? result.updatedQueue.first.id : null;
    final nextStartMs =
        keepRunning && result.hasActiveTask ? result.nextAnchorMs : null;

    final anchorChanged =
        anchorTaskId != nextTaskId || anchorStartMs != nextStartMs;
    final tasksChanged = result.elapsedMs > 0 ||
        result.completedTasks.isNotEmpty ||
        result.newlyExpiredTaskIds.isNotEmpty;

    if (!anchorChanged && !tasksChanged) {
      return null;
    }

    state = state.copyWith(
      tasks: updatedTasks,
      activeIntervalTaskId: () => nextTaskId,
      activeIntervalStartMs: () => nextStartMs,
    );

    _emitExpiryEvents(result.newlyExpiredTaskIds);

    final flushResult = TaskFlushResult(
      flushSpec: TaskFlushSpec(
        expectedTaskId: anchorTaskId,
        cutoffMs: cutoffMs,
        keepRunning: keepRunning,
        taskTimerMode: settings.taskTimerMode,
        autoAdvanceTask: settings.autoAdvanceTask,
      ),
      nextActiveTaskId: nextTaskId,
      nextActiveStartMs: nextStartMs,
    );
    if (persist) {
      ref.read(timerProvider.notifier).commitBoundary(
            checkpointMs: cutoffMs,
            aggregateTasksTransform: (current) {
              final flushed = flushResult.applyTo(current);
              return (
                tasks: flushed.tasks,
                activeInterval: flushed.nextInterval,
              );
            },
            preservePausedTimer: true,
            skipIfAlreadyPaused: true,
          );
    }
    return flushResult;
  }

  void _syncAnchorWithCurrentTimer({required int nowMs}) {
    final pending = state.pendingTasks;
    final shouldRun = _isPomodoroRunning() && pending.isNotEmpty;
    state = state.copyWith(
      activeIntervalTaskId: () => shouldRun ? pending.first.id : null,
      activeIntervalStartMs: () => shouldRun ? nowMs : null,
    );
  }

  bool _isPomodoroRunning() {
    final timerState = ref.read(timerProvider);
    return timerState.running && timerState.mode == TimerMode.pomodoro;
  }

  void _emitExpiryEvents(List<String> taskIds) {
    if (taskIds.isEmpty) return;
    _lastExpiredTaskIds = List<String>.unmodifiable(taskIds);
    _expiryRevision++;
  }

  void _commitTasksOnly(TasksTransform transform) {
    final coordinator = ref.read(appStateCoordinatorProvider);
    final future = coordinator.commitTasksOnly(
      (current) => transform(current.tasks),
    );
    coordinator.dispatch(future);
  }

  static List<Task> _pendingTasksFrom(List<Task> tasks) {
    final copy = [...tasks];
    copy.sort((a, b) => a.priority.compareTo(b.priority));
    return copy.where((t) => t.status == TaskStatus.active).toList();
  }

  static List<Task> _applyQueueResultToTasks({
    required List<Task> currentTasks,
    required TaskTimingQueueResult result,
    required int timestampMs,
  }) {
    final completedById = <String, TaskTimingEntry>{
      for (final entry in result.completedTasks) entry.id: entry,
    };
    final updatedById = <String, TaskTimingEntry>{
      for (final entry in result.updatedQueue) entry.id: entry,
    };

    return currentTasks.map((task) {
      final completed = completedById[task.id];
      if (completed != null) {
        return task.copyWith(
          focusedMs: completed.normalizedFocusedMs,
          status: TaskStatus.completed,
          completedAtMs: () => timestampMs,
          updatedAtMs: () => timestampMs,
        );
      }

      final updated = updatedById[task.id];
      if (updated != null && updated.normalizedFocusedMs != task.focusedMs) {
        return task.copyWith(
          focusedMs: updated.normalizedFocusedMs,
          updatedAtMs: () => timestampMs,
        );
      }

      return task;
    }).toList(growable: false);
  }

  static List<Task> _reorderPending({
    required List<Task> pending,
    required int oldIndex,
    required int newIndex,
  }) {
    final updatedPending = [...pending];
    final item = updatedPending.removeAt(oldIndex);
    updatedPending.insert(newIndex, item);
    return updatedPending;
  }

  static List<Task> _applyPriorityMap(
    List<Task> tasks,
    Map<String, int> priorityUpdates,
    int nowMs,
  ) {
    return tasks.map((t) {
      final nextPriority = priorityUpdates[t.id];
      if (nextPriority == null) return t;
      return t.copyWith(priority: nextPriority, updatedAtMs: () => nowMs);
    }).toList(growable: false);
  }
}
