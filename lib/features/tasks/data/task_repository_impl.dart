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
      return const TasksSnapshot(tasks: []);
    }
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final rawList = (decoded['tasks'] as List<dynamic>?) ?? const [];
      final tasks = rawList
          .whereType<Map<String, dynamic>>()
          .map(Task.fromJson)
          .toList(growable: false);
      return TasksSnapshot(tasks: tasks);
    } catch (_) {
      return const TasksSnapshot(tasks: []);
    }
  }

  @override
  Future<void> save(List<Task> tasks) async {
    final payload = {
      'tasks': tasks.map((t) => t.toJson()).toList(growable: false),
    };
    await _prefs.setString(storageKey, jsonEncode(payload));
  }
}
