import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../domain/task.dart';
import '../domain/task_repository.dart';

class SharedPrefsTaskRepository implements TaskRepository {
  SharedPrefsTaskRepository(this._prefs);

  static const String storageKey = 'tawt-tasks-storage';

  final SharedPreferences _prefs;
  int _writeRevision = 0;
  Future<void> _saveChain = Future<void>.value();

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

      final rawTaskId = decoded['activeIntervalTaskId'];
      final rawStartMs = decoded['activeIntervalStartMs'];
      final hasValidAnchor = rawTaskId is String &&
          rawTaskId.isNotEmpty &&
          rawStartMs is num &&
          rawStartMs.isFinite;

      final rawSnapshotRevision = decoded['snapshotRevision'];
      final snapshotRevision = rawSnapshotRevision is int &&
              rawSnapshotRevision >= 0
          ? rawSnapshotRevision
          : 0;

      return TasksSnapshot(
        tasks: tasks,
        activeIntervalTaskId: hasValidAnchor ? rawTaskId : null,
        activeIntervalStartMs: hasValidAnchor ? rawStartMs.toInt() : null,
        snapshotRevision: snapshotRevision,
      );
    } catch (_) {
      return const TasksSnapshot(tasks: []);
    }
  }

  @override
  Future<void> save(TasksSnapshot snapshot) {
    final hasValidAnchor = snapshot.activeIntervalTaskId != null &&
        snapshot.activeIntervalTaskId!.isNotEmpty &&
        snapshot.activeIntervalStartMs != null;

    final encoded = jsonEncode({
      'tasks': snapshot.tasks.map((t) => t.toJson()).toList(growable: false),
      'activeIntervalTaskId':
          hasValidAnchor ? snapshot.activeIntervalTaskId : null,
      'activeIntervalStartMs':
          hasValidAnchor ? snapshot.activeIntervalStartMs : null,
      'snapshotRevision':
          snapshot.snapshotRevision < 0 ? 0 : snapshot.snapshotRevision,
    });

    final revision = ++_writeRevision;
    _saveChain = _saveChain.catchError((_) {}).then((_) async {
      // Skip superseded snapshots so older writes can never overwrite newer state.
      if (revision != _writeRevision) return;
      await _prefs.setString(storageKey, encoded);
    });
    return _saveChain;
  }
}
