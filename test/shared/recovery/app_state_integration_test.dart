import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tawt/features/settings/domain/settings.dart';
import 'package:tawt/features/settings/presentation/settings_notifier.dart';
import 'package:tawt/features/tasks/data/task_repository_impl.dart';
import 'package:tawt/features/tasks/domain/task.dart';
import 'package:tawt/features/tasks/presentation/tasks_notifier.dart';
import 'package:tawt/features/timer/data/timer_repository.dart';
import 'package:tawt/features/timer/domain/timer_mode.dart';
import 'package:tawt/features/timer/presentation/timer_notifier.dart';
import 'package:tawt/shared/providers/app_providers.dart';
import 'package:tawt/shared/recovery/app_state_coordinator.dart';
import 'package:tawt/shared/recovery/app_state_recovery.dart';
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

class _TestBackend implements KeyValueStorageBackend {
  _TestBackend([Map<String, String>? initial])
      : data = Map<String, String>.from(initial ?? const {});

  final Map<String, String> data;
  final List<String> writtenKeys = <String>[];
  final List<String> readKeys = <String>[];

  bool returnFalseOnWrite = false;
  int failNextWrites = 0;
  Object? throwOnWrite;
  Completer<void>? writeGate;
  void Function(String key, String value)? onWriteAttempt;

  int writesTo(String key) => writtenKeys.where((k) => k == key).length;

  @override
  String? readString(String key) {
    readKeys.add(key);
    return data[key];
  }

  @override
  Future<bool> writeString(String key, String value) async {
    writtenKeys.add(key);
    onWriteAttempt?.call(key, value);
    if (writeGate != null) {
      await writeGate!.future;
    }
    if (failNextWrites > 0) {
      failNextWrites--;
      return false;
    }
    if (throwOnWrite != null) {
      throw throwOnWrite!;
    }
    if (returnFalseOnWrite) {
      return false;
    }
    data[key] = value;
    return true;
  }
}

class _RecordingNotificationService implements NotificationService {
  int scheduleCount = 0;
  int cancelCount = 0;
  int? lastScheduledEndMs;
  TimerMode? lastScheduledMode;

  @override
  Future<void> init() async {}

  @override
  Future<void> requestPermissionsIfNeeded() async {}

  @override
  Future<void> scheduleSessionEnd({
    required int endTimestampMs,
    required TimerMode completedMode,
  }) async {
    scheduleCount++;
    lastScheduledEndMs = endTimestampMs;
    lastScheduledMode = completedMode;
  }

  @override
  Future<void> cancelScheduled() async {
    cancelCount++;
  }
}

Future<void> _flushAsync([int turns = 5]) async {
  for (var i = 0; i < turns; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

Task _task({
  required String id,
  String? title,
  int targetMinutes = 25,
  int focusedMs = 0,
  TaskStatus status = TaskStatus.active,
  int priority = 0,
  int createdAtMs = 1000,
}) {
  return Task(
    id: id,
    title: title ?? 'Task $id',
    targetMinutes: targetMinutes,
    focusedMs: focusedMs,
    status: status,
    priority: priority,
    createdAtMs: createdAtMs,
  );
}

PersistedAppState? _readAggregate(_TestBackend backend) {
  final raw = backend.data[PersistedAppState.storageKey];
  if (raw == null) return null;
  return PersistedAppState.tryFromJson(jsonDecode(raw));
}

Future<
    ({
      ProviderContainer container,
      SharedPreferences prefs,
      _FakeClock clock,
      _TestBackend backend,
      AppStateStore store,
      AppStateCoordinator coordinator,
    })> _createEnv({
  Map<String, String> initialBackendData = const {},
  Map<String, Object> initialPrefs = const {},
  DateTime? initialTime,
  _TestBackend? backendOverride,
  NotificationService? notificationServiceOverride,
  AppStatePersistErrorCallback? onPersistError,
}) async {
  SharedPreferences.setMockInitialValues(initialPrefs);
  final prefs = await SharedPreferences.getInstance();
  final clock = _FakeClock(initialTime);
  final backend = backendOverride ?? _TestBackend(initialBackendData);
  final store = SharedPrefsAppStateStore(backend);
  final coordinator = AppStateCoordinator(
    store: store,
    legacyBackend: backend,
    onPersistError: onPersistError,
  );

  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      clockProvider.overrideWithValue(clock),
      keyValueStorageBackendProvider.overrideWithValue(backend),
      appStateStoreProvider.overrideWithValue(store),
      appStateCoordinatorProvider.overrideWithValue(coordinator),
      notificationServiceProvider.overrideWithValue(
        notificationServiceOverride ?? const NoopNotificationService(),
      ),
      soundServiceProvider.overrideWithValue(const NoopSoundService()),
    ],
  );
  addTearDown(container.dispose);

  return (
    container: container,
    prefs: prefs,
    clock: clock,
    backend: backend,
    store: store,
    coordinator: coordinator,
  );
}

void _expectNoLegacyWrites(_TestBackend backend) {
  expect(backend.writesTo(SharedPrefsTaskRepository.storageKey), 0);
  expect(backend.writesTo(SharedPrefsTimerRepository.storageKey), 0);
  expect(
    backend.writesTo(SharedPrefsRecoveryCheckpointRepository.storageKey),
    0,
  );
}

void main() {
  group('Shared cold-start hydration & authority', () {
    test('timer-first and tasks-first read orders share one hydration and persist once', () async {
      final startMs = DateTime.utc(2026, 1, 1, 12, 0, 0).millisecondsSinceEpoch;
      final endMs = startMs + 25 * 60000;
      final checkpointMs = startMs + 3 * 60000;

      final runningAggregate = PersistedAppState(
        revision: 4,
        checkpointMs: checkpointMs,
        tasks: [_task(id: 't1', focusedMs: 10000)],
        activeInterval: ActiveIntervalRecord(
          taskId: 't1',
          anchorMs: startMs + 10000,
        ),
        timer: PersistedTimerRecord(
          mode: TimerMode.pomodoro,
          isRunning: true,
          cycleCount: 1,
          remainingSeconds: 25 * 60,
          sessionStartMs: startMs,
          sessionEndMs: endMs,
        ),
      );

      final envTimerFirst = await _createEnv(
        initialBackendData: {
          PersistedAppState.storageKey: jsonEncode(runningAggregate.toJson()),
        },
        initialTime: DateTime.fromMillisecondsSinceEpoch(
          startMs + 10 * 60000,
          isUtc: true,
        ),
      );
      final timer1 = envTimerFirst.container.read(timerProvider);
      final tasks1 = envTimerFirst.container.read(tasksProvider);
      await envTimerFirst.coordinator.hydrate(settings: const Settings());
      await _flushAsync();

      expect(timer1.running, isFalse);
      expect(timer1.remainingSeconds, 22 * 60);
      expect(timer1.cycleCount, 1);
      expect(tasks1.tasks.single.focusedMs, 3 * 60000);
      expect(tasks1.hasActiveInterval, isFalse);
      expect(envTimerFirst.backend.writesTo(PersistedAppState.storageKey), 1);
      _expectNoLegacyWrites(envTimerFirst.backend);

      // Opposite order: tasks-first produces identical result and persists once.
      final envTasksFirst = await _createEnv(
        initialBackendData: {
          PersistedAppState.storageKey: jsonEncode(runningAggregate.toJson()),
        },
        initialTime: DateTime.fromMillisecondsSinceEpoch(
          startMs + 10 * 60000,
          isUtc: true,
        ),
      );
      final tasks2 = envTasksFirst.container.read(tasksProvider);
      final timer2 = envTasksFirst.container.read(timerProvider);
      await envTasksFirst.coordinator.hydrate(settings: const Settings());
      await _flushAsync();

      expect(timer2, timer1);
      expect(tasks2.tasks.single.focusedMs, 3 * 60000);
      expect(tasks2.hasActiveInterval, isFalse);
      expect(envTasksFirst.backend.writesTo(PersistedAppState.storageKey), 1);
      _expectNoLegacyWrites(envTasksFirst.backend);

      // Restarting against the recovered aggregate is cleanPaused with zero writes.
      final envRestart = await _createEnv(
        backendOverride: _TestBackend(envTasksFirst.backend.data),
      );
      final timer3 = envRestart.container.read(timerProvider);
      final tasks3 = envRestart.container.read(tasksProvider);
      await envRestart.coordinator.hydrate(settings: const Settings());
      await _flushAsync();

      expect(envRestart.coordinator.recoveryResolution?.outcome,
          RecoveryOutcome.cleanPaused);
      expect(timer3.running, isFalse);
      expect(timer3.remainingSeconds, 22 * 60);
      expect(tasks3.tasks.single.focusedMs, 3 * 60000);
      expect(envRestart.backend.writesTo(PersistedAppState.storageKey), 0);
    });

    test('expired running session recovers paused at 00:00 and Play does not auto-skip in Chunk 2', () async {
      final startMs = DateTime.utc(2026, 1, 1, 12, 0, 0).millisecondsSinceEpoch;
      final endMs = startMs + 5 * 60000;

      final expiredAggregate = PersistedAppState(
        revision: 2,
        checkpointMs: endMs + 60000,
        tasks: [_task(id: 't1', focusedMs: 0, targetMinutes: 25)],
        activeInterval: ActiveIntervalRecord(taskId: 't1', anchorMs: startMs),
        timer: PersistedTimerRecord(
          mode: TimerMode.pomodoro,
          isRunning: true,
          cycleCount: 2,
          remainingSeconds: 10,
          sessionStartMs: startMs,
          sessionEndMs: endMs,
        ),
      );

      final env = await _createEnv(
        initialBackendData: {
          PersistedAppState.storageKey: jsonEncode(expiredAggregate.toJson()),
        },
      );

      final timer = env.container.read(timerProvider);
      final tasks = env.container.read(tasksProvider);
      expect(timer.running, isFalse);
      expect(timer.mode, TimerMode.pomodoro);
      expect(timer.cycleCount, 2);
      expect(timer.remainingSeconds, 0);
      expect(tasks.tasks.single.focusedMs, 5 * 60000);
      expect(tasks.hasActiveInterval, isFalse);

      // Chunk 2 boundary: Play on paused 00:00 keeps session paused at 00:00.
      env.container.read(timerProvider.notifier).start();
      await _flushAsync();
      expect(env.container.read(timerProvider).running, isFalse);
      expect(env.container.read(timerProvider).mode, TimerMode.pomodoro);
      expect(env.container.read(timerProvider).remainingSeconds, 0);
    });

    test('legacy migration writes v2 aggregate and leaves legacy keys untouched', () async {
      final rawLegacyTasks = jsonEncode({
        'tasks': [
          _task(id: 'legacy-1', focusedMs: 12000).toJson(),
        ],
        'activeIntervalTaskId': null,
        'activeIntervalStartMs': null,
        'snapshotRevision': 3,
      });
      final rawLegacyTimer = jsonEncode({
        'mode': 'pomodoro',
        'remainingSeconds': 1400,
        'cycleCount': 1,
        'running': false,
        'startTimestampMs': null,
        'endTimestampMs': null,
        'snapshotRevision': 2,
      });

      final env = await _createEnv(
        initialBackendData: {
          SharedPrefsTaskRepository.storageKey: rawLegacyTasks,
          SharedPrefsTimerRepository.storageKey: rawLegacyTimer,
        },
      );

      final timer = env.container.read(timerProvider);
      final tasks = env.container.read(tasksProvider);
      await env.coordinator.hydrate(settings: const Settings());

      expect(timer.remainingSeconds, 1400);
      expect(timer.running, isFalse);
      expect(tasks.tasks.single.id, 'legacy-1');
      expect(tasks.tasks.single.focusedMs, 12000);
      expect(_readAggregate(env.backend)?.tasks.single.id, 'legacy-1');
      expect(
        env.backend.data[SharedPrefsTaskRepository.storageKey],
        rawLegacyTasks,
      );
      expect(
        env.backend.data[SharedPrefsTimerRepository.storageKey],
        rawLegacyTimer,
      );
      _expectNoLegacyWrites(env.backend);
    });

    test('mutating AppStateCoordinator before hydration throws StateError', () async {
      final env = await _createEnv();
      expect(
        () => env.coordinator.commitTasksOnly((current) => current.tasks),
        throwsStateError,
      );
      expect(
        () => env.coordinator.commitTimerOnly((current) => current.timer),
        throwsStateError,
      );
      expect(
        () => env.coordinator.commitBoundary(transform: (current) => current),
        throwsStateError,
      );
    });

    test('failed recovery persist blocks subsequent mutations and does not update lastCommittedState', () async {
      final startMs = DateTime.utc(2026, 1, 1, 12, 0, 0).millisecondsSinceEpoch;
      final runningAggregate = PersistedAppState(
        revision: 3,
        checkpointMs: startMs + 30000,
        tasks: [_task(id: 't1', focusedMs: 0)],
        activeInterval: ActiveIntervalRecord(taskId: 't1', anchorMs: startMs),
        timer: PersistedTimerRecord(
          mode: TimerMode.pomodoro,
          isRunning: true,
          cycleCount: 0,
          remainingSeconds: 1500,
          sessionStartMs: startMs,
          sessionEndMs: startMs + 1500000,
        ),
      );

      final backend = _TestBackend({
        PersistedAppState.storageKey: jsonEncode(runningAggregate.toJson()),
      })
        ..returnFalseOnWrite = true;

      final env = await _createEnv(backendOverride: backend);
      await expectLater(
        env.coordinator.hydrate(settings: const Settings()),
        throwsStateError,
      );

      expect(env.coordinator.recoveryPersistFailed, isTrue);
      expect(env.coordinator.lastCommittedState, isNull);

      backend.returnFalseOnWrite = false;
      await expectLater(
        env.coordinator.commitTasksOnly(
          (current) => [...current.tasks, _task(id: 't2', priority: 1)],
        ),
        throwsStateError,
      );

      // Original unrecovered aggregate on disk must remain untouched.
      expect(_readAggregate(backend)?.revision, 3);
      expect(_readAggregate(backend)?.timer.isRunning, isTrue);
    });
  });

  group('Concurrency, serialization, and failure handling', () {
    test('recovery completes strictly before queued task mutation on the same store lock', () async {
      final startMs = DateTime.utc(2026, 1, 1, 12, 0, 0).millisecondsSinceEpoch;
      final gate = Completer<void>();
      final writeEvents = <String>[];

      final runningAggregate = PersistedAppState(
        revision: 1,
        checkpointMs: startMs + 60000,
        tasks: [_task(id: 't1', focusedMs: 0)],
        activeInterval: ActiveIntervalRecord(taskId: 't1', anchorMs: startMs),
        timer: PersistedTimerRecord(
          mode: TimerMode.pomodoro,
          isRunning: true,
          cycleCount: 0,
          remainingSeconds: 1500,
          sessionStartMs: startMs,
          sessionEndMs: startMs + 1500000,
        ),
      );

      final backend = _TestBackend({
        PersistedAppState.storageKey: jsonEncode(runningAggregate.toJson()),
      })
        ..writeGate = gate
        ..onWriteAttempt = (_, value) {
          final parsed = PersistedAppState.tryFromJson(jsonDecode(value));
          writeEvents.add(
            'rev:${parsed?.revision},running:${parsed?.timer.isRunning},tasks:${parsed?.tasks.length}',
          );
        };

      final env = await _createEnv(backendOverride: backend);

      // Starts hydration (queues store.recover first behind gate).
      final hydrationFuture = env.coordinator.hydrate(settings: const Settings());
      // Queues task-only mutation immediately before recovery write completes.
      final taskFuture = env.coordinator.commitTasksOnly(
        (current) => [...current.tasks, _task(id: 't2', priority: 1)],
      );

      await _flushAsync();
      // Only the recovery write should have entered the backend.
      expect(writeEvents, ['rev:2,running:false,tasks:1']);

      backend.writeGate = null;
      gate.complete();
      await Future.wait([hydrationFuture, taskFuture]);

      expect(writeEvents, [
        'rev:2,running:false,tasks:1',
        'rev:3,running:false,tasks:2',
      ]);
      final persisted = _readAggregate(backend)!;
      expect(persisted.timer.isRunning, isFalse);
      expect(persisted.tasks.firstWhere((t) => t.id == 't1').focusedMs, 60000);
      expect(persisted.tasks.length, 2);
    });

    test('concurrent task edit and timer checkpoint preserve both changes', () async {
      final env = await _createEnv();
      final tasks = env.container.read(tasksProvider.notifier);
      final timer = env.container.read(timerProvider.notifier);

      tasks.addTask(title: 'Head', targetMinutes: 25);
      tasks.addTask(title: 'Second', targetMinutes: 25);
      final pending = env.container.read(tasksProvider).pendingTasks;
      final headId = pending[0].id;
      final secondId = pending[1].id;
      await _flushAsync();

      timer.start();
      await _flushAsync();

      final startMs = env.clock.nowMs();
      final gate = Completer<void>();
      env.backend.writeGate = gate;

      env.clock.advance(const Duration(seconds: 30));
      // Queue checkpoint (flushes headId to 30000ms) AND non-head edit simultaneously.
      tasks.checkpointIfDue(maxEndMs: env.container.read(timerProvider).endTimestampMs);
      tasks.editTask(secondId, 'Second edited', 15);

      await _flushAsync();
      env.backend.writeGate = null;
      gate.complete();
      await _flushAsync();

      final persisted = _readAggregate(env.backend)!;
      final persistedHead = persisted.tasks.firstWhere((t) => t.id == headId);
      final persistedSecond = persisted.tasks.firstWhere((t) => t.id == secondId);
      expect(persistedHead.focusedMs, 30000);
      expect(persistedSecond.title, 'Second edited');
      expect(persistedSecond.targetMinutes, 15);
      expect(persisted.timer.isRunning, isTrue);
      expect(persisted.activeInterval?.taskId, headId);
      expect(persisted.activeInterval?.anchorMs, startMs + 30000);
      expect(persisted.checkpointMs, startMs + 30000);
      _expectNoLegacyWrites(env.backend);
    });

    test('resetCycleCount while running preserves tasks, activeInterval, and checkpointMs', () async {
      final env = await _createEnv();
      final tasks = env.container.read(tasksProvider.notifier);
      final timer = env.container.read(timerProvider.notifier);

      tasks.addTask(title: 'Focus', targetMinutes: 25);
      final taskId = env.container.read(tasksProvider).activeTask!.id;
      await _flushAsync();

      // Build up cycleCount == 1 via skip (Pomodoro -> Break -> Pomodoro).
      timer.skip();
      timer.skip();
      timer.start();
      final startMs = env.clock.nowMs();
      await _flushAsync();

      env.clock.advance(const Duration(seconds: 12));
      timer.resetCycleCount();
      await _flushAsync();

      final persisted = _readAggregate(env.backend)!;
      expect(persisted.timer.cycleCount, 0);
      expect(persisted.timer.isRunning, isTrue);
      expect(persisted.checkpointMs, startMs);
      expect(persisted.activeInterval?.taskId, taskId);
      expect(persisted.activeInterval?.anchorMs, startMs);
      expect(persisted.tasks.single.focusedMs, 0);
    });

    test('failed write does not publish uncommitted state, does not fall back, and keeps store usable', () async {
      final env = await _createEnv();
      env.container.read(tasksProvider.notifier).addTask(
            title: 'Initial',
            targetMinutes: 25,
          );
      await _flushAsync();
      final committedBefore = env.coordinator.lastCommittedState!;

      env.backend.returnFalseOnWrite = true;
      await expectLater(
        env.coordinator.commitTasksOnly(
          (current) => [...current.tasks, _task(id: 'never-saved', priority: 1)],
        ),
        throwsStateError,
      );

      expect(env.coordinator.lastCommittedState, committedBefore);
      expect(env.coordinator.writeFailureCount, 1);
      expect(env.coordinator.lastWriteError, isNotNull);
      expect(_readAggregate(env.backend)?.tasks.length, 1);
      _expectNoLegacyWrites(env.backend);

      // Clearing failure lets subsequent mutations succeed cleanly.
      env.backend.returnFalseOnWrite = false;
      final committedAfter = await env.coordinator.commitTasksOnly(
        (current) => [...current.tasks, _task(id: 'saved-now', priority: 1)],
      );
      expect(committedAfter.tasks.length, 2);
      expect(env.coordinator.lastCommittedState, committedAfter);
    });
  });

  group('Integrated task, timer, and settings mutations', () {
    test('delete head task pauses and clears anchor in one write; Undo restores without resuming', () async {
      final env = await _createEnv();
      final tasks = env.container.read(tasksProvider.notifier);
      final timer = env.container.read(timerProvider.notifier);

      tasks.addTask(title: 'Current', targetMinutes: 25);
      tasks.addTask(title: 'Next', targetMinutes: 15);
      final pending = env.container.read(tasksProvider).pendingTasks;
      final currentId = pending[0].id;
      await _flushAsync();

      timer.start();
      await _flushAsync();
      env.clock.advance(const Duration(seconds: 20));
      final writesBeforeDelete = env.backend.writesTo(PersistedAppState.storageKey);

      tasks.deleteTask(currentId);
      final undoRev = tasks.undoRevision;
      await _flushAsync();

      expect(
        env.backend.writesTo(PersistedAppState.storageKey),
        writesBeforeDelete + 1,
      );
      final afterDelete = _readAggregate(env.backend)!;
      expect(afterDelete.timer.isRunning, isFalse);
      expect(afterDelete.activeInterval, isNull);
      expect(afterDelete.checkpointMs, isNull);
      expect(afterDelete.tasks.length, 1);

      tasks.undoDeletion(undoRev);
      await _flushAsync();
      final afterUndo = _readAggregate(env.backend)!;
      expect(afterUndo.timer.isRunning, isFalse);
      expect(afterUndo.activeInterval, isNull);
      expect(
        afterUndo.tasks.firstWhere((t) => t.id == currentId).focusedMs,
        20000,
      );
      _expectNoLegacyWrites(env.backend);
    });

    test('moveTaskPriority swapping head active task while running flushes and pauses atomically', () async {
      final env = await _createEnv();
      final tasks = env.container.read(tasksProvider.notifier);
      final timer = env.container.read(timerProvider.notifier);

      tasks.addTask(title: 'A', targetMinutes: 25);
      tasks.addTask(title: 'B', targetMinutes: 15);
      final pending = env.container.read(tasksProvider).pendingTasks;
      final aId = pending[0].id;
      final bId = pending[1].id;
      await _flushAsync();

      timer.start();
      await _flushAsync();
      env.clock.advance(const Duration(seconds: 15));
      final writesBeforeSwap = env.backend.writesTo(PersistedAppState.storageKey);

      tasks.moveTaskPriority(bId, moveUp: true);
      await _flushAsync();

      expect(
        env.backend.writesTo(PersistedAppState.storageKey),
        writesBeforeSwap + 1,
      );
      final persisted = _readAggregate(env.backend)!;
      expect(persisted.timer.isRunning, isFalse);
      expect(persisted.activeInterval, isNull);
      expect(persisted.headActiveTask?.id, bId);
      expect(persisted.tasks.firstWhere((t) => t.id == aId).focusedMs, 15000);
      _expectNoLegacyWrites(env.backend);
    });

    test('settings change flushes under previous mode and commits consistent aggregate', () async {
      final env = await _createEnv();
      final tasks = env.container.read(tasksProvider.notifier);
      final timer = env.container.read(timerProvider.notifier);
      final settings = env.container.read(settingsProvider.notifier);

      tasks.addTask(title: 'Overtime', targetMinutes: 1);
      tasks.addTask(title: 'Follow-up', targetMinutes: 5);
      final pending = env.container.read(tasksProvider).pendingTasks;
      final aId = pending[0].id;
      final bId = pending[1].id;
      await _flushAsync();

      timer.start();
      await _flushAsync();
      env.clock.advance(const Duration(seconds: 75));
      settings.updateSettings(autoAdvanceTask: true);
      await _flushAsync();

      final persisted = _readAggregate(env.backend)!;
      final persistedA = persisted.tasks.firstWhere((t) => t.id == aId);
      expect(persistedA.status, TaskStatus.completed);
      expect(persistedA.focusedMs, 75000);
      expect(persisted.timer.isRunning, isTrue);
      expect(persisted.activeInterval?.taskId, bId);
      expect(persisted.activeInterval?.anchorMs, env.clock.nowMs());
      expect(persisted.checkpointMs, env.clock.nowMs());
      _expectNoLegacyWrites(env.backend);
    });

    test('Break timer never credits task time or sets activeInterval', () async {
      final env = await _createEnv();
      final tasks = env.container.read(tasksProvider.notifier);
      final timer = env.container.read(timerProvider.notifier);

      tasks.addTask(title: 'Work', targetMinutes: 25);
      final id = env.container.read(tasksProvider).activeTask!.id;
      await _flushAsync();

      timer.switchMode(TimerMode.shortBreak);
      timer.start();
      await _flushAsync();

      env.clock.advance(const Duration(minutes: 3));
      timer.pause();
      await _flushAsync();

      final persisted = _readAggregate(env.backend)!;
      expect(persisted.timer.mode, TimerMode.shortBreak);
      expect(persisted.timer.isRunning, isFalse);
      expect(persisted.activeInterval, isNull);
      expect(persisted.tasks.singleWhere((t) => t.id == id).focusedMs, 0);
      _expectNoLegacyWrites(env.backend);
    });
  });

  group('Constructor wiring and failed-write rollback synchronization', () {
    test('appStateCoordinatorProvider constructs cleanly and forwards write errors to FlutterError.reportError', () async {
      final previousOnError = FlutterError.onError;
      final reportedDetails = <FlutterErrorDetails>[];
      FlutterError.onError = reportedDetails.add;
      addTearDown(() => FlutterError.onError = previousOnError);

      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();
      final backend = _TestBackend();
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          clockProvider.overrideWithValue(_FakeClock()),
          keyValueStorageBackendProvider.overrideWithValue(backend),
          notificationServiceProvider
              .overrideWithValue(const NoopNotificationService()),
          soundServiceProvider.overrideWithValue(const NoopSoundService()),
        ],
      );
      addTearDown(container.dispose);

      // Default provider constructs AppStateCoordinator with explicit named
      // parameters (store:, legacyBackend:, onPersistError:).
      final coordinator = container.read(appStateCoordinatorProvider);
      container.read(tasksProvider);
      await coordinator.hydrate(settings: const Settings());

      backend.returnFalseOnWrite = true;
      container.read(tasksProvider.notifier).addTask(
            title: 'Should fail',
            targetMinutes: 25,
          );
      await _flushAsync();

      expect(coordinator.writeFailureCount, 1);
      expect(coordinator.lastWriteError, isNotNull);
      expect(reportedDetails, hasLength(1));
      expect(reportedDetails.single.library, 'tawt/persistence');
      expect(container.read(tasksProvider).tasks, isEmpty);
      expect(_readAggregate(backend), isNull);

      // Also verify direct explicit construction with all named parameters.
      Object? directError;
      final directCoordinator = AppStateCoordinator(
        store: SharedPrefsAppStateStore(backend),
        legacyBackend: backend,
        onPersistError: (error, _) {
          directError = error;
        },
      );
      directCoordinator.hydrateSync(settings: const Settings());
      await expectLater(
        directCoordinator.commitTasksOnly(
          (current) => [...current.tasks, _task(id: 'direct-fail')],
        ),
        throwsStateError,
      );
      expect(directError, isNotNull);
    });

    test('failed task-only writes roll back add, edit, and delete and clear undo record', () async {
      final reportedErrors = <Object>[];
      final env = await _createEnv(
        onPersistError: (error, _) => reportedErrors.add(error),
      );
      final tasks = env.container.read(tasksProvider.notifier);

      tasks.addTask(title: 'Saved', targetMinutes: 25);
      await _flushAsync();
      final savedTask = env.container.read(tasksProvider).tasks.single;

      // Failed add rolls back while preserving user draft fields.
      tasks.setDraftTitle('Draft typing');
      env.backend.returnFalseOnWrite = true;
      tasks.addTask(title: 'Uncommitted', targetMinutes: 10);
      await _flushAsync();

      expect(env.container.read(tasksProvider).tasks, hasLength(1));
      expect(env.container.read(tasksProvider).tasks.single.id, savedTask.id);
      expect(reportedErrors, hasLength(1));

      // Failed edit rolls back title and targetMinutes.
      tasks.editTask(savedTask.id, 'Edited title', 45);
      await _flushAsync();

      expect(env.container.read(tasksProvider).tasks.single.title, 'Saved');
      expect(env.container.read(tasksProvider).tasks.single.targetMinutes, 25);
      expect(reportedErrors, hasLength(2));

      // Failed delete restores task and clears _lastDeletedTask so Undo cannot duplicate it.
      tasks.deleteTask(savedTask.id);
      final undoRev = tasks.undoRevision;
      await _flushAsync();

      expect(env.container.read(tasksProvider).tasks, hasLength(1));
      expect(env.container.read(tasksProvider).tasks.single.id, savedTask.id);
      expect(tasks.hasUndoRecord, isFalse);
      expect(reportedErrors, hasLength(3));

      // Calling Undo with the stale revision is now a safe no-op.
      env.backend.returnFalseOnWrite = false;
      tasks.undoDeletion(undoRev);
      await _flushAsync();
      expect(env.container.read(tasksProvider).tasks, hasLength(1));
      expect(_readAggregate(env.backend)?.tasks, hasLength(1));
      _expectNoLegacyWrites(env.backend);
    });

    test('failed timer boundary writes roll back timer state, active interval, checkpointMs, and notifications', () async {
      final notifications = _RecordingNotificationService();
      final env = await _createEnv(
        notificationServiceOverride: notifications,
      );
      final tasks = env.container.read(tasksProvider.notifier);
      final timer = env.container.read(timerProvider.notifier);

      tasks.addTask(title: 'Focus', targetMinutes: 25);
      final taskId = env.container.read(tasksProvider).activeTask!.id;
      await _flushAsync();

      // Failed start() rolls back running state, clears activeInterval, cancels notification.
      final cancelBeforeStartFail = notifications.cancelCount;
      env.backend.returnFalseOnWrite = true;
      timer.start();
      await _flushAsync();

      expect(env.container.read(timerProvider).running, isFalse);
      expect(env.container.read(tasksProvider).hasActiveInterval, isFalse);
      expect(env.coordinator.lastCheckpointMs, isNull);
      expect(notifications.cancelCount, greaterThan(cancelBeforeStartFail));
      expect(_readAggregate(env.backend)?.timer.isRunning, isFalse);

      // Successful start() establishes committed running state.
      env.backend.returnFalseOnWrite = false;
      timer.start();
      final startMs = env.clock.nowMs();
      await _flushAsync();
      final expectedEndMs = env.container.read(timerProvider).endTimestampMs;

      expect(env.container.read(timerProvider).running, isTrue);
      expect(env.container.read(tasksProvider).activeIntervalTaskId, taskId);
      expect(env.coordinator.lastCheckpointMs, startMs);

      // Failed pause() rolls back to running state, restores activeInterval and checkpointMs,
      // and reschedules session-end notification.
      final scheduleBeforePauseFail = notifications.scheduleCount;
      env.clock.advance(const Duration(seconds: 10));
      env.backend.returnFalseOnWrite = true;
      timer.pause();
      await _flushAsync();

      expect(env.container.read(timerProvider).running, isTrue);
      expect(env.container.read(timerProvider).endTimestampMs, expectedEndMs);
      expect(env.container.read(tasksProvider).activeIntervalTaskId, taskId);
      expect(env.container.read(tasksProvider).activeIntervalStartMs, startMs);
      expect(env.coordinator.lastCheckpointMs, startMs);
      expect(notifications.scheduleCount, scheduleBeforePauseFail + 1);
      expect(notifications.lastScheduledEndMs, expectedEndMs);
      expect(notifications.lastScheduledMode, TimerMode.pomodoro);
      expect(_readAggregate(env.backend)?.timer.isRunning, isTrue);

      // Failed resetCycleCount() while running keeps cycleCount and activeInterval.
      env.backend.returnFalseOnWrite = false;
      timer.pause();
      await _flushAsync();
      timer.skip();
      timer.skip();
      timer.start();
      await _flushAsync();
      expect(env.container.read(timerProvider).cycleCount, 1);
      expect(env.container.read(timerProvider).running, isTrue);

      env.backend.returnFalseOnWrite = true;
      timer.resetCycleCount();
      await _flushAsync();
      expect(env.container.read(timerProvider).cycleCount, 1);
      expect(env.container.read(timerProvider).running, isTrue);
      expect(env.container.read(tasksProvider).activeIntervalTaskId, taskId);
      expect(_readAggregate(env.backend)?.timer.cycleCount, 1);
      _expectNoLegacyWrites(env.backend);
    });

    test('failed write followed by successful newer operation settles on newer committed aggregate', () async {
      final env = await _createEnv();
      final tasks = env.container.read(tasksProvider.notifier);

      tasks.addTask(title: 'First', targetMinutes: 25);
      await _flushAsync();

      env.backend.returnFalseOnWrite = true;
      tasks.addTask(title: 'Failed second', targetMinutes: 15);
      await _flushAsync();
      expect(env.container.read(tasksProvider).tasks.map((t) => t.title), [
        'First',
      ]);

      env.backend.returnFalseOnWrite = false;
      tasks.addTask(title: 'Committed third', targetMinutes: 20);
      await _flushAsync();

      final notifierTitles =
          env.container.read(tasksProvider).tasks.map((t) => t.title).toList();
      final diskTitles =
          _readAggregate(env.backend)!.tasks.map((t) => t.title).toList();
      expect(notifierTitles, ['First', 'Committed third']);
      expect(diskTitles, ['First', 'Committed third']);
      expect(env.coordinator.writeFailureCount, 1);
    });

    test('stale failed concurrent write does not roll back newer queued successful write', () async {
      final env = await _createEnv();
      final tasks = env.container.read(tasksProvider.notifier);
      final timer = env.container.read(timerProvider.notifier);

      tasks.addTask(title: 'Initial', targetMinutes: 25);
      await _flushAsync();
      final initialId = env.container.read(tasksProvider).tasks.single.id;

      timer.start();
      await _flushAsync();
      final startMs = env.clock.nowMs();

      // Gate writes and make only the first queued write fail.
      final gate = Completer<void>();
      env.backend.writeGate = gate;
      env.backend.failNextWrites = 1;

      // Op 1: boundary checkpoint (advances checkpointMs +30s) -> fails.
      env.clock.advance(const Duration(seconds: 30));
      tasks.checkpointIfDue(
        maxEndMs: env.container.read(timerProvider).endTimestampMs,
      );
      // Op 2: concurrent task edit queued behind Op 1 -> succeeds.
      tasks.editTask(initialId, 'Initial edited', 30);

      await _flushAsync();
      env.backend.writeGate = null;
      gate.complete();
      await _flushAsync();

      final persisted = _readAggregate(env.backend)!;
      final notifierTasks = env.container.read(tasksProvider);
      expect(env.coordinator.writeFailureCount, 1);
      expect(persisted.tasks.single.title, 'Initial edited');
      expect(persisted.tasks.single.targetMinutes, 30);
      expect(persisted.tasks.single.focusedMs, 0);
      expect(persisted.timer.isRunning, isTrue);
      expect(persisted.checkpointMs, startMs);

      expect(notifierTasks.tasks.single.title, 'Initial edited');
      expect(notifierTasks.tasks.single.targetMinutes, 30);
      expect(notifierTasks.tasks.single.focusedMs, 0);
      expect(notifierTasks.activeIntervalStartMs, startMs);
      expect(env.container.read(timerProvider).running, isTrue);
      expect(env.coordinator.lastCheckpointMs, startMs);
      _expectNoLegacyWrites(env.backend);
    });

    test('successful persistence keeps draftTitle and live running remainingSeconds intact', () async {
      final env = await _createEnv();
      final tasks = env.container.read(tasksProvider.notifier);
      final timer = env.container.read(timerProvider.notifier);

      tasks.addTask(title: 'Focus', targetMinutes: 25);
      await _flushAsync();

      timer.start();
      await _flushAsync();

      // Simulate in-memory draft input and a ticked countdown value before the
      // async checkpoint write settles.
      tasks.setDraftTitle('Next idea');
      final gate = Completer<void>();
      env.backend.writeGate = gate;

      env.clock.advance(const Duration(seconds: 30));
      tasks.checkpointIfDue(
        maxEndMs: env.container.read(timerProvider).endTimestampMs,
      );
      final remainingBeforeCommit =
          env.container.read(timerProvider).remainingSeconds;

      await _flushAsync();
      env.backend.writeGate = null;
      gate.complete();
      await _flushAsync();

      expect(env.container.read(tasksProvider).draftTitle, 'Next idea');
      expect(env.container.read(tasksProvider).tasks.single.focusedMs, 30000);
      expect(
        env.container.read(timerProvider).remainingSeconds,
        remainingBeforeCommit,
      );
      expect(_readAggregate(env.backend)?.tasks.single.focusedMs, 30000);
    });
  });
}
