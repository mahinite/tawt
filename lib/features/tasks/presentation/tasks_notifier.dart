import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../core/constants/app_constants.dart';
import '../../../shared/providers/app_providers.dart';
import '../../settings/presentation/settings_notifier.dart';
import '../domain/task.dart';

@immutable
class TasksState {
  const TasksState({
    required this.tasks,
    required this.activeTaskId,
    this.draftTitle = '',
    this.draftMinutes = '${AppConstants.defaultTaskMinutes}',
  });

  final List<Task> tasks;
  final String? activeTaskId;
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

  Task? get activeTask {
    if (activeTaskId == null) return null;
    for (final t in tasks) {
      if (t.id == activeTaskId && t.status == TaskStatus.active) return t;
    }
    return null;
  }

  TasksState copyWith({
    List<Task>? tasks,
    String? Function()? activeTaskId,
    String? draftTitle,
    String? draftMinutes,
  }) {
    return TasksState(
      tasks: tasks ?? this.tasks,
      activeTaskId: activeTaskId != null ? activeTaskId() : this.activeTaskId,
      draftTitle: draftTitle ?? this.draftTitle,
      draftMinutes: draftMinutes ?? this.draftMinutes,
    );
  }
}

final tasksProvider =
    NotifierProvider<TasksNotifier, TasksState>(TasksNotifier.new);

class TasksNotifier extends Notifier<TasksState> {
  static const _uuid = Uuid();

  @override
  TasksState build() {
    final snapshot = ref.read(taskRepositoryProvider).load();
    return TasksState(
      tasks: snapshot.tasks,
      activeTaskId: snapshot.activeTaskId,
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
      targetMinutes: targetMinutes.clamp(1, 1440),
      completedSeconds: 0,
      status: TaskStatus.active,
      priority: nextPriority,
      createdAtMs: nowMs,
      updatedAtMs: nowMs,
    );

    final updatedTasks = [...state.tasks, newTask];
    // Convenience: if no active task is set yet, auto-select the newly added one
    final nextActiveId = state.activeTaskId ?? newTask.id;

    state = state.copyWith(
      tasks: updatedTasks,
      activeTaskId: () => nextActiveId,
      draftTitle: '',
      draftMinutes: '${AppConstants.defaultTaskMinutes}',
    );
    _persist();
  }

  void setActiveTask(String? id) {
    if (state.activeTaskId == id) return;
    state = state.copyWith(activeTaskId: () => id);
    _persist();
  }

  void completeTask(String id) {
    final wasActive = state.activeTaskId == id;
    final nowMs = ref.read(clockProvider).nowMs();
    final updated = state.tasks.map((t) {
      if (t.id != id) return t;
      return t.copyWith(
        status: TaskStatus.completed,
        completedAtMs: () => nowMs,
        updatedAtMs: () => nowMs,
      );
    }).toList(growable: false);

    state = state.copyWith(
      tasks: updated,
      activeTaskId: () => wasActive ? null : state.activeTaskId,
    );

    final autoAdvance = ref.read(settingsProvider).autoAdvanceTask;
    if (wasActive && autoAdvance) {
      advanceTask();
    } else {
      _persist();
    }
  }

  void deleteTask(String id) {
    final updated =
        state.tasks.where((t) => t.id != id).toList(growable: false);
    state = state.copyWith(
      tasks: updated,
      activeTaskId: () => state.activeTaskId == id ? null : state.activeTaskId,
    );
    _persist();
  }

  void advanceTask() {
    final pending = state.pendingTasks;
    final nextId = pending.isEmpty ? null : pending.first.id;
    state = state.copyWith(activeTaskId: () => nextId);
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
    ref.read(taskRepositoryProvider).save(state.tasks, state.activeTaskId);
  }
}
