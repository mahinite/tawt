import 'task.dart';

class TasksSnapshot {
  const TasksSnapshot({
    required this.tasks,
    this.activeIntervalTaskId,
    this.activeIntervalStartMs,
    this.snapshotRevision = 0,
  });

  final List<Task> tasks;
  final String? activeIntervalTaskId;
  final int? activeIntervalStartMs;
  final int snapshotRevision;
}

abstract interface class TaskRepository {
  TasksSnapshot load();
  Future<void> save(TasksSnapshot snapshot);
}
