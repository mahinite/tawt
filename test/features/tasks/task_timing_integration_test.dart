import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tawt/features/settings/data/settings_repository.dart';
import 'package:tawt/features/settings/domain/settings.dart';
import 'package:tawt/features/settings/presentation/settings_notifier.dart';
import 'package:tawt/features/tasks/data/task_repository_impl.dart';
import 'package:tawt/features/tasks/domain/task.dart';
import 'package:tawt/features/tasks/domain/task_repository.dart';
import 'package:tawt/features/tasks/domain/task_timing.dart';
import 'package:tawt/features/tasks/presentation/tasks_notifier.dart';
import 'package:tawt/features/timer/data/timer_repository.dart';
import 'package:tawt/features/timer/domain/timer_mode.dart';
import 'package:tawt/features/timer/presentation/timer_notifier.dart';
import 'package:tawt/shared/providers/app_providers.dart';
import 'package:tawt/shared/recovery/app_state_store.dart';
import 'package:tawt/shared/recovery/persisted_app_state.dart';
import 'package:tawt/shared/recovery/recovery_checkpoint.dart';
import 'package:tawt/shared/services/clock.dart';
import 'package:tawt/shared/services/notification_service.dart';
import 'package:tawt/shared/services/sound_service.dart';

class _FakeClock implements Clock {
  _FakeClock([DateTime? initial])
      : _now = initial ?? DateTime.utc(2026, 1, 1, 12, 0, 0);

  DateTime _now;

  void advance(Duration duration) {
    _now = _now.add(duration);
  }

  @override
  DateTime now() => _now;

  @override
  int nowMs() => _now.millisecondsSinceEpoch;
}

class _CountingKeyValueBackend implements KeyValueStorageBackend {
  _CountingKeyValueBackend(this._inner);

  final KeyValueStorageBackend _inner;
  final Map<String, int> writeCounts = <String, int>{};

  int writesTo(String key) => writeCounts[key] ?? 0;

  @override
  String? readString(String key) => _inner.readString(key);

  @override
  Future<bool> writeString(String key, String value) {
    writeCounts[key] = (writeCounts[key] ?? 0) + 1;
    return _inner.writeString(key, value);
  }
}

class _ControlledPrefs {
  _ControlledPrefs(this._inner);

  final SharedPreferences _inner;
  final List<Completer<void>> gates = [];
  final List<String> writes = [];

  Future<void> write(String key, String value) async {
    writes.add(value);
    final gate = Completer<void>();
    gates.add(gate);
    await gate.future;
    await _inner.setString(key, value);
  }
}

class _GatedTaskRepository implements TaskRepository {
  _GatedTaskRepository(this._prefs);

  final _ControlledPrefs _prefs;
  int _writeRevision = 0;
  Future<void> _saveChain = Future<void>.value();

  @override
  TasksSnapshot load() => const TasksSnapshot(tasks: []);

  @override
  Future<void> save(TasksSnapshot snapshot) {
    final encoded = jsonEncode({
      'tasks': snapshot.tasks.map((t) => t.toJson()).toList(growable: false),
      'activeIntervalTaskId': snapshot.activeIntervalTaskId,
      'activeIntervalStartMs': snapshot.activeIntervalStartMs,
    });
    final revision = ++_writeRevision;
    _saveChain = _saveChain.catchError((_) {}).then((_) async {
      if (revision != _writeRevision) return;
      await _prefs.write(SharedPrefsTaskRepository.storageKey, encoded);
    });
    return _saveChain;
  }
}

Future<
    ({
      ProviderContainer container,
      SharedPreferences prefs,
      _FakeClock clock,
      _CountingKeyValueBackend backend,
    })> _createEnv({
  Map<String, Object> initialPrefs = const {},
  DateTime? initialTime,
}) async {
  SharedPreferences.setMockInitialValues(initialPrefs);
  final prefs = await SharedPreferences.getInstance();
  final clock = _FakeClock(initialTime);
  final backend = _CountingKeyValueBackend(SharedPrefsKeyValueBackend(prefs));

  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      clockProvider.overrideWithValue(clock),
      keyValueStorageBackendProvider.overrideWithValue(backend),
      notificationServiceProvider
          .overrideWithValue(const NoopNotificationService()),
      soundServiceProvider.overrideWithValue(const NoopSoundService()),
    ],
  );
  addTearDown(container.dispose);

  return (
    container: container,
    prefs: prefs,
    clock: clock,
    backend: backend,
  );
}

Future<void> _flushMicrotasks() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

Task _taskById(ProviderContainer container, String id) {
  return container.read(tasksProvider).tasks.firstWhere((t) => t.id == id);
}

void main() {
  group('Timer transition integration', () {
    test('pause flushes final focused interval and resume creates fresh anchor without crediting paused time', () async {
      final env = await _createEnv();
      final tasks = env.container.read(tasksProvider.notifier);
      final timer = env.container.read(timerProvider.notifier);

      tasks.addTask(title: 'Deep work', targetMinutes: 25);
      final taskId = env.container.read(tasksProvider).activeTask!.id;

      timer.start();
      expect(env.container.read(tasksProvider).activeIntervalTaskId, taskId);
      expect(
        env.container.read(tasksProvider).activeIntervalStartMs,
        env.clock.nowMs(),
      );

      env.clock.advance(const Duration(seconds: 42, milliseconds: 500));
      timer.pause();

      expect(env.container.read(tasksProvider).hasActiveInterval, isFalse);
      expect(_taskById(env.container, taskId).focusedMs, 42500);
      expect(_taskById(env.container, taskId).completedSeconds, 42);

      // Time spent paused must never be credited
      env.clock.advance(const Duration(minutes: 10));
      timer.start();
      final resumeMs = env.clock.nowMs();
      expect(env.container.read(tasksProvider).activeIntervalTaskId, taskId);
      expect(env.container.read(tasksProvider).activeIntervalStartMs, resumeMs);
      expect(_taskById(env.container, taskId).focusedMs, 42500);

      env.clock.advance(const Duration(seconds: 7, milliseconds: 500));
      timer.pause();

      expect(_taskById(env.container, taskId).focusedMs, 50000);
      expect(env.container.read(tasksProvider).hasActiveInterval, isFalse);
    });

    test('reset flushes focused time before clearing timestamps and clears anchor', () async {
      final env = await _createEnv();
      final tasks = env.container.read(tasksProvider.notifier);
      final timer = env.container.read(timerProvider.notifier);

      tasks.addTask(title: 'Write spec', targetMinutes: 20);
      final taskId = env.container.read(tasksProvider).activeTask!.id;

      timer.start();
      env.clock.advance(const Duration(seconds: 15, milliseconds: 250));
      timer.reset();

      expect(env.container.read(timerProvider).running, isFalse);
      expect(env.container.read(tasksProvider).hasActiveInterval, isFalse);
      expect(_taskById(env.container, taskId).focusedMs, 15250);
    });

    test('skip flushes focused time and break sessions never credit task time', () async {
      final env = await _createEnv();
      final tasks = env.container.read(tasksProvider.notifier);
      final timer = env.container.read(timerProvider.notifier);

      tasks.addTask(title: 'Refactor', targetMinutes: 30);
      final taskId = env.container.read(tasksProvider).activeTask!.id;

      timer.start();
      env.clock.advance(const Duration(seconds: 30));
      timer.skip(); // Pomodoro -> Short Break

      expect(env.container.read(timerProvider).mode, TimerMode.shortBreak);
      expect(env.container.read(tasksProvider).hasActiveInterval, isFalse);
      expect(_taskById(env.container, taskId).focusedMs, 30000);

      // Start break and advance time: zero break time may be credited
      timer.start();
      expect(env.container.read(tasksProvider).hasActiveInterval, isFalse);
      env.clock.advance(const Duration(minutes: 4));
      timer.skip(); // Short Break -> Pomodoro (paused)

      expect(env.container.read(timerProvider).mode, TimerMode.pomodoro);
      expect(env.container.read(timerProvider).running, isFalse);
      expect(env.container.read(tasksProvider).hasActiveInterval, isFalse);
      expect(_taskById(env.container, taskId).focusedMs, 30000);
    });

    test('switchMode between Pomodoro and Break flushes and waits for Play on return', () async {
      final env = await _createEnv();
      final tasks = env.container.read(tasksProvider.notifier);
      final timer = env.container.read(timerProvider.notifier);

      tasks.addTask(title: 'Design', targetMinutes: 25);
      final taskId = env.container.read(tasksProvider).activeTask!.id;

      timer.start();
      env.clock.advance(const Duration(seconds: 12));
      timer.switchMode(TimerMode.shortBreak);

      expect(env.container.read(tasksProvider).hasActiveInterval, isFalse);
      expect(_taskById(env.container, taskId).focusedMs, 12000);

      env.clock.advance(const Duration(minutes: 3));
      timer.switchMode(TimerMode.pomodoro);

      expect(env.container.read(timerProvider).running, isFalse);
      expect(env.container.read(tasksProvider).hasActiveInterval, isFalse);
      expect(_taskById(env.container, taskId).focusedMs, 12000);

      timer.start();
      expect(env.container.read(tasksProvider).activeIntervalTaskId, taskId);
      expect(
        env.container.read(tasksProvider).activeIntervalStartMs,
        env.clock.nowMs(),
      );
    });

    test('Pomodoro completion via reconcileWithClock caps accounting at original endTimestampMs', () async {
      final env = await _createEnv();
      env.container.read(settingsProvider.notifier).updateSettings(
            pomodoroLength: 1,
            taskTimerMode: TaskTimerMode.stopwatch,
          );
      final tasks = env.container.read(tasksProvider.notifier);
      final timer = env.container.read(timerProvider.notifier);

      tasks.addTask(title: 'Bounded session', targetMinutes: 10);
      final taskId = env.container.read(tasksProvider).activeTask!.id;

      timer.start();
      // Advance far beyond the 1-minute Pomodoro
      env.clock.advance(const Duration(minutes: 15));
      timer.reconcileWithClock();

      expect(env.container.read(timerProvider).mode, TimerMode.shortBreak);
      expect(env.container.read(tasksProvider).hasActiveInterval, isFalse);
      expect(_taskById(env.container, taskId).focusedMs, 60000);
    });
  });

  group('Task operations integration', () {
    test('manual completion flushes actual time, discards unused allocation, and promotes next task', () async {
      final env = await _createEnv();
      final tasks = env.container.read(tasksProvider.notifier);
      final timer = env.container.read(timerProvider.notifier);

      tasks.addTask(title: 'Task A', targetMinutes: 30);
      tasks.addTask(title: 'Task B', targetMinutes: 20);
      final pending = env.container.read(tasksProvider).pendingTasks;
      final aId = pending[0].id;
      final bId = pending[1].id;

      timer.start();
      env.clock.advance(const Duration(minutes: 12));
      tasks.completeTask(aId);

      final taskA = _taskById(env.container, aId);
      expect(taskA.status, TaskStatus.completed);
      expect(taskA.focusedMs, 12 * 60000); // actual time only
      expect(env.container.read(timerProvider).running, isTrue);
      expect(env.container.read(tasksProvider).activeTask?.id, bId);
      expect(env.container.read(tasksProvider).activeIntervalTaskId, bId);
      expect(
        env.container.read(tasksProvider).activeIntervalStartMs,
        env.clock.nowMs(),
      );

      // Pause while paused: completing Task B does not start an interval or resume
      timer.pause();
      tasks.addTask(title: 'Task C', targetMinutes: 10);
      tasks.completeTask(bId);
      expect(env.container.read(timerProvider).running, isFalse);
      expect(env.container.read(tasksProvider).hasActiveInterval, isFalse);
    });

    test('adding a task to an empty queue while Pomodoro is running starts interval at nowMs', () async {
      final env = await _createEnv();
      final tasks = env.container.read(tasksProvider.notifier);
      final timer = env.container.read(timerProvider.notifier);

      timer.start();
      expect(env.container.read(tasksProvider).hasActiveInterval, isFalse);

      env.clock.advance(const Duration(minutes: 2));
      tasks.addTask(title: 'Late arrival', targetMinutes: 15);
      final taskId = env.container.read(tasksProvider).activeTask!.id;

      expect(env.container.read(tasksProvider).activeIntervalTaskId, taskId);
      expect(
        env.container.read(tasksProvider).activeIntervalStartMs,
        env.clock.nowMs(),
      );

      env.clock.advance(const Duration(seconds: 20));
      timer.pause();
      expect(_taskById(env.container, taskId).focusedMs, 20000);
    });

    test('Auto Advance rolls elapsed time across multiple tasks and clears anchor on queue exhaustion', () async {
      final env = await _createEnv();
      env.container.read(settingsProvider.notifier).updateSettings(
            taskTimerMode: TaskTimerMode.timer,
            autoAdvanceTask: true,
          );
      final tasks = env.container.read(tasksProvider.notifier);
      final timer = env.container.read(timerProvider.notifier);

      tasks.addTask(title: 'A', targetMinutes: 1);
      tasks.addTask(title: 'B', targetMinutes: 2);
      final pending = env.container.read(tasksProvider).pendingTasks;
      final aId = pending[0].id;
      final bId = pending[1].id;

      timer.start();
      env.clock.advance(const Duration(seconds: 90));
      timer.reconcileWithClock();

      expect(_taskById(env.container, aId).status, TaskStatus.completed);
      expect(_taskById(env.container, aId).focusedMs, 60000);
      expect(_taskById(env.container, bId).status, TaskStatus.active);
      expect(_taskById(env.container, bId).focusedMs, 30000);
      expect(env.container.read(tasksProvider).activeIntervalTaskId, bId);

      // Exhaust queue: Pomodoro stays running, anchor clears, no extra time assigned
      env.clock.advance(const Duration(minutes: 5));
      timer.reconcileWithClock();

      expect(_taskById(env.container, bId).status, TaskStatus.completed);
      expect(_taskById(env.container, bId).focusedMs, 120000);
      expect(env.container.read(tasksProvider).activeTask, isNull);
      expect(env.container.read(tasksProvider).hasActiveInterval, isFalse);
      expect(env.container.read(timerProvider).running, isTrue);
    });

    test('deleting current task flushes time into Undo, pauses Pomodoro, and Undo restores without resuming', () async {
      final env = await _createEnv();
      final tasks = env.container.read(tasksProvider.notifier);
      final timer = env.container.read(timerProvider.notifier);

      tasks.addTask(title: 'Current', targetMinutes: 25);
      tasks.addTask(title: 'Next', targetMinutes: 15);
      final pending = env.container.read(tasksProvider).pendingTasks;
      final currentId = pending[0].id;
      final nextId = pending[1].id;

      timer.start();
      env.clock.advance(const Duration(seconds: 35, milliseconds: 400));
      tasks.deleteTask(currentId);
      final revision = tasks.undoRevision;

      expect(env.container.read(timerProvider).running, isFalse);
      expect(env.container.read(tasksProvider).hasActiveInterval, isFalse);
      expect(env.container.read(tasksProvider).activeTask?.id, nextId);

      env.clock.advance(const Duration(seconds: 2));
      tasks.undoDeletion(revision);

      final restored = _taskById(env.container, currentId);
      expect(env.container.read(tasksProvider).activeTask?.id, currentId);
      expect(restored.focusedMs, 35400);
      expect(env.container.read(timerProvider).running, isFalse);
      expect(env.container.read(tasksProvider).hasActiveInterval, isFalse);
    });

    test('deleting non-current task does not pause Pomodoro and Undo preserves active interval', () async {
      final env = await _createEnv();
      final tasks = env.container.read(tasksProvider.notifier);
      final timer = env.container.read(timerProvider.notifier);

      tasks.addTask(title: 'Current', targetMinutes: 25);
      tasks.addTask(title: 'Other', targetMinutes: 15);
      final pending = env.container.read(tasksProvider).pendingTasks;
      final currentId = pending[0].id;
      final otherId = pending[1].id;

      timer.start();
      final startMs = env.clock.nowMs();
      env.clock.advance(const Duration(seconds: 10));
      tasks.deleteTask(otherId);
      final revision = tasks.undoRevision;

      expect(env.container.read(timerProvider).running, isTrue);
      expect(env.container.read(tasksProvider).activeIntervalTaskId, currentId);
      expect(env.container.read(tasksProvider).activeIntervalStartMs, startMs);

      tasks.undoDeletion(revision);
      expect(env.container.read(tasksProvider).pendingTasks[1].id, otherId);
      expect(env.container.read(timerProvider).running, isTrue);
      expect(env.container.read(tasksProvider).activeIntervalTaskId, currentId);
      expect(env.container.read(tasksProvider).activeIntervalStartMs, startMs);
    });

    test('reordering current task flushes old task and pauses; reordering other tasks does not interrupt', () async {
      final env = await _createEnv();
      final tasks = env.container.read(tasksProvider.notifier);
      final timer = env.container.read(timerProvider.notifier);

      tasks.addTask(title: 'A', targetMinutes: 25);
      tasks.addTask(title: 'B', targetMinutes: 20);
      tasks.addTask(title: 'C', targetMinutes: 15);
      final pending = env.container.read(tasksProvider).pendingTasks;
      final aId = pending[0].id;
      final bId = pending[1].id;

      timer.start();
      final startMs = env.clock.nowMs();

      // Reorder B and C without changing first task A
      env.clock.advance(const Duration(seconds: 5));
      tasks.reorderTasks(2, 1);
      expect(env.container.read(timerProvider).running, isTrue);
      expect(env.container.read(tasksProvider).activeTask?.id, aId);
      expect(env.container.read(tasksProvider).activeIntervalStartMs, startMs);

      // Drag new task to top: flushes A and pauses
      env.clock.advance(const Duration(seconds: 15));
      final newTopId = env.container.read(tasksProvider).pendingTasks[1].id;
      tasks.reorderTasks(1, 0);

      expect(env.container.read(timerProvider).running, isFalse);
      expect(env.container.read(tasksProvider).hasActiveInterval, isFalse);
      expect(env.container.read(tasksProvider).activeTask?.id, newTopId);
      expect(_taskById(env.container, aId).focusedMs, 20000);
      expect(_taskById(env.container, bId).focusedMs, 0);
    });

    test('editTask preserves focusedMs, triggers one-shot expiry in Manual, and auto-completes in Auto', () async {
      // Manual Timer: shrinking below focusedMs enters overtime and emits expiry once
      final manualEnv = await _createEnv();
      final manualTasks = manualEnv.container.read(tasksProvider.notifier);
      final manualTimer = manualEnv.container.read(timerProvider.notifier);

      manualTasks.addTask(title: 'Manual task', targetMinutes: 30);
      final mId = manualEnv.container.read(tasksProvider).activeTask!.id;

      manualTimer.start();
      manualEnv.clock.advance(const Duration(minutes: 12));
      manualTasks.editTask(mId, 'Manual task', 10);

      expect(_taskById(manualEnv.container, mId).focusedMs, 12 * 60000);
      expect(manualTasks.expiryRevision, 1);
      expect(manualTasks.lastExpiredTaskIds, [mId]);

      final snap = TaskTiming.evaluateTask(
        task: _taskById(manualEnv.container, mId).toTimingEntry(),
        mode: TaskTimerMode.timer,
        autoAdvanceTask: false,
      );
      expect(snap.overtimeMs, 2 * 60000);
      expect(snap.isInOvertime, isTrue);

      // Shrinking again while already expired must not re-emit expiry
      manualTasks.editTask(mId, 'Manual task', 8);
      expect(manualTasks.expiryRevision, 1);

      // Auto Timer: shrinking below focusedMs completes immediately preserving actual focusedMs
      final autoEnv = await _createEnv();
      autoEnv.container.read(settingsProvider.notifier).updateSettings(
            taskTimerMode: TaskTimerMode.timer,
            autoAdvanceTask: true,
          );
      final autoTasks = autoEnv.container.read(tasksProvider.notifier);
      final autoTimer = autoEnv.container.read(timerProvider.notifier);

      autoTasks.addTask(title: 'Auto task', targetMinutes: 30);
      autoTasks.addTask(title: 'Next task', targetMinutes: 15);
      final pending = autoEnv.container.read(tasksProvider).pendingTasks;
      final aId = pending[0].id;
      final nId = pending[1].id;

      autoTimer.start();
      autoEnv.clock.advance(const Duration(minutes: 12));
      autoTasks.editTask(aId, 'Auto task', 10);

      expect(_taskById(autoEnv.container, aId).status, TaskStatus.completed);
      expect(_taskById(autoEnv.container, aId).focusedMs, 12 * 60000);
      expect(autoEnv.container.read(tasksProvider).activeTask?.id, nId);
      expect(autoEnv.container.read(tasksProvider).activeIntervalTaskId, nId);
      expect(
        autoEnv.container.read(tasksProvider).activeIntervalStartMs,
        autoEnv.clock.nowMs(),
      );
    });
  });

  group('Settings changes during active session', () {
    test('Timer Manual in overtime -> Timer Auto completes immediately without fabricating time', () async {
      final env = await _createEnv();
      final tasks = env.container.read(tasksProvider.notifier);
      final timer = env.container.read(timerProvider.notifier);
      final settings = env.container.read(settingsProvider.notifier);

      tasks.addTask(title: 'Overtime', targetMinutes: 1);
      tasks.addTask(title: 'Follow-up', targetMinutes: 5);
      final pending = env.container.read(tasksProvider).pendingTasks;
      final aId = pending[0].id;
      final bId = pending[1].id;

      timer.start();
      env.clock.advance(const Duration(seconds: 75));
      timer.reconcileWithClock();
      expect(_taskById(env.container, aId).focusedMs, 75000);
      expect(_taskById(env.container, aId).status, TaskStatus.active);
      expect(tasks.expiryRevision, 1);

      env.clock.advance(const Duration(seconds: 5));
      settings.updateSettings(autoAdvanceTask: true);

      expect(_taskById(env.container, aId).status, TaskStatus.completed);
      expect(_taskById(env.container, aId).focusedMs, 80000);
      expect(env.container.read(tasksProvider).activeTask?.id, bId);
      expect(env.container.read(tasksProvider).activeIntervalTaskId, bId);
      expect(
        env.container.read(tasksProvider).activeIntervalStartMs,
        env.clock.nowMs(),
      );
    });

    test('Stopwatch -> Timer Manual preserves focusedMs, emits expiry once, and derives overtime', () async {
      final env = await _createEnv();
      final settings = env.container.read(settingsProvider.notifier);
      settings.updateSettings(taskTimerMode: TaskTimerMode.stopwatch);
      final tasks = env.container.read(tasksProvider.notifier);
      final timer = env.container.read(timerProvider.notifier);

      tasks.addTask(title: 'Open work', targetMinutes: 1);
      final id = env.container.read(tasksProvider).activeTask!.id;

      timer.start();
      env.clock.advance(const Duration(seconds: 75));
      settings.updateSettings(taskTimerMode: TaskTimerMode.timer);

      final updated = _taskById(env.container, id);
      expect(updated.status, TaskStatus.active);
      expect(updated.focusedMs, 75000);
      expect(tasks.expiryRevision, 1);
      expect(tasks.lastExpiredTaskIds, [id]);

      final snap = TaskTiming.evaluateTask(
        task: updated.toTimingEntry(),
        mode: TaskTimerMode.timer,
        autoAdvanceTask: false,
      );
      expect(snap.overtimeMs, 15000);
    });

    test('switching to Stopwatch disables Auto Advance and preserves focusedMs', () async {
      final env = await _createEnv();
      final settings = env.container.read(settingsProvider.notifier);
      settings.updateSettings(
        taskTimerMode: TaskTimerMode.timer,
        autoAdvanceTask: true,
      );
      final tasks = env.container.read(tasksProvider.notifier);
      final timer = env.container.read(timerProvider.notifier);

      tasks.addTask(title: 'Switch me', targetMinutes: 5);
      final id = env.container.read(tasksProvider).activeTask!.id;

      timer.start();
      env.clock.advance(const Duration(seconds: 25));
      settings.updateSettings(taskTimerMode: TaskTimerMode.stopwatch);

      expect(env.container.read(settingsProvider).taskTimerMode, TaskTimerMode.stopwatch);
      expect(env.container.read(settingsProvider).autoAdvanceTask, isFalse);
      expect(_taskById(env.container, id).focusedMs, 25000);
      expect(env.container.read(tasksProvider).activeIntervalTaskId, id);
    });
  });

  group('Lifecycle, checkpointing, and cold-start recovery', () {
    test('repeated resume reconciliation at same timestamp does not double-credit or double-write', () async {
      final env = await _createEnv();
      final tasks = env.container.read(tasksProvider.notifier);
      final timer = env.container.read(timerProvider.notifier);

      tasks.addTask(title: 'Resume test', targetMinutes: 20);
      final id = env.container.read(tasksProvider).activeTask!.id;

      timer.start();
      await _flushMicrotasks();
      env.clock.advance(const Duration(seconds: 40));
      timer.reconcileWithClock();
      await _flushMicrotasks();
      final savesAfterFirst =
          env.backend.writesTo(PersistedAppState.storageKey);

      timer.reconcileWithClock();
      await _flushMicrotasks();
      expect(_taskById(env.container, id).focusedMs, 40000);
      expect(
        env.backend.writesTo(PersistedAppState.storageKey),
        savesAfterFirst,
      );
      expect(env.backend.writesTo(SharedPrefsTaskRepository.storageKey), 0);
      expect(env.backend.writesTo(SharedPrefsTimerRepository.storageKey), 0);
    });

    test('checkpointIfDue skips writes under 30s and writes once at 30s', () async {
      final env = await _createEnv();
      final tasks = env.container.read(tasksProvider.notifier);
      final timer = env.container.read(timerProvider.notifier);

      tasks.addTask(title: 'Checkpoint test', targetMinutes: 20);
      final id = env.container.read(tasksProvider).activeTask!.id;

      timer.start();
      await _flushMicrotasks();
      final initialSaves = env.backend.writesTo(PersistedAppState.storageKey);
      final endMs = env.container.read(timerProvider).endTimestampMs;

      env.clock.advance(const Duration(seconds: 10));
      tasks.checkpointIfDue(maxEndMs: endMs);
      await _flushMicrotasks();
      expect(
        env.backend.writesTo(PersistedAppState.storageKey),
        initialSaves,
      );

      env.clock.advance(const Duration(seconds: 19));
      tasks.checkpointIfDue(maxEndMs: endMs);
      await _flushMicrotasks();
      expect(
        env.backend.writesTo(PersistedAppState.storageKey),
        initialSaves,
      );

      env.clock.advance(const Duration(seconds: 1));
      tasks.checkpointIfDue(maxEndMs: endMs);
      await _flushMicrotasks();
      expect(
        env.backend.writesTo(PersistedAppState.storageKey),
        initialSaves + 1,
      );
      expect(_taskById(env.container, id).focusedMs, 30000);
      expect(
        env.container.read(tasksProvider).activeIntervalStartMs,
        env.clock.nowMs(),
      );
      expect(env.backend.writesTo(SharedPrefsTaskRepository.storageKey), 0);
      expect(env.backend.writesTo(SharedPrefsTimerRepository.storageKey), 0);
    });

    test('cold-start recovery recovers partial time up to committed checkpoint, stays paused, and never double-credits on second restart', () async {
      final startTime = DateTime.utc(2026, 1, 1, 12, 0, 0);
      final startMs = startTime.millisecondsSinceEpoch;
      final endMs = startMs + 25 * 60000;
      final checkpointMs = startMs + 5 * 60000;

      final prefsMap = <String, Object>{
        SharedPrefsTimerRepository.storageKey: jsonEncode({
          'mode': 'pomodoro',
          'remainingSeconds': 25 * 60,
          'cycleCount': 0,
          'running': true,
          'startTimestampMs': startMs,
          'endTimestampMs': endMs,
          'snapshotRevision': 1,
        }),
        SharedPrefsTaskRepository.storageKey: jsonEncode({
          'tasks': [
            {
              'id': 't1',
              'title': 'Recover me',
              'targetMinutes': 25,
              'focusedMs': 10000,
              'status': 'active',
              'priority': 0,
              'createdAt': startMs - 5000,
            },
          ],
          'activeIntervalTaskId': 't1',
          'activeIntervalStartMs': startMs + 10000,
          'snapshotRevision': 1,
        }),
        SharedPrefsRecoveryCheckpointRepository.storageKey: jsonEncode(
          RecoveryCheckpoint(
            revision: 1,
            checkpointMs: checkpointMs,
            timerMode: TimerMode.pomodoro,
            timerRunning: true,
            cycleCount: 0,
            remainingSecondsAtCheckpoint: 20 * 60,
            sessionStartMs: startMs,
            sessionEndMs: endMs,
            activeTaskId: 't1',
            activeTaskAnchorMs: startMs + 10000,
            taskSnapshotRevision: 1,
            timerSnapshotRevision: 1,
          ).toJson(),
        ),
      };

      final firstEnv = await _createEnv(
        initialPrefs: prefsMap,
        // Cold start happens after the checkpoint; time after checkpointMs must not drain/credit
        initialTime: startTime.add(const Duration(minutes: 9)),
      );

      // Access timer first to verify cold-start order safety
      final restoredTimer = firstEnv.container.read(timerProvider);
      expect(restoredTimer.running, isFalse);
      expect(restoredTimer.remainingSeconds, 20 * 60);

      // Reading tasks shares the exact same recovered checkpoint boundary
      firstEnv.container.read(timerProvider.notifier).reconcileWithClock();
      final recovered = _taskById(firstEnv.container, 't1');
      expect(recovered.focusedMs, 300000); // 10s prior + 290s recovered up to checkpointMs
      expect(firstEnv.container.read(tasksProvider).hasActiveInterval, isFalse);

      await _flushMicrotasks();

      // Simulate a second restart against the same persisted SharedPreferences
      final secondClock = _FakeClock(startTime.add(const Duration(minutes: 15)));
      final secondContainer = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(firstEnv.prefs),
          clockProvider.overrideWithValue(secondClock),
          notificationServiceProvider
              .overrideWithValue(const NoopNotificationService()),
          soundServiceProvider.overrideWithValue(const NoopSoundService()),
        ],
      );
      addTearDown(secondContainer.dispose);

      expect(_taskById(secondContainer, 't1').focusedMs, 300000);
      expect(secondContainer.read(timerProvider).remainingSeconds, 20 * 60);
      expect(secondContainer.read(timerProvider).running, isFalse);
      expect(secondContainer.read(tasksProvider).hasActiveInterval, isFalse);
    });

    test('cold-start recovery stops strictly at original Pomodoro endTimestampMs and handles multi-task Auto Advance', () async {
      final startTime = DateTime.utc(2026, 1, 1, 12, 0, 0);
      final startMs = startTime.millisecondsSinceEpoch;
      final endMs = startMs + 10 * 60000; // 10-minute Pomodoro

      final env = await _createEnv(
        initialTime: startTime.add(const Duration(hours: 2)),
        initialPrefs: {
          SharedPrefsSettingsRepository.storageKey: jsonEncode({
            'pomodoroLength': 10,
            'taskTimerMode': 'timer',
            'autoAdvanceTask': true,
          }),
          SharedPrefsTimerRepository.storageKey: jsonEncode({
            'mode': 'pomodoro',
            'remainingSeconds': 10 * 60,
            'cycleCount': 0,
            'running': true,
            'startTimestampMs': startMs,
            'endTimestampMs': endMs,
            'snapshotRevision': 1,
          }),
          SharedPrefsTaskRepository.storageKey: jsonEncode({
            'tasks': [
              {
                'id': 'a',
                'title': 'Task A',
                'targetMinutes': 3,
                'completedSeconds': 60, // legacy migration test (1m spent, 2m left)
                'status': 'active',
                'priority': 0,
                'createdAt': startMs,
              },
              {
                'id': 'b',
                'title': 'Task B',
                'targetMinutes': 5,
                'focusedMs': 0,
                'status': 'active',
                'priority': 1,
                'createdAt': startMs,
              },
              {
                'id': 'c',
                'title': 'Task C',
                'targetMinutes': 10,
                'focusedMs': 0,
                'status': 'active',
                'priority': 2,
                'createdAt': startMs,
              },
            ],
            'activeIntervalTaskId': 'a',
            'activeIntervalStartMs': startMs,
            'snapshotRevision': 1,
          }),
          SharedPrefsRecoveryCheckpointRepository.storageKey: jsonEncode(
            RecoveryCheckpoint(
              revision: 1,
              checkpointMs: startMs + 2 * 60 * 60000,
              timerMode: TimerMode.pomodoro,
              timerRunning: true,
              cycleCount: 0,
              remainingSecondsAtCheckpoint: 0,
              sessionStartMs: startMs,
              sessionEndMs: endMs,
              activeTaskId: 'a',
              activeTaskAnchorMs: startMs,
              taskSnapshotRevision: 1,
              timerSnapshotRevision: 1,
            ).toJson(),
          ),
        },
      );

      expect(_taskById(env.container, 'a').status, TaskStatus.completed);
      expect(_taskById(env.container, 'a').focusedMs, 3 * 60000);
      expect(_taskById(env.container, 'b').status, TaskStatus.completed);
      expect(_taskById(env.container, 'b').focusedMs, 5 * 60000);
      // 10m recovered: 2m to A, 5m to B, 3m to C (never the extra 1h50m after endMs)
      expect(_taskById(env.container, 'c').status, TaskStatus.active);
      expect(_taskById(env.container, 'c').focusedMs, 3 * 60000);
      expect(env.container.read(timerProvider).running, isFalse);
      expect(env.container.read(tasksProvider).hasActiveInterval, isFalse);
    });

    test('cold-start recovery with empty queue clears stale anchor safely', () async {
      final startTime = DateTime.utc(2026, 1, 1, 12, 0, 0);
      final startMs = startTime.millisecondsSinceEpoch;

      final env = await _createEnv(
        initialTime: startTime.add(const Duration(minutes: 5)),
        initialPrefs: {
          SharedPrefsTimerRepository.storageKey: jsonEncode({
            'mode': 'pomodoro',
            'remainingSeconds': 25 * 60,
            'cycleCount': 0,
            'running': true,
            'startTimestampMs': startMs,
            'endTimestampMs': startMs + 25 * 60000,
          }),
          SharedPrefsTaskRepository.storageKey: jsonEncode({
            'tasks': <Object>[],
            'activeIntervalTaskId': 'ghost',
            'activeIntervalStartMs': startMs,
          }),
        },
      );

      expect(env.container.read(tasksProvider).tasks, isEmpty);
      expect(env.container.read(tasksProvider).hasActiveInterval, isFalse);
      await _flushMicrotasks();

      final saved = jsonDecode(
        env.prefs.getString(PersistedAppState.storageKey)!,
      ) as Map<String, dynamic>;
      expect(saved['activeInterval'], isNull);
      expect(saved['checkpointMs'], isNull);
      expect(env.backend.writesTo(SharedPrefsTaskRepository.storageKey), 0);
      expect(env.backend.writesTo(SharedPrefsTimerRepository.storageKey), 0);
    });

    test('serialized task saves prevent older snapshots from overwriting newer state', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final controlled = _ControlledPrefs(prefs);
      final repo = _GatedTaskRepository(controlled);

      final older = TasksSnapshot(
        tasks: [
          Task(
            id: 't1',
            title: 'Older',
            targetMinutes: 10,
            focusedMs: 1000,
            status: TaskStatus.active,
            priority: 0,
            createdAtMs: 0,
          ),
        ],
      );
      final newer = TasksSnapshot(
        tasks: [
          Task(
            id: 't1',
            title: 'Newer',
            targetMinutes: 10,
            focusedMs: 9000,
            status: TaskStatus.active,
            priority: 0,
            createdAtMs: 0,
          ),
        ],
      );

      final f1 = repo.save(older);
      final f2 = repo.save(newer);
      await _flushMicrotasks();

      // Only the latest write should have entered prefs.setString
      expect(controlled.gates.length, 1);
      controlled.gates.single.complete();
      await Future.wait([f1, f2]);

      final saved = jsonDecode(
        prefs.getString(SharedPrefsTaskRepository.storageKey)!,
      ) as Map<String, dynamic>;
      final savedTasks = saved['tasks'] as List<dynamic>;
      expect((savedTasks.single as Map<String, dynamic>)['focusedMs'], 9000);
      expect((savedTasks.single as Map<String, dynamic>)['title'], 'Newer');
    });
  });
}
