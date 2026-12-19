import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../core/constants/app_constants.dart';
import '../../../shared/providers/app_providers.dart';
import '../../settings/domain/settings.dart';
import '../../settings/presentation/settings_notifier.dart';
import '../../timer/domain/timer_mode.dart';
import '../../timer/presentation/timer_notifier.dart';
import '../domain/task.dart';
import '../domain/task_repository.dart';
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
  int _snapshotRevision = 0;

  bool get hasUndoRecord => _lastDeletedTask != null;
  int get undoRevision => _undoRevision;

  List<String> get lastExpiredTaskIds => _lastExpiredTaskIds;
  int get expiryRevision => _expiryRevision;

  int get snapshotRevision => _snapshotRevision;

  @override
  TasksState build() {
    final recovery = ref.read(coldStartRecoveryProvider);
    _snapshotRevision = recovery.tasksSnapshot.snapshotRevision;
    _lastExpiredTaskIds =
        List<String>.unmodifiable(recovery.newlyExpiredTaskIds);
    _expiryRevision = recovery.newlyExpiredTaskIds.isEmpty ? 0 : 1;

    ref.listen<Settings>(settingsProvider, _onSettingsChanged);

    return TasksState(
      tasks: recovery.tasksSnapshot.tasks,
      activeIntervalTaskId: recovery.tasksSnapshot.activeIntervalTaskId,
      activeIntervalStartMs: recovery.tasksSnapshot.activeIntervalStartMs,
    );
  }

  TasksSnapshot currentSnapshot({bool incrementRevision = false}) {
    final rev = incrementRevision ? ++_snapshotRevision : _snapshotRevision;
    return TasksSnapshot(
      tasks: state.tasks,
      activeIntervalTaskId: state.activeIntervalTaskId,
      activeIntervalStartMs: state.activeIntervalStartMs,
      snapshotRevision: rev,
    );
  }

  void setDraftTitle(String title) {
    state = state.copyWith(draftTitle: title);
  }

  void setDraftMinutes(String minutes) {
    state = state.copyWith(draftMinutes: minutes);
  }

  /// Starts a fresh active interval for the current head active task.
  ///
  /// Idempotent when an interval is already running for that exact task.
  /// Returns the resulting [TasksSnapshot] so callers coordinating a unified
  /// checkpoint can persist tasks, timer, and checkpoint in strict order.
  TasksSnapshot startActiveInterval({
    required int atMs,
    bool persist = true,
  }) {
    final active = state.activeTask;
    if (active == null) {
      if (state.hasActiveInterval) {
        state = state.copyWith(
          activeIntervalTaskId: () => null,
          activeIntervalStartMs: () => null,
        );
        final snapshot = currentSnapshot(incrementRevision: true);
        if (persist) _saveSnapshot(snapshot);
        return snapshot;
      }
      return currentSnapshot();
    }

    if (state.activeIntervalTaskId == active.id &&
        state.activeIntervalStartMs != null) {
      return currentSnapshot();
    }

    state = state.copyWith(
      activeIntervalTaskId: () => active.id,
      activeIntervalStartMs: () => atMs,
    );
    final snapshot = currentSnapshot(incrementRevision: true);
    if (persist) _saveSnapshot(snapshot);
    return snapshot;
  }

  /// Flushes accumulated task time against [TaskTiming] and atomically updates
  /// both the task queue and interval anchor.
  ///
  /// Returns the updated [TasksSnapshot] when state changed, or `null` when
  /// no flush update occurred.
  TasksSnapshot? flushActiveInterval({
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

  /// Runs lightweight in-memory checks on timer ticks and persists a unified
  /// recovery checkpoint only when a task expires/advances or the 30-second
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
      final updatedSnapshot = _flushInternal(
        nowMs: cutoffMs,
        maxEndMs: maxEndMs,
        keepRunning: runningPomodoro,
        persist: false,
      );
      if (updatedSnapshot != null) {
        if (runningPomodoro) {
          ref.read(timerProvider.notifier).commitUnifiedCheckpoint(
                checkpointMs: cutoffMs,
                tasksSnapshot: updatedSnapshot,
                persistTasks: true,
              );
        } else {
          _saveSnapshot(updatedSnapshot);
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
      final updatedSnapshot = _flushInternal(
        nowMs: cutoffMs,
        maxEndMs: maxEndMs,
        keepRunning: true,
        persist: false,
      );
      if (updatedSnapshot != null) {
        if (_isPomodoroRunning()) {
          ref.read(timerProvider.notifier).commitUnifiedCheckpoint(
                checkpointMs: cutoffMs,
                tasksSnapshot: updatedSnapshot,
                persistTasks: true,
              );
        } else {
          _saveSnapshot(updatedSnapshot);
        }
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

    if (shouldStartInterval) {
      final timerState = ref.read(timerProvider);
      final cutoffMs = timerState.endTimestampMs != null
          ? math.min(nowMs, timerState.endTimestampMs!)
          : nowMs;
      final snapshot = currentSnapshot(incrementRevision: true);
      ref.read(timerProvider.notifier).commitUnifiedCheckpoint(
            checkpointMs: cutoffMs,
            tasksSnapshot: snapshot,
            persistTasks: true,
          );
    } else {
      _persist();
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

    if (wasCurrentTask && state.hasActiveInterval) {
      _flushInternal(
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
          final snapshot = currentSnapshot(incrementRevision: true);
          ref.read(timerProvider.notifier).commitUnifiedCheckpoint(
                checkpointMs: cutoffMs,
                tasksSnapshot: snapshot,
                persistTasks: true,
              );
          return;
        }
      }
      _persist();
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

    if (!wasCurrentTask) {
      state = state.copyWith(tasks: updated);
      _persist();
      return;
    }

    final pendingAfter = _pendingTasksFrom(updated);
    final shouldRunNext = runningPomodoro && pendingAfter.isNotEmpty;
    state = state.copyWith(
      tasks: updated,
      activeIntervalTaskId: () => shouldRunNext ? pendingAfter.first.id : null,
      activeIntervalStartMs: () => shouldRunNext ? cutoffMs : null,
    );

    if (runningPomodoro) {
      final snapshot = currentSnapshot(incrementRevision: true);
      ref.read(timerProvider.notifier).commitUnifiedCheckpoint(
            checkpointMs: cutoffMs,
            tasksSnapshot: snapshot,
            persistTasks: true,
          );
    } else {
      _persist();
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

    if (wasCurrentTask && state.hasActiveInterval) {
      _flushInternal(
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

    if (wasCurrentTask) {
      state = state.copyWith(
        tasks: updated,
        activeIntervalTaskId: () => null,
        activeIntervalStartMs: () => null,
      );
      if (runningPomodoro) {
        // Bump snapshot revision and let pauseForTaskInterruption commit the
        // unified task + timer + checkpoint boundary.
        _snapshotRevision++;
        ref.read(timerProvider.notifier).pauseForTaskInterruption();
      } else {
        _persist();
      }
    } else {
      state = state.copyWith(tasks: updated);
      _persist();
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
    _persist();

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

    TasksSnapshot? flushedSnapshot;
    if (isCurrentTask && state.hasActiveInterval) {
      flushedSnapshot = _flushInternal(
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
      if (flushedSnapshot != null && runningPomodoro) {
        ref.read(timerProvider.notifier).commitUnifiedCheckpoint(
              checkpointMs: cutoffMs,
              tasksSnapshot: flushedSnapshot,
              persistTasks: true,
            );
      } else {
        _persist();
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

    final Settings settings = ref.read<Settings>(settingsProvider);
    final isActiveAfterFlush = state.activeTask?.id == id;

    if (isActiveAfterFlush && settings.taskTimerMode == TaskTimerMode.timer) {
      if (settings.autoAdvanceTask) {
        if (updatedTask.focusedMs >= updatedTask.targetMs) {
          _completeExpiredWithZeroElapsed(
            nowMs: cutoffMs,
            settings: settings,
            keepRunning: runningPomodoro,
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

    if (flushedSnapshot != null && runningPomodoro) {
      final snapshot = currentSnapshot(incrementRevision: true);
      ref.read(timerProvider.notifier).commitUnifiedCheckpoint(
            checkpointMs: cutoffMs,
            tasksSnapshot: snapshot,
            persistTasks: true,
          );
    } else {
      _persist();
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
      if (state.hasActiveInterval) {
        _flushInternal(
          nowMs: cutoffMs,
          maxEndMs: timerState.endTimestampMs,
          keepRunning: false,
          persist: false,
        );
      }

      final pendingAfterFlush = state.pendingTasks;
      final currentIdx = pendingAfterFlush.indexWhere((t) => t.id == draggedId);
      final updatedTasks = currentIdx == -1
          ? state.tasks
          : _applyPriorityReorder(
              tasks: state.tasks,
              pending: pendingAfterFlush,
              oldIndex: currentIdx,
              newIndex: newIndex.clamp(0, pendingAfterFlush.length - 1),
              nowMs: cutoffMs,
            );

      state = state.copyWith(
        tasks: updatedTasks,
        activeIntervalTaskId: () => null,
        activeIntervalStartMs: () => null,
      );
      _snapshotRevision++;
      ref.read(timerProvider.notifier).pauseForTaskInterruption();
      return;
    }

    final updatedTasks = _applyPriorityReorder(
      tasks: state.tasks,
      pending: pendingBefore,
      oldIndex: oldIndex,
      newIndex: newIndex,
      nowMs: nowMs,
    );

    state = state.copyWith(tasks: updatedTasks);
    _persist();
  }

  void deleteAllCompleted() {
    final updated = state.tasks
        .where((t) => t.status == TaskStatus.active)
        .toList(growable: false);

    state = state.copyWith(tasks: updated);
    _persist();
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

    final updated = state.tasks.map((t) {
      if (t.id == t1.id) {
        return t.copyWith(priority: t2.priority, updatedAtMs: () => nowMs);
      }
      if (t.id == t2.id) {
        return t.copyWith(priority: t1.priority, updatedAtMs: () => nowMs);
      }
      return t;
    }).toList(growable: false);

    state = state.copyWith(tasks: updated);
    _persist();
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
    TasksSnapshot? flushedSnapshot;
    if (state.hasActiveInterval) {
      flushedSnapshot = _flushInternal(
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
      );
      return;
    }

    if (flushedSnapshot != null) {
      if (runningPomodoro) {
        ref.read(timerProvider.notifier).commitUnifiedCheckpoint(
              checkpointMs: cutoffMs,
              tasksSnapshot: flushedSnapshot,
              persistTasks: true,
            );
      } else {
        _saveSnapshot(flushedSnapshot);
      }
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
    state = state.copyWith(
      tasks: updatedTasks,
      activeIntervalTaskId:
          () => shouldRunNext ? result.updatedQueue.first.id : null,
      activeIntervalStartMs: () => shouldRunNext ? nowMs : null,
    );

    _emitExpiryEvents(result.newlyExpiredTaskIds);

    if (keepRunning) {
      final snapshot = currentSnapshot(incrementRevision: true);
      ref.read(timerProvider.notifier).commitUnifiedCheckpoint(
            checkpointMs: nowMs,
            tasksSnapshot: snapshot,
            persistTasks: true,
          );
    } else {
      _persist();
    }
  }

  TasksSnapshot? _flushInternal({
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
      final snapshot = currentSnapshot(incrementRevision: true);
      if (persist) _saveSnapshot(snapshot);
      return snapshot;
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

    final snapshot = currentSnapshot(incrementRevision: true);
    if (persist) {
      _saveSnapshot(snapshot);
    }
    return snapshot;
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

  void _persist() {
    _saveSnapshot(currentSnapshot(incrementRevision: true));
  }

  void _saveSnapshot(TasksSnapshot snapshot) {
    ref.read(taskRepositoryProvider).save(snapshot);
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

  static List<Task> _applyPriorityReorder({
    required List<Task> tasks,
    required List<Task> pending,
    required int oldIndex,
    required int newIndex,
    required int nowMs,
  }) {
    final updatedPending = [...pending];
    final item = updatedPending.removeAt(oldIndex);
    updatedPending.insert(newIndex, item);

    return tasks.map((t) {
      final newIdx = updatedPending.indexWhere((p) => p.id == t.id);
      if (newIdx == -1) return t;
      return t.copyWith(priority: newIdx, updatedAtMs: () => nowMs);
    }).toList(growable: false);
  }
}
