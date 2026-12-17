import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../core/constants/app_constants.dart';
import '../../../shared/providers/app_providers.dart';
import '../../timer/presentation/timer_notifier.dart';
import '../domain/task.dart';

@immutable
class TasksState {
  const TasksState({
    required this.tasks,
    this.draftTitle = '',
    this.draftMinutes = '${AppConstants.defaultTaskMinutes}',
  });

  final List<Task> tasks;
  final String draftTitle;
  final String draftMinutes;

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
  }) {
    return TasksState(
      tasks: tasks ?? this.tasks,
      draftTitle: draftTitle ?? this.draftTitle,
      draftMinutes: draftMinutes ?? this.draftMinutes,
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

  _DeletedTaskRecord? _lastDeletedTask;
  Timer? _undoTimer;

  bool get hasUndoRecord => _lastDeletedTask != null;

  @override
  TasksState build() {
    final snapshot = ref.read(taskRepositoryProvider).load();
    return TasksState(
      tasks: snapshot.tasks,
    );
  }

  void setDraftTitle(String title) {
    state = state.copyWith(draftTitle: title);
  }

  void setDraftMinutes(String minutes) {
    state = state.copyWith(draftMinutes: minutes);
  }

  void addTask({required String title, required int targetMinutes}) {
    final trimmed = title.trim();
    if (trimmed.isEmpty || targetMinutes <= 0) return;

    final nowMs = ref.read(clockProvider).nowMs();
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
      completedSeconds: 0,
      status: TaskStatus.active,
      priority: nextPriority,
      createdAtMs: nowMs,
      updatedAtMs: nowMs,
    );

    final updatedTasks = [...state.tasks, newTask];

    state = state.copyWith(
      tasks: updatedTasks,
      draftTitle: '',
      draftMinutes: '${AppConstants.defaultTaskMinutes}',
    );
    _persist();
  }

  void completeTask(String id) {
    final wasActive = state.activeTask?.id == id;
    final nowMs = ref.read(clockProvider).nowMs();
    final updated = state.tasks.map((t) {
      if (t.id != id) return t;
      return t.copyWith(
        status: TaskStatus.completed,
        completedAtMs: () => nowMs,
        updatedAtMs: () => nowMs,
      );
    }).toList(growable: false);

    state = state.copyWith(tasks: updated);

    if (wasActive) {
      advanceTask();
    } else {
      _persist();
    }
  }

  void deleteTask(String id) {
    final taskIndex = state.tasks.indexWhere((t) => t.id == id);
    if (taskIndex == -1) return;

    final deletedTask = state.tasks[taskIndex];
    _lastDeletedTask = _DeletedTaskRecord(
      task: deletedTask,
      originalIndex: taskIndex,
    );

    final wasCurrentTask = state.activeTask?.id == id;

    final updated =
        state.tasks.where((t) => t.id != id).toList(growable: false);

    state = state.copyWith(tasks: updated);
    _persist();
    _startUndoTimer();

    if (wasCurrentTask) {
      advanceTask();
      ref.read(timerProvider.notifier).pauseForTaskInterruption();
    }
  }

  void undoDeletion() {
    if (_lastDeletedTask == null) return;

    final record = _lastDeletedTask!;
    final updatedTasks = [...state.tasks];
    final insertIndex = record.originalIndex.clamp(0, updatedTasks.length);
    updatedTasks.insert(insertIndex, record.task);

    state = state.copyWith(tasks: updatedTasks);
    _persist();

    _lastDeletedTask = null;
  }

  void clearUndoRecord() {
    _lastDeletedTask = null;
    _undoTimer?.cancel();
    _undoTimer = null;
  }

  void _startUndoTimer() {
    _undoTimer?.cancel();
    _undoTimer = Timer(const Duration(seconds: 5), () {
      if (_lastDeletedTask != null) {
        _lastDeletedTask = null;
        _undoTimer = null;
      }
    });
  }

  void advanceTask() {
    _persist();
  }

  void editTask(String id, String title, int targetMinutes) {
    final trimmed = title.trim();
    if (trimmed.isEmpty || targetMinutes <= 0) return;

    final nowMs = ref.read(clockProvider).nowMs();
    final updated = state.tasks.map((t) {
      if (t.id != id) return t;
      return t.copyWith(
        title: trimmed,
        targetMinutes: targetMinutes.clamp(
          AppConstants.minDurationMinutes,
          AppConstants.maxDurationMinutes,
        ),
        updatedAtMs: () => nowMs,
      );
    }).toList(growable: false);

    state = state.copyWith(tasks: updated);
    _persist();
  }

  void reorderTasks(int oldIndex, int newIndex) {
    if (oldIndex == newIndex) return;

    final pendingBefore = state.pendingTasks;
    final firstActiveIdBefore = pendingBefore.isEmpty
        ? null
        : pendingBefore.first.id;

    if (oldIndex < 0 || oldIndex >= pendingBefore.length) return;
    if (newIndex < 0 || newIndex > pendingBefore.length) return;

    final item = pendingBefore[oldIndex];
    final updatedPending = [...pendingBefore];
    updatedPending.removeAt(oldIndex);
    updatedPending.insert(newIndex, item);

    final nowMs = ref.read(clockProvider).nowMs();
    final updatedTasks = state.tasks.map((t) {
      final newIdx = updatedPending.indexWhere((p) => p.id == t.id);
      if (newIdx == -1) return t;
      return t.copyWith(priority: newIdx, updatedAtMs: () => nowMs);
    }).toList(growable: false);

    state = state.copyWith(tasks: updatedTasks);
    _persist();

    final pendingAfter = state.pendingTasks;
    final firstActiveIdAfter = pendingAfter.isEmpty
        ? null
        : pendingAfter.first.id;

    if (firstActiveIdBefore != firstActiveIdAfter &&
        ref.read(timerProvider).running &&
        ref.read(timerProvider).mode.name == 'pomodoro') {
      ref.read(timerProvider.notifier).pauseForTaskInterruption();
    }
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

  void recordFocusDelta(String taskId, int deltaSeconds) {
    if (deltaSeconds <= 0) return;

    Task? target;
    for (final t in state.tasks) {
      if (t.id == taskId) {
        target = t;
        break;
      }
    }
    if (target == null || target.status == TaskStatus.completed) return;

    final nowMs = ref.read(clockProvider).nowMs();
    final newCompletedSeconds = target.completedSeconds + deltaSeconds;

    final updated = state.tasks.map((t) {
      if (t.id != taskId) return t;
      return t.copyWith(
        completedSeconds: newCompletedSeconds,
        updatedAtMs: () => nowMs,
      );
    }).toList(growable: false);

    state = state.copyWith(tasks: updated);

    if (newCompletedSeconds >= target.targetSeconds) {
      completeTask(taskId);
    } else {
      _persist();
    }
  }

  void _persist() {
    ref.read(taskRepositoryProvider).save(state.tasks);
  }
}
