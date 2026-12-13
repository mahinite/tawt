import 'task.dart';

class TasksSnapshot {
  const TasksSnapshot({
    required this.tasks,
    required this.activeTaskId,
  });

  final List<Task> tasks;
  final String? activeTaskId;
}

abstract interface class TaskRepository {
  TasksSnapshot load();
  Future<void> save(List<Task> tasks, String? activeTaskId);
}
