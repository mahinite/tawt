import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tawt/features/settings/domain/settings.dart';
import 'package:tawt/features/tasks/data/task_repository_impl.dart';
import 'package:tawt/features/tasks/domain/task.dart';
import 'package:tawt/features/tasks/domain/task_repository.dart';
import 'package:tawt/features/tasks/presentation/tasks_notifier.dart';
import 'package:tawt/features/timer/data/timer_repository.dart';
import 'package:tawt/features/timer/domain/timer_mode.dart';
import 'package:tawt/features/timer/domain/timer_state.dart';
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

class _RecordingTaskRepository implements TaskRepository {
  _RecordingTaskRepository(this._inner, this.events);

  final TaskRepository _inner;
  final List<String> events;
  bool shouldThrow = false;
  int saveCount = 0;
  Completer<void>? gate;

  @override
  TasksSnapshot load() => _inner.load();

  @override
  Future<void> save(TasksSnapshot snapshot) async {
    saveCount++;
    events.add('task:${snapshot.snapshotRevision}');
    if (gate != null) {
      await gate!.future;
    }
    if (shouldThrow) {
      throw StateError('Simulated task save failure');
    }
    await _inner.save(snapshot);
  }
}

class _RecordingTimerRepository implements TimerRepository {
  _RecordingTimerRepository(this._inner, this.events);

  final TimerRepository _inner;
  final List<String> events;
  bool shouldThrow = false;
  int saveCount = 0;

  @override
  TimerState? loadRaw() => _inner.loadRaw();

  @override
  TimerSnapshot? loadRawSnapshot() => _inner.loadRawSnapshot();

  @override
  TimerState load(Settings settings, Clock clock) => _inner.load(settings, clock);

  @override
  Future<void> save(TimerState state, {int snapshotRevision = 0}) async {
    saveCount++;
    events.add('timer:$snapshotRevision');
    if (shouldThrow) {
      throw StateError('Simulated timer save failure');
    }
    await _inner.save(state, snapshotRevision: snapshotRevision);
  }
}

class _RecordingCheckpointRepository implements RecoveryCheckpointRepository {
  _RecordingCheckpointRepository(this._inner, this.events);

  final RecoveryCheckpointRepository _inner;
  final List<String> events;
  bool shouldThrow = false;
  int saveCount = 0;

  @override
  RecoveryCheckpoint? load() => _inner.load();

  @override
  Future<void> save(RecoveryCheckpoint checkpoint) async {
    saveCount++;
    events.add('checkpoint:${checkpoint.revision}');
    if (shouldThrow) {
      throw StateError('Simulated checkpoint save failure');
    }
    await _inner.save(checkpoint);
  }
}

Future<void> _flushMicrotasks() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

Task _sampleTask({
  String id = 't1',
  int focusedMs = 0,
  int targetMinutes = 25,
  TaskStatus status = TaskStatus.active,
  int priority = 0,
  int createdAtMs = 0,
}) {
  return Task(
    id: id,
    title: 'Task $id',
    targetMinutes: targetMinutes,
    focusedMs: focusedMs,
    status: status,
    priority: priority,
    createdAtMs: createdAtMs,
  );
}

class _CountingKeyValueBackend implements KeyValueStorageBackend {
  _CountingKeyValueBackend(this._inner);

  final KeyValueStorageBackend _inner;
  final List<String> writtenKeys = <String>[];

  int writesTo(String key) => writtenKeys.where((k) => k == key).length;

  PersistedAppState? readAggregate() {
    final raw = _inner.readString(PersistedAppState.storageKey);
    if (raw == null) return null;
    return PersistedAppState.tryFromJson(jsonDecode(raw));
  }

  @override
  String? readString(String key) => _inner.readString(key);

  @override
  Future<bool> writeString(String key, String value) {
    writtenKeys.add(key);
    return _inner.writeString(key, value);
  }
}

Future<
    ({
      ProviderContainer container,
      SharedPreferences prefs,
      _FakeClock clock,
      List<String> events,
      _RecordingTaskRepository taskRepo,
      _RecordingTimerRepository timerRepo,
      _RecordingCheckpointRepository checkpointRepo,
      _CountingKeyValueBackend backend,
    })> _createEnv({
  Map<String, Object> initialPrefs = const {},
  DateTime? initialTime,
}) async {
  SharedPreferences.setMockInitialValues(initialPrefs);
  final prefs = await SharedPreferences.getInstance();
  final clock = _FakeClock(initialTime);
  final events = <String>[];
  final taskRepo =
      _RecordingTaskRepository(SharedPrefsTaskRepository(prefs), events);
  final timerRepo =
      _RecordingTimerRepository(SharedPrefsTimerRepository(prefs), events);
  final checkpointRepo = _RecordingCheckpointRepository(
    SharedPrefsRecoveryCheckpointRepository(prefs),
    events,
  );
  final backend = _CountingKeyValueBackend(SharedPrefsKeyValueBackend(prefs));

  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      clockProvider.overrideWithValue(clock),
      taskRepositoryProvider.overrideWithValue(taskRepo),
      timerRepositoryProvider.overrideWithValue(timerRepo),
      recoveryCheckpointRepositoryProvider.overrideWithValue(checkpointRepo),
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
    events: events,
    taskRepo: taskRepo,
    timerRepo: timerRepo,
    checkpointRepo: checkpointRepo,
    backend: backend,
  );
}

void main() {
  group('RecoveryCheckpoint JSON validation', () {
    test('round-trips valid running and paused checkpoints', () {
      const running = RecoveryCheckpoint(
        revision: 3,
        checkpointMs: 120000,
        timerMode: TimerMode.pomodoro,
        timerRunning: true,
        cycleCount: 1,
        remainingSecondsAtCheckpoint: 1380,
        sessionStartMs: 0,
        sessionEndMs: 1500000,
        activeTaskId: 'task-1',
        activeTaskAnchorMs: 60000,
        taskSnapshotRevision: 2,
        timerSnapshotRevision: 3,
      );
      expect(RecoveryCheckpoint.tryFromJson(running.toJson()), running);

      const paused = RecoveryCheckpoint(
        revision: 4,
        checkpointMs: 150000,
        timerMode: TimerMode.shortBreak,
        timerRunning: false,
        cycleCount: 2,
        remainingSecondsAtCheckpoint: 300,
        taskSnapshotRevision: 2,
        timerSnapshotRevision: 4,
      );
      expect(RecoveryCheckpoint.tryFromJson(paused.toJson()), paused);
    });

    test('rejects unknown version, invalid fields, and broken invariants', () {
      final base = const RecoveryCheckpoint(
        revision: 1,
        checkpointMs: 10000,
        timerMode: TimerMode.pomodoro,
        timerRunning: true,
        cycleCount: 0,
        remainingSecondsAtCheckpoint: 1490,
        sessionStartMs: 5000,
        sessionEndMs: 1505000,
        activeTaskId: 't1',
        activeTaskAnchorMs: 5000,
        taskSnapshotRevision: 1,
        timerSnapshotRevision: 1,
      ).toJson();

      expect(
        RecoveryCheckpoint.tryFromJson({...base, 'version': 2}),
        isNull,
      );
      expect(
        RecoveryCheckpoint.tryFromJson({...base, 'revision': -1}),
        isNull,
      );
      expect(
        RecoveryCheckpoint.tryFromJson({...base, 'timerMode': 'unknown'}),
        isNull,
      );
      expect(
        RecoveryCheckpoint.tryFromJson({...base, 'sessionStartMs': null}),
        isNull,
      );
      expect(
        RecoveryCheckpoint.tryFromJson({...base, 'sessionEndMs': 4000}),
        isNull,
      );
      expect(
        RecoveryCheckpoint.tryFromJson({...base, 'checkpointMs': 4000}),
        isNull,
      );
      // Partial task anchor pair
      expect(
        RecoveryCheckpoint.tryFromJson({...base, 'activeTaskAnchorMs': null}),
        isNull,
      );
      expect(
        RecoveryCheckpoint.tryFromJson({...base, 'activeTaskId': null}),
        isNull,
      );
      // Task anchor on Break or paused session
      expect(
        RecoveryCheckpoint.tryFromJson({
          ...base,
          'timerMode': TimerMode.shortBreak.id,
        }),
        isNull,
      );
      expect(
        RecoveryCheckpoint.tryFromJson({...base, 'timerRunning': false}),
        isNull,
      );
      // Corrupt non-null timestamp on paused checkpoint
      expect(
        RecoveryCheckpoint.tryFromJson({
          ...base,
          'timerRunning': false,
          'activeTaskId': null,
          'activeTaskAnchorMs': null,
          'sessionStartMs': 'oops',
        }),
        isNull,
      );
      // checkpointMs > sessionEndMs is allowed and clamped during recovery
      expect(
        RecoveryCheckpoint.tryFromJson({...base, 'checkpointMs': 2000000}),
        isNotNull,
      );
    });
  });

  group('CheckpointCommitter strict ordering and crash consistency', () {
    test('writes task, then timer, then checkpoint in strict order', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final events = <String>[];
      final taskRepo =
          _RecordingTaskRepository(SharedPrefsTaskRepository(prefs), events);
      final timerRepo =
          _RecordingTimerRepository(SharedPrefsTimerRepository(prefs), events);
      final cpRepo = _RecordingCheckpointRepository(
        SharedPrefsRecoveryCheckpointRepository(prefs),
        events,
      );

      final committer = CheckpointCommitter(
        taskRepository: taskRepo,
        timerRepository: timerRepo,
        checkpointRepository: cpRepo,
      );

      await committer.commit(
        tasksSnapshot: TasksSnapshot(tasks: [_sampleTask()], snapshotRevision: 1),
        timerSnapshot: const TimerSnapshot(
          state: TimerState(
            mode: TimerMode.pomodoro,
            remainingSeconds: 1500,
            running: true,
            cycleCount: 0,
            startTimestampMs: 1000,
            endTimestampMs: 1501000,
          ),
          snapshotRevision: 1,
        ),
        checkpoint: const RecoveryCheckpoint(
          revision: 1,
          checkpointMs: 1000,
          timerMode: TimerMode.pomodoro,
          timerRunning: true,
          cycleCount: 0,
          remainingSecondsAtCheckpoint: 1500,
          sessionStartMs: 1000,
          sessionEndMs: 1501000,
          taskSnapshotRevision: 1,
          timerSnapshotRevision: 1,
        ),
      );

      expect(events, ['task:1', 'timer:1', 'checkpoint:1']);
    });

    test('aborts later steps on task or timer failure and retries pending task write', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final events = <String>[];
      final taskRepo =
          _RecordingTaskRepository(SharedPrefsTaskRepository(prefs), events);
      final timerRepo =
          _RecordingTimerRepository(SharedPrefsTimerRepository(prefs), events);
      final cpRepo = _RecordingCheckpointRepository(
        SharedPrefsRecoveryCheckpointRepository(prefs),
        events,
      );

      final committer = CheckpointCommitter(
        taskRepository: taskRepo,
        timerRepository: timerRepo,
        checkpointRepository: cpRepo,
      );

      final tasksSnap = TasksSnapshot(tasks: [_sampleTask()], snapshotRevision: 2);
      const timerSnap = TimerSnapshot(
        state: TimerState(
          mode: TimerMode.pomodoro,
          remainingSeconds: 1470,
          running: true,
          cycleCount: 0,
          startTimestampMs: 0,
          endTimestampMs: 1500000,
        ),
        snapshotRevision: 2,
      );
      const cp = RecoveryCheckpoint(
        revision: 2,
        checkpointMs: 30000,
        timerMode: TimerMode.pomodoro,
        timerRunning: true,
        cycleCount: 0,
        remainingSecondsAtCheckpoint: 1470,
        sessionStartMs: 0,
        sessionEndMs: 1500000,
        taskSnapshotRevision: 2,
        timerSnapshotRevision: 2,
      );

      // Step 1 fails: neither timer nor checkpoint may be written
      taskRepo.shouldThrow = true;
      await expectLater(
        committer.commit(
          tasksSnapshot: tasksSnap,
          timerSnapshot: timerSnap,
          checkpoint: cp,
        ),
        throwsStateError,
      );
      expect(events, ['task:2']);
      expect(cpRepo.load(), isNull);

      // Next commit with persistTasks: false must still persist the pending task snapshot
      taskRepo.shouldThrow = false;
      timerRepo.shouldThrow = true;
      events.clear();
      await expectLater(
        committer.commit(
          tasksSnapshot: tasksSnap,
          timerSnapshot: timerSnap,
          checkpoint: cp,
          persistTasks: false,
        ),
        throwsStateError,
      );
      expect(events, ['task:2', 'timer:2']);
      expect(cpRepo.load(), isNull);

      // Checkpoint write failure leaves previous committed checkpoint intact
      timerRepo.shouldThrow = false;
      cpRepo.shouldThrow = true;
      events.clear();
      await expectLater(
        committer.commit(
          tasksSnapshot: tasksSnap,
          timerSnapshot: timerSnap,
          checkpoint: cp,
          persistTasks: false,
        ),
        throwsStateError,
      );
      expect(events, ['timer:2', 'checkpoint:2']);
      expect(cpRepo.load(), isNull);
    });

    test('superseded commit skips stale checkpoint and carries forward pending task persist', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final events = <String>[];
      final taskRepo =
          _RecordingTaskRepository(SharedPrefsTaskRepository(prefs), events);
      final timerRepo =
          _RecordingTimerRepository(SharedPrefsTimerRepository(prefs), events);
      final cpRepo = _RecordingCheckpointRepository(
        SharedPrefsRecoveryCheckpointRepository(prefs),
        events,
      );

      final committer = CheckpointCommitter(
        taskRepository: taskRepo,
        timerRepository: timerRepo,
        checkpointRepository: cpRepo,
      );

      final gate = Completer<void>();
      taskRepo.gate = gate;

      final f1 = committer.commit(
        tasksSnapshot: TasksSnapshot(tasks: [_sampleTask()], snapshotRevision: 1),
        timerSnapshot: const TimerSnapshot(
          state: TimerState(
            mode: TimerMode.pomodoro,
            remainingSeconds: 1500,
            running: true,
            cycleCount: 0,
            startTimestampMs: 0,
            endTimestampMs: 1500000,
          ),
          snapshotRevision: 1,
        ),
        checkpoint: const RecoveryCheckpoint(
          revision: 1,
          checkpointMs: 0,
          timerMode: TimerMode.pomodoro,
          timerRunning: true,
          cycleCount: 0,
          remainingSecondsAtCheckpoint: 1500,
          sessionStartMs: 0,
          sessionEndMs: 1500000,
          taskSnapshotRevision: 1,
          timerSnapshotRevision: 1,
        ),
      );

      // Supersede commit 1 before it starts Step 1: commit 1 is skipped entirely
      // and commit 2 carries forward _pendingTaskPersist even with persistTasks: false.
      final f2 = committer.commit(
        tasksSnapshot: TasksSnapshot(tasks: [_sampleTask()], snapshotRevision: 2),
        timerSnapshot: const TimerSnapshot(
          state: TimerState(
            mode: TimerMode.pomodoro,
            remainingSeconds: 1470,
            running: true,
            cycleCount: 0,
            startTimestampMs: 0,
            endTimestampMs: 1500000,
          ),
          snapshotRevision: 2,
        ),
        checkpoint: const RecoveryCheckpoint(
          revision: 2,
          checkpointMs: 30000,
          timerMode: TimerMode.pomodoro,
          timerRunning: true,
          cycleCount: 0,
          remainingSecondsAtCheckpoint: 1470,
          sessionStartMs: 0,
          sessionEndMs: 1500000,
          taskSnapshotRevision: 2,
          timerSnapshotRevision: 2,
        ),
        persistTasks: false,
      );

      taskRepo.gate = null;
      gate.complete();
      await Future.wait([f1, f2]);

      expect(events, ['task:2', 'timer:2', 'checkpoint:2']);
      expect(cpRepo.load()?.revision, 2);
      expect(taskRepo.load().snapshotRevision, 2);
    });
  });

  group('RecoveryCoordinator cold-start matrix', () {
    const settings = Settings();
    const startMs = 1000000;
    const endMs = startMs + 25 * 60000;

    test('uses the single checkpointMs cutoff for both timer and task recovery', () {
      const checkpointMs = startMs + 2 * 60000;
      const crashReopenMs = startMs + 10 * 60000;

      final result = RecoveryCoordinator.resolve(
        checkpoint: const RecoveryCheckpoint(
          revision: 3,
          checkpointMs: checkpointMs,
          timerMode: TimerMode.pomodoro,
          timerRunning: true,
          cycleCount: 0,
          remainingSecondsAtCheckpoint: 23 * 60,
          sessionStartMs: startMs,
          sessionEndMs: endMs,
          activeTaskId: 't1',
          activeTaskAnchorMs: startMs,
          taskSnapshotRevision: 3,
          timerSnapshotRevision: 3,
        ),
        tasksSnapshot: TasksSnapshot(
          tasks: [_sampleTask(focusedMs: 0)],
          activeIntervalTaskId: 't1',
          activeIntervalStartMs: startMs,
          snapshotRevision: 3,
        ),
        timerSnapshot: const TimerSnapshot(
          state: TimerState(
            mode: TimerMode.pomodoro,
            remainingSeconds: 25 * 60,
            running: true,
            cycleCount: 0,
            startTimestampMs: startMs,
            endTimestampMs: endMs,
          ),
          snapshotRevision: 3,
        ),
        settings: settings,
        nowMs: crashReopenMs,
      );

      expect(result.status, ColdStartRecoveryStatus.recoveredFromCheckpoint);
      expect(result.effectiveCutoffMs, checkpointMs);
      expect(result.timerSnapshot.state.running, isFalse);
      expect(result.timerSnapshot.state.remainingSeconds, 23 * 60);
      expect(result.tasksSnapshot.tasks.single.focusedMs, 2 * 60000);
      expect(result.tasksSnapshot.activeIntervalTaskId, isNull);
      expect(result.tasksSnapshot.activeIntervalStartMs, isNull);
      expect(result.needsPersist, isTrue);
    });

    test('task snapshot already flushed past checkpoint credits zero extra time', () {
      const checkpointMs = startMs + 30000;
      final result = RecoveryCoordinator.resolve(
        checkpoint: const RecoveryCheckpoint(
          revision: 1,
          checkpointMs: checkpointMs,
          timerMode: TimerMode.pomodoro,
          timerRunning: true,
          cycleCount: 0,
          remainingSecondsAtCheckpoint: 1470,
          sessionStartMs: startMs,
          sessionEndMs: endMs,
          activeTaskId: 't1',
          activeTaskAnchorMs: startMs,
          taskSnapshotRevision: 1,
          timerSnapshotRevision: 1,
        ),
        tasksSnapshot: TasksSnapshot(
          tasks: [_sampleTask(focusedMs: 60000)],
          activeIntervalTaskId: 't1',
          activeIntervalStartMs: startMs + 60000,
          snapshotRevision: 2,
        ),
        timerSnapshot: const TimerSnapshot(
          state: TimerState(
            mode: TimerMode.pomodoro,
            remainingSeconds: 1440,
            running: true,
            cycleCount: 0,
            startTimestampMs: startMs,
            endTimestampMs: endMs,
          ),
          snapshotRevision: 1,
        ),
        settings: settings,
        nowMs: startMs + 5 * 60000,
      );

      expect(result.tasksSnapshot.tasks.single.focusedMs, 60000);
      expect(result.timerSnapshot.state.remainingSeconds, 1470);
      expect(result.timerSnapshot.state.running, isFalse);
    });

    test('allows non-checkpoint task edits with higher taskSnapshotRevision', () {
      const checkpointMs = startMs + 30000;
      final result = RecoveryCoordinator.resolve(
        checkpoint: const RecoveryCheckpoint(
          revision: 1,
          checkpointMs: checkpointMs,
          timerMode: TimerMode.pomodoro,
          timerRunning: true,
          cycleCount: 0,
          remainingSecondsAtCheckpoint: 1470,
          sessionStartMs: startMs,
          sessionEndMs: endMs,
          activeTaskId: 't1',
          activeTaskAnchorMs: startMs,
          taskSnapshotRevision: 1,
          timerSnapshotRevision: 1,
        ),
        tasksSnapshot: TasksSnapshot(
          tasks: [
            _sampleTask(id: 't1', focusedMs: 0, priority: 0),
            _sampleTask(id: 't2', focusedMs: 0, priority: 1),
          ],
          activeIntervalTaskId: 't1',
          activeIntervalStartMs: startMs,
          snapshotRevision: 2,
        ),
        timerSnapshot: const TimerSnapshot(
          state: TimerState(
            mode: TimerMode.pomodoro,
            remainingSeconds: 1500,
            running: true,
            cycleCount: 0,
            startTimestampMs: startMs,
            endTimestampMs: endMs,
          ),
          snapshotRevision: 1,
        ),
        settings: settings,
        nowMs: startMs + 3 * 60000,
      );

      expect(result.status, ColdStartRecoveryStatus.recoveredFromCheckpoint);
      expect(result.tasksSnapshot.tasks.length, 2);
      expect(result.tasksSnapshot.tasks.first.focusedMs, 30000);
      expect(result.timerSnapshot.state.remainingSeconds, 1470);
    });

    test('prefers paused checkpoint even if rawTimer still looks running', () {
      final result = RecoveryCoordinator.resolve(
        checkpoint: const RecoveryCheckpoint(
          revision: 5,
          checkpointMs: startMs + 45000,
          timerMode: TimerMode.pomodoro,
          timerRunning: false,
          cycleCount: 1,
          remainingSecondsAtCheckpoint: 1200,
          taskSnapshotRevision: 5,
          timerSnapshotRevision: 5,
        ),
        tasksSnapshot: TasksSnapshot(
          tasks: [_sampleTask(focusedMs: 45000)],
          activeIntervalTaskId: 't1',
          activeIntervalStartMs: startMs + 45000,
          snapshotRevision: 5,
        ),
        timerSnapshot: const TimerSnapshot(
          state: TimerState(
            mode: TimerMode.pomodoro,
            remainingSeconds: 1100,
            running: true,
            cycleCount: 1,
            startTimestampMs: startMs,
            endTimestampMs: endMs,
          ),
          snapshotRevision: 6,
        ),
        settings: settings,
        nowMs: startMs + 10 * 60000,
      );

      expect(result.status, ColdStartRecoveryStatus.recoveredFromCheckpoint);
      expect(result.timerSnapshot.state.running, isFalse);
      expect(result.timerSnapshot.state.remainingSeconds, 1200);
      expect(result.tasksSnapshot.tasks.single.focusedMs, 45000);
      expect(result.tasksSnapshot.activeIntervalTaskId, isNull);
      expect(result.needsPersist, isTrue);
    });

    test('missing or revision-ahead checkpoint falls back conservatively without wall-clock drain', () {
      final missingResult = RecoveryCoordinator.resolve(
        checkpoint: null,
        tasksSnapshot: TasksSnapshot(
          tasks: [_sampleTask(focusedMs: 10000)],
          activeIntervalTaskId: 't1',
          activeIntervalStartMs: startMs,
          snapshotRevision: 1,
        ),
        timerSnapshot: const TimerSnapshot(
          state: TimerState(
            mode: TimerMode.pomodoro,
            remainingSeconds: 1400,
            running: true,
            cycleCount: 0,
            startTimestampMs: startMs,
            endTimestampMs: endMs,
          ),
          snapshotRevision: 1,
        ),
        settings: settings,
        nowMs: startMs + 20 * 60000,
      );

      expect(missingResult.status, ColdStartRecoveryStatus.recoveredConservatively);
      expect(missingResult.timerSnapshot.state.running, isFalse);
      expect(missingResult.timerSnapshot.state.remainingSeconds, 1400);
      expect(missingResult.tasksSnapshot.tasks.single.focusedMs, 10000);
      expect(missingResult.tasksSnapshot.activeIntervalTaskId, isNull);
      expect(missingResult.needsPersist, isTrue);

      final aheadResult = RecoveryCoordinator.resolve(
        checkpoint: const RecoveryCheckpoint(
          revision: 9,
          checkpointMs: startMs + 5 * 60000,
          timerMode: TimerMode.pomodoro,
          timerRunning: true,
          cycleCount: 0,
          remainingSecondsAtCheckpoint: 1200,
          sessionStartMs: startMs,
          sessionEndMs: endMs,
          activeTaskId: 't1',
          activeTaskAnchorMs: startMs,
          taskSnapshotRevision: 99,
          timerSnapshotRevision: 1,
        ),
        tasksSnapshot: TasksSnapshot(
          tasks: [_sampleTask(focusedMs: 10000)],
          activeIntervalTaskId: 't1',
          activeIntervalStartMs: startMs,
          snapshotRevision: 1,
        ),
        timerSnapshot: const TimerSnapshot(
          state: TimerState(
            mode: TimerMode.pomodoro,
            remainingSeconds: 1400,
            running: true,
            cycleCount: 0,
            startTimestampMs: startMs,
            endTimestampMs: endMs,
          ),
          snapshotRevision: 1,
        ),
        settings: settings,
        nowMs: startMs + 20 * 60000,
      );

      expect(aheadResult.status, ColdStartRecoveryStatus.recoveredConservatively);
      expect(aheadResult.timerSnapshot.state.remainingSeconds, 1400);
      expect(aheadResult.tasksSnapshot.tasks.single.focusedMs, 10000);
    });

    test('Break checkpoint recovers paused with zero task focus credited', () {
      final result = RecoveryCoordinator.resolve(
        checkpoint: const RecoveryCheckpoint(
          revision: 2,
          checkpointMs: startMs + 60000,
          timerMode: TimerMode.shortBreak,
          timerRunning: true,
          cycleCount: 1,
          remainingSecondsAtCheckpoint: 240,
          sessionStartMs: startMs,
          sessionEndMs: startMs + 300000,
          taskSnapshotRevision: 2,
          timerSnapshotRevision: 2,
        ),
        tasksSnapshot: TasksSnapshot(
          tasks: [_sampleTask(focusedMs: 30000)],
          activeIntervalTaskId: 't1',
          activeIntervalStartMs: startMs,
          snapshotRevision: 2,
        ),
        timerSnapshot: const TimerSnapshot(
          state: TimerState(
            mode: TimerMode.shortBreak,
            remainingSeconds: 300,
            running: true,
            cycleCount: 1,
            startTimestampMs: startMs,
            endTimestampMs: startMs + 300000,
          ),
          snapshotRevision: 2,
        ),
        settings: settings,
        nowMs: startMs + 10 * 60000,
      );

      expect(result.timerSnapshot.state.mode, TimerMode.shortBreak);
      expect(result.timerSnapshot.state.running, isFalse);
      expect(result.timerSnapshot.state.remainingSeconds, 240);
      expect(result.tasksSnapshot.tasks.single.focusedMs, 30000);
      expect(result.tasksSnapshot.activeIntervalTaskId, isNull);
    });

    test('clean paused checkpoint reports needsPersist false', () {
      final result = RecoveryCoordinator.resolve(
        checkpoint: const RecoveryCheckpoint(
          revision: 4,
          checkpointMs: startMs + 60000,
          timerMode: TimerMode.pomodoro,
          timerRunning: false,
          cycleCount: 0,
          remainingSecondsAtCheckpoint: 1440,
          taskSnapshotRevision: 4,
          timerSnapshotRevision: 4,
        ),
        tasksSnapshot: TasksSnapshot(
          tasks: [_sampleTask(focusedMs: 60000)],
          snapshotRevision: 4,
        ),
        timerSnapshot: const TimerSnapshot(
          state: TimerState(
            mode: TimerMode.pomodoro,
            remainingSeconds: 1440,
            running: false,
            cycleCount: 0,
          ),
          snapshotRevision: 4,
        ),
        settings: settings,
        nowMs: startMs + 60 * 60000,
      );

      expect(result.status, ColdStartRecoveryStatus.clean);
      expect(result.needsPersist, isFalse);
    });
  });

  group('End-to-end provider recovery and cadence', () {
    test('corrupt checkpoint JSON falls back conservatively while preserving valid tasks', () async {
      final env = await _createEnv(
        initialPrefs: {
          SharedPrefsRecoveryCheckpointRepository.storageKey: '{not valid json',
          SharedPrefsTimerRepository.storageKey: jsonEncode({
            'mode': 'pomodoro',
            'remainingSeconds': 1200,
            'cycleCount': 0,
            'running': true,
            'startTimestampMs': 1000,
            'endTimestampMs': 1201000,
            'snapshotRevision': 1,
          }),
          SharedPrefsTaskRepository.storageKey: jsonEncode({
            'tasks': [
              {
                'id': 't1',
                'title': 'Keep me',
                'targetMinutes': 25,
                'focusedMs': 30000,
                'status': 'active',
                'priority': 0,
                'createdAt': 0,
              },
            ],
            'activeIntervalTaskId': 't1',
            'activeIntervalStartMs': 1000,
            'snapshotRevision': 1,
          }),
        },
        initialTime: DateTime.fromMillisecondsSinceEpoch(600000, isUtc: true),
      );

      final timer = env.container.read(timerProvider);
      final tasks = env.container.read(tasksProvider);

      expect(timer.running, isFalse);
      expect(timer.remainingSeconds, 1200);
      expect(tasks.tasks.single.focusedMs, 30000);
      expect(tasks.hasActiveInterval, isFalse);

      await _flushMicrotasks();
      expect(env.backend.readAggregate()?.timer.isRunning, isFalse);
      expect(env.taskRepo.saveCount, 0);
      expect(env.timerRepo.saveCount, 0);
      expect(env.checkpointRepo.saveCount, 0);
    });

    test('empty-queue Pomodoro advances aggregate checkpoint every 30s and survives cold start conservatively', () async {
      final env = await _createEnv();
      final timer = env.container.read(timerProvider.notifier);

      timer.start();
      await _flushMicrotasks();
      final startMs = env.clock.nowMs();
      expect(env.backend.readAggregate()?.checkpointMs, startMs);
      final countAfterStart =
          env.backend.writesTo(PersistedAppState.storageKey);

      env.clock.advance(const Duration(seconds: 20));
      timer.reconcileWithClock();
      await _flushMicrotasks();
      // Resume explicitly advances the aggregate checkpoint
      expect(env.backend.readAggregate()?.checkpointMs, startMs + 20000);
      final countAfterResume =
          env.backend.writesTo(PersistedAppState.storageKey);
      expect(countAfterResume, greaterThan(countAfterStart));
      // Ordinary backgrounding must NOT pause the timer
      expect(env.container.read(timerProvider).running, isTrue);

      // Repeated resume at same timestamp does not double-write
      timer.reconcileWithClock();
      await _flushMicrotasks();
      expect(
        env.backend.writesTo(PersistedAppState.storageKey),
        countAfterResume,
      );
      expect(env.taskRepo.saveCount, 0);
      expect(env.timerRepo.saveCount, 0);
      expect(env.checkpointRepo.saveCount, 0);

      // Simulate unexpected termination 5 minutes later with no further checkpoint
      final secondContainer = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(env.prefs),
          clockProvider.overrideWithValue(
            _FakeClock(env.clock.now().add(const Duration(minutes: 5))),
          ),
          notificationServiceProvider
              .overrideWithValue(const NoopNotificationService()),
          soundServiceProvider.overrideWithValue(const NoopSoundService()),
        ],
      );
      addTearDown(secondContainer.dispose);

      final recovered = secondContainer.read(timerProvider);
      expect(recovered.running, isFalse);
      expect(recovered.remainingSeconds, 25 * 60 - 20);
    });

    test('end-to-end 30s checkpoint keeps both timer and task conservative after process kill', () async {
      final env = await _createEnv();
      final tasks = env.container.read(tasksProvider.notifier);
      final timer = env.container.read(timerProvider.notifier);

      tasks.addTask(title: 'Deep work', targetMinutes: 25);
      final taskId = env.container.read(tasksProvider).activeTask!.id;
      await _flushMicrotasks();

      timer.start();
      await _flushMicrotasks();
      final endMs = env.container.read(timerProvider).endTimestampMs;

      // Under 30s: no checkpoint write
      final writesAtStart = env.backend.writesTo(PersistedAppState.storageKey);
      env.clock.advance(const Duration(seconds: 29));
      tasks.checkpointIfDue(maxEndMs: endMs);
      await _flushMicrotasks();
      expect(
        env.backend.writesTo(PersistedAppState.storageKey),
        writesAtStart,
      );

      // At 30s: single atomic aggregate commit to tawt-state-v2 (zero legacy writes)
      env.events.clear();
      env.clock.advance(const Duration(seconds: 1));
      tasks.checkpointIfDue(maxEndMs: endMs);
      await _flushMicrotasks();
      expect(
        env.backend.writesTo(PersistedAppState.storageKey),
        writesAtStart + 1,
      );
      expect(env.events, isEmpty);
      expect(env.taskRepo.saveCount, 0);
      expect(env.timerRepo.saveCount, 0);
      expect(env.checkpointRepo.saveCount, 0);

      // Process dies 4 minutes later without flushing: cold start recovers to 30s only
      final secondContainer = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(env.prefs),
          clockProvider.overrideWithValue(
            _FakeClock(env.clock.now().add(const Duration(minutes: 4))),
          ),
          notificationServiceProvider
              .overrideWithValue(const NoopNotificationService()),
          soundServiceProvider.overrideWithValue(const NoopSoundService()),
        ],
      );
      addTearDown(secondContainer.dispose);

      // Read tasksProvider FIRST (opposite order of previous test)
      final recoveredTasks = secondContainer.read(tasksProvider);
      final recoveredTimer = secondContainer.read(timerProvider);
      expect(
        recoveredTasks.tasks.firstWhere((t) => t.id == taskId).focusedMs,
        30000,
      );
      expect(recoveredTasks.hasActiveInterval, isFalse);
      expect(recoveredTimer.running, isFalse);
      expect(recoveredTimer.remainingSeconds, 25 * 60 - 30);
    });
  });
}
