import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../domain/task.dart';
import '../domain/task_repository.dart';

class SharedPrefsTaskRepository implements TaskRepository {
  SharedPrefsTaskRepository(this._prefs);

  static const String storageKey = 'tawt-tasks-storage';

  final SharedPreferences _prefs;

  @override
  TasksSnapshot load() {
    final raw = _prefs.getString(storageKey);
    if (raw == null || raw.isEmpty) {
      return const TasksSnapshot(tasks: [], activeTaskId: null);
    }
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final rawList = (decoded['tasks'] as List<dynamic>?) ?? const [];
      final tasks = rawList
          .whereType<Map<String, dynamic>>()
          .map(Task.fromJson)
          .toList(growable: false);
      final activeTaskId = decoded['activeTaskId'] as String?;
      return TasksSnapshot(tasks: tasks, activeTaskId: activeTaskId);
    } catch (_) {
      return const TasksSnapshot(tasks: [], activeTaskId: null);
    }
  }

  @override
  Future<void> save(List<Task> tasks, String? activeTaskId) async {
    final payload = {
      'tasks': tasks.map((t) => t.toJson()).toList(growable: false),
      'activeTaskId': activeTaskId,
    };
    await _prefs.setString(storageKey, jsonEncode(payload));
  }
}
