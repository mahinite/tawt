import 'task.dart';

class TasksSnapshot {
  const TasksSnapshot({
    required this.tasks,
  });

  final List<Task> tasks;
}

abstract interface class TaskRepository {
  TasksSnapshot load();
  Future<void> save(List<Task> tasks);
}
