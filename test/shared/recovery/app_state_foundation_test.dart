import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tawt/features/settings/domain/settings.dart';
import 'package:tawt/features/tasks/data/task_repository_impl.dart';
import 'package:tawt/features/tasks/domain/task.dart';
import 'package:tawt/features/timer/data/timer_repository.dart';
import 'package:tawt/features/timer/domain/timer_mode.dart';
import 'package:tawt/shared/recovery/app_state_recovery.dart';
import 'package:tawt/shared/recovery/app_state_store.dart';
import 'package:tawt/shared/recovery/persisted_app_state.dart';
import 'package:tawt/shared/recovery/recovery_checkpoint.dart';

class _FakeKeyValueBackend implements KeyValueStorageBackend {
  _FakeKeyValueBackend([Map<String, String>? initial])
      : _data = Map<String, String>.from(initial ?? const {});

  final Map<String, String> _data;
  int writeCount = 0;
  bool returnFalseOnWrite = false;
  Object? throwOnWrite;
  Completer<void>? writeGate;
  void Function(String key, String value)? onWriteAttempt;

  @override
  String? readString(String key) => _data[key];

  @override
  Future<bool> writeString(String key, String value) async {
    onWriteAttempt?.call(key, value);
    final gate = writeGate;
    if (gate != null) {
      await gate.future;
    }
    if (throwOnWrite != null) {
      throw throwOnWrite!;
    }
    if (returnFalseOnWrite) {
      return false;
    }
    writeCount++;
    _data[key] = value;
    return true;
  }

  Map<String, String> snapshot() => Map<String, String>.unmodifiable(_data);
}

Task _makeTask({
  String id = 't1',
  String title = 'Focus Task',
  int targetMinutes = 25,
  int focusedMs = 0,
  TaskStatus status = TaskStatus.active,
  int priority = 0,
  int createdAtMs = 1000,
}) {
  return Task(
    id: id,
    title: title,
    targetMinutes: targetMinutes,
    focusedMs: focusedMs,
    status: status,
    priority: priority,
    createdAtMs: createdAtMs,
  );
}

PersistedAppState _runningPomodoroState({
  int revision = 1,
  int sessionStartMs = 100000,
  int sessionEndMs = 1600000, // 25m
  int checkpointMs = 130000, // 30s elapsed
  int cycleCount = 0,
  List<Task>? tasks,
  ActiveIntervalRecord? activeInterval,
}) {
  final taskList = tasks ?? [_makeTask(id: 't1', targetMinutes: 25)];
  final remaining =
      AppStateRecoveryResolver.remainingSecondsFromMs(sessionEndMs - checkpointMs);
  return PersistedAppState(
    revision: revision,
    checkpointMs: checkpointMs,
    tasks: taskList,
    activeInterval: activeInterval ??
        (taskList.isEmpty
            ? null
            : ActiveIntervalRecord(
                taskId: taskList.first.id,
                anchorMs: sessionStartMs,
              )),
    timer: PersistedTimerRecord(
      mode: TimerMode.pomodoro,
      isRunning: true,
      cycleCount: cycleCount,
      remainingSeconds: remaining,
      sessionStartMs: sessionStartMs,
      sessionEndMs: sessionEndMs,
    ),
  );
}

void main() {
  group('PersistedAppState serialization and validation', () {
    test('round-trips valid running and paused aggregates', () {
      final running = _runningPomodoroState(
        revision: 4,
        tasks: [
          _makeTask(id: 'a', priority: 0, focusedMs: 5000),
          _makeTask(id: 'b', priority: 1, focusedMs: 0),
        ],
      );
      expect(PersistedAppState.tryFromJson(running.toJson()), running);

      final pausedZero = PersistedAppState(
        revision: 5,
        checkpointMs: null,
        tasks: [
          _makeTask(
            id: 'a',
            status: TaskStatus.completed,
            focusedMs: 1500000,
          ),
        ],
        activeInterval: null,
        timer: const PersistedTimerRecord(
          mode: TimerMode.pomodoro,
          isRunning: false,
          cycleCount: 2,
          remainingSeconds: 0,
        ),
      );
      expect(PersistedAppState.tryFromJson(pausedZero.toJson()), pausedZero);
    });

    test('rejects unsupported schemaVersion and missing required fields', () {
      final base = _runningPomodoroState().toJson();

      expect(
        PersistedAppState.tryFromJson({...base, 'schemaVersion': 1}),
        isNull,
      );
      expect(
        PersistedAppState.tryFromJson({...base, 'schemaVersion': 99}),
        isNull,
      );
      expect(
        PersistedAppState.tryFromJson({...base}..remove('revision')),
        isNull,
      );
      expect(
        PersistedAppState.tryFromJson({...base}..remove('tasks')),
        isNull,
      );
      expect(
        PersistedAppState.tryFromJson({...base}..remove('timer')),
        isNull,
      );
      expect(
        PersistedAppState.tryFromJson({...base, 'revision': -1}),
        isNull,
      );
    });

    test('rejects invalid timestamps and invalid timer states', () {
      final base = _runningPomodoroState().toJson();
      final timer = Map<String, dynamic>.from(base['timer'] as Map);

      expect(
        PersistedAppState.tryFromJson({
          ...base,
          'timer': {...timer, 'mode': 'invalid'},
        }),
        isNull,
      );
      expect(
        PersistedAppState.tryFromJson({
          ...base,
          'timer': {...timer, 'remainingSeconds': -1},
        }),
        isNull,
      );
      expect(
        PersistedAppState.tryFromJson({
          ...base,
          'timer': {...timer, 'remainingSeconds': maxPersistedRemainingSeconds + 1},
        }),
        isNull,
      );
      expect(
        PersistedAppState.tryFromJson({
          ...base,
          'timer': {...timer, 'sessionEndMs': 90000}, // < sessionStartMs
        }),
        isNull,
      );
      expect(
        PersistedAppState.tryFromJson({
          ...base,
          'timer': {...timer, 'sessionStartMs': null},
        }),
        isNull,
      );
      // Running timer missing checkpointMs
      expect(
        PersistedAppState.tryFromJson({...base, 'checkpointMs': null}),
        isNull,
      );
      // checkpointMs earlier than sessionStartMs
      expect(
        PersistedAppState.tryFromJson({...base, 'checkpointMs': 50000}),
        isNull,
      );
      // Paused state retaining running session timestamps
      expect(
        PersistedAppState.tryFromJson({
          ...base,
          'activeInterval': null,
          'timer': {...timer, 'isRunning': false},
        }),
        isNull,
      );
      // Paused state retaining activeInterval
      expect(
        PersistedAppState.tryFromJson({
          ...base,
          'timer': {
            ...timer,
            'isRunning': false,
            'sessionStartMs': null,
            'sessionEndMs': null,
          },
        }),
        isNull,
      );
    });

    test('rejects invalid activeInterval references and Break mode interval', () {
      final base = _runningPomodoroState(
        tasks: [
          _makeTask(id: 'first', priority: 0, status: TaskStatus.active),
          _makeTask(id: 'second', priority: 1, status: TaskStatus.active),
          _makeTask(id: 'done', priority: 2, status: TaskStatus.completed),
        ],
      ).toJson();
      final timer = Map<String, dynamic>.from(base['timer'] as Map);

      // Nonexistent task
      expect(
        PersistedAppState.tryFromJson({
          ...base,
          'activeInterval': {'taskId': 'ghost', 'anchorMs': 100000},
        }),
        isNull,
      );
      // Non-current (second) active task
      expect(
        PersistedAppState.tryFromJson({
          ...base,
          'activeInterval': {'taskId': 'second', 'anchorMs': 100000},
        }),
        isNull,
      );
      // Completed task
      expect(
        PersistedAppState.tryFromJson({
          ...base,
          'activeInterval': {'taskId': 'done', 'anchorMs': 100000},
        }),
        isNull,
      );
      // Partial / invalid interval
      expect(
        PersistedAppState.tryFromJson({
          ...base,
          'activeInterval': {'taskId': '', 'anchorMs': 100000},
        }),
        isNull,
      );
      expect(
        PersistedAppState.tryFromJson({
          ...base,
          'activeInterval': {'taskId': 'first', 'anchorMs': -5},
        }),
        isNull,
      );
      // anchorMs outside [sessionStartMs, checkpointMs]
      expect(
        PersistedAppState.tryFromJson({
          ...base,
          'activeInterval': {'taskId': 'first', 'anchorMs': 99999},
        }),
        isNull,
      );
      expect(
        PersistedAppState.tryFromJson({
          ...base,
          'activeInterval': {'taskId': 'first', 'anchorMs': 140000},
        }),
        isNull,
      );
      // Break mode with active interval
      expect(
        PersistedAppState.tryFromJson({
          ...base,
          'timer': {...timer, 'mode': TimerMode.shortBreak.id},
        }),
        isNull,
      );
      // Duplicate task IDs
      expect(
        PersistedAppState.tryFromJson({
          ...base,
          'tasks': [
            _makeTask(id: 'first', priority: 0).toJson(),
            _makeTask(id: 'first', priority: 1).toJson(),
          ],
        }),
        isNull,
      );
    });

    test('rejects invalid task fields consistently in tryFromJson and validate', () {
      PersistedAppState pausedWith(List<Task> tasks) {
        return PersistedAppState(
          revision: 1,
          checkpointMs: null,
          tasks: tasks,
          activeInterval: null,
          timer: const PersistedTimerRecord(
            mode: TimerMode.pomodoro,
            isRunning: false,
            cycleCount: 0,
            remainingSeconds: 1500,
          ),
        );
      }

      final invalidCases = <String, List<Task>>{
        'empty id': [_makeTask(id: '')],
        'whitespace-only id': [_makeTask(id: '   ')],
        'empty title': [_makeTask(title: '')],
        'whitespace-only title': [_makeTask(title: ' \t\n ')],
        'negative createdAtMs': [_makeTask(createdAtMs: -1)],
        'negative completedAtMs': [
          _makeTask().copyWith(completedAtMs: () => -1),
        ],
        'negative updatedAtMs': [
          _makeTask().copyWith(updatedAtMs: () => -1),
        ],
        'targetMinutes zero': [_makeTask(targetMinutes: 0)],
        'targetMinutes above max': [_makeTask(targetMinutes: 1441)],
        'negative focusedMs': [
          const Task(
            id: 't1',
            title: 'Bad focus',
            targetMinutes: 25,
            focusedMs: -10,
            status: TaskStatus.active,
            priority: 0,
            createdAtMs: 0,
          ),
        ],
        'duplicate ids': [
          _makeTask(id: 'dup', priority: 0),
          _makeTask(id: 'dup', priority: 1),
        ],
      };

      for (final entry in invalidCases.entries) {
        final state = pausedWith(entry.value);
        expect(
          PersistedAppState.validate(state),
          isNotNull,
          reason: 'validate() should reject ${entry.key}',
        );
        expect(
          PersistedAppState.tryFromJson(state.toJson()),
          isNull,
          reason: 'tryFromJson() should reject ${entry.key}',
        );
      }

      // Negative activeInterval taskId whitespace-only also rejected
      final runningBase = _runningPomodoroState().toJson();
      expect(
        PersistedAppState.tryFromJson({
          ...runningBase,
          'activeInterval': {'taskId': '   ', 'anchorMs': 100000},
        }),
        isNull,
      );
    });
  });

  group('AppStateRecoveryResolver recovery rules', () {
    const settings = Settings(
      pomodoroLength: 25,
      taskTimerMode: TaskTimerMode.timer,
      autoAdvanceTask: false,
    );

    test('valid paused aggregate preserves remaining including zero with no write', () {
      final pausedZero = PersistedAppState(
        revision: 7,
        checkpointMs: null,
        tasks: [_makeTask(id: 't1', focusedMs: 42000)],
        activeInterval: null,
        timer: const PersistedTimerRecord(
          mode: TimerMode.pomodoro,
          isRunning: false,
          cycleCount: 3,
          remainingSeconds: 0,
        ),
      );

      final resolution = AppStateRecoveryResolver.resolve(
        aggregateLoad: AppStateLoadResult(
          status: AppStateLoadStatus.found,
          state: pausedZero,
        ),
        legacyData: const LegacyPersistedData(),
        settings: settings,
      );

      expect(resolution.outcome, RecoveryOutcome.cleanPaused);
      expect(resolution.needsPersist, isFalse);
      expect(resolution.state.timer.isRunning, isFalse);
      expect(resolution.state.timer.remainingSeconds, 0);
      expect(resolution.state.timer.cycleCount, 3);
      expect(resolution.state.tasks.single.focusedMs, 42000);
    });

    test('valid running aggregate uses single cutoff when checkpoint < sessionEndMs', () {
      final state = _runningPomodoroState(
        revision: 2,
        sessionStartMs: 100000,
        sessionEndMs: 1600000, // 25m
        checkpointMs: 190000, // 90s elapsed
        tasks: [_makeTask(id: 't1', targetMinutes: 25, focusedMs: 10000)],
      );

      final resolution = AppStateRecoveryResolver.resolve(
        aggregateLoad: AppStateLoadResult(
          status: AppStateLoadStatus.found,
          state: state,
        ),
        legacyData: const LegacyPersistedData(),
        settings: settings,
      );

      expect(resolution.outcome, RecoveryOutcome.recoveredFromRunningAggregate);
      expect(resolution.effectiveCutoffMs, 190000);
      expect(resolution.needsPersist, isTrue);
      expect(resolution.state.revision, 3);
      expect(resolution.state.timer.isRunning, isFalse);
      expect(resolution.state.timer.remainingSeconds, 25 * 60 - 90);
      expect(resolution.state.timer.sessionStartMs, isNull);
      expect(resolution.state.timer.sessionEndMs, isNull);
      expect(resolution.state.activeInterval, isNull);
      expect(resolution.state.checkpointMs, isNull);
      // 10s existing + 90s recovered up to the same 190000 cutoff
      expect(resolution.state.tasks.single.focusedMs, 100000);
    });

    test('sessionEndMs earlier than checkpointMs clamps both timer and tasks and restores 00:00', () {
      final state = _runningPomodoroState(
        revision: 5,
        sessionStartMs: 0,
        sessionEndMs: 600000, // 10m Pomodoro
        checkpointMs: 900000, // 15m (past end)
        cycleCount: 1,
        tasks: [_makeTask(id: 't1', targetMinutes: 25, focusedMs: 0)],
      );

      final resolution = AppStateRecoveryResolver.resolve(
        aggregateLoad: AppStateLoadResult(
          status: AppStateLoadStatus.found,
          state: state,
        ),
        legacyData: const LegacyPersistedData(),
        settings: settings,
      );

      expect(resolution.effectiveCutoffMs, 600000);
      expect(resolution.state.timer.mode, TimerMode.pomodoro);
      expect(resolution.state.timer.cycleCount, 1);
      expect(resolution.state.timer.isRunning, isFalse);
      expect(resolution.state.timer.remainingSeconds, 0);
      expect(resolution.state.tasks.single.focusedMs, 600000);
    });

    test('sub-second positive remaining ceils to 1 second while 0 ms stays 0', () {
      expect(AppStateRecoveryResolver.remainingSecondsFromMs(0), 0);
      expect(AppStateRecoveryResolver.remainingSecondsFromMs(-250), 0);
      expect(AppStateRecoveryResolver.remainingSecondsFromMs(1), 1);
      expect(AppStateRecoveryResolver.remainingSecondsFromMs(400), 1);
      expect(AppStateRecoveryResolver.remainingSecondsFromMs(1000), 1);
      expect(AppStateRecoveryResolver.remainingSecondsFromMs(1001), 2);

      final state = _runningPomodoroState(
        sessionStartMs: 0,
        sessionEndMs: 100000,
        checkpointMs: 99600, // 400ms remaining
      );
      final resolution = AppStateRecoveryResolver.resolve(
        aggregateLoad: AppStateLoadResult(
          status: AppStateLoadStatus.found,
          state: state,
        ),
        legacyData: const LegacyPersistedData(),
        settings: settings,
      );
      expect(resolution.state.timer.remainingSeconds, 1);
    });

    test('reuses TaskTiming for Timer + Auto rollover, Timer + Manual overtime, and Stopwatch + Manual', () {
      // Timer + Auto rollover
      final autoState = _runningPomodoroState(
        sessionStartMs: 0,
        sessionEndMs: 1500000,
        checkpointMs: 240000, // 4m elapsed
        tasks: [
          _makeTask(id: 'a', targetMinutes: 1, priority: 0),
          _makeTask(id: 'b', targetMinutes: 2, priority: 1),
          _makeTask(id: 'c', targetMinutes: 5, priority: 2),
        ],
      );
      final autoRes = AppStateRecoveryResolver.resolve(
        aggregateLoad: AppStateLoadResult(
          status: AppStateLoadStatus.found,
          state: autoState,
        ),
        legacyData: const LegacyPersistedData(),
        settings: const Settings(
          taskTimerMode: TaskTimerMode.timer,
          autoAdvanceTask: true,
        ),
      );
      expect(autoRes.state.tasks[0].status, TaskStatus.completed);
      expect(autoRes.state.tasks[0].focusedMs, 60000);
      expect(autoRes.state.tasks[1].status, TaskStatus.completed);
      expect(autoRes.state.tasks[1].focusedMs, 120000);
      expect(autoRes.state.tasks[2].status, TaskStatus.active);
      expect(autoRes.state.tasks[2].focusedMs, 60000);
      expect(autoRes.newlyExpiredTaskIds, ['a', 'b']);

      // Timer + Manual overtime
      final manualState = _runningPomodoroState(
        sessionStartMs: 0,
        sessionEndMs: 1500000,
        checkpointMs: 90000, // 90s elapsed on 1m task
        tasks: [_makeTask(id: 'm', targetMinutes: 1)],
      );
      final manualRes = AppStateRecoveryResolver.resolve(
        aggregateLoad: AppStateLoadResult(
          status: AppStateLoadStatus.found,
          state: manualState,
        ),
        legacyData: const LegacyPersistedData(),
        settings: const Settings(
          taskTimerMode: TaskTimerMode.timer,
          autoAdvanceTask: false,
        ),
      );
      expect(manualRes.state.tasks.single.status, TaskStatus.active);
      expect(manualRes.state.tasks.single.focusedMs, 90000);
      expect(manualRes.newlyExpiredTaskIds, ['m']);

      // Stopwatch + Manual
      final stopwatchState = _runningPomodoroState(
        sessionStartMs: 0,
        sessionEndMs: 1500000,
        checkpointMs: 120000,
        tasks: [_makeTask(id: 's', targetMinutes: 1)],
      );
      final swRes = AppStateRecoveryResolver.resolve(
        aggregateLoad: AppStateLoadResult(
          status: AppStateLoadStatus.found,
          state: stopwatchState,
        ),
        legacyData: const LegacyPersistedData(),
        settings: const Settings(
          taskTimerMode: TaskTimerMode.stopwatch,
          autoAdvanceTask: false,
        ),
      );
      expect(swRes.state.tasks.single.status, TaskStatus.active);
      expect(swRes.state.tasks.single.focusedMs, 120000);
      expect(swRes.newlyExpiredTaskIds, isEmpty);
    });

    test('repeated recovery never double-credits focus time', () async {
      final backend = _FakeKeyValueBackend();
      final store = SharedPrefsAppStateStore(backend);
      await store.writeState(
        _runningPomodoroState(
          sessionStartMs: 0,
          sessionEndMs: 1500000,
          checkpointMs: 60000,
          tasks: [_makeTask(id: 't1', focusedMs: 5000)],
        ),
      );

      final first = await AppStateRecoveryResolver.recoverAndPersist(
        store: store,
        legacyBackend: backend,
        settings: settings,
      );
      expect(first.outcome, RecoveryOutcome.recoveredFromRunningAggregate);
      expect(first.state.tasks.single.focusedMs, 65000);

      final second = await AppStateRecoveryResolver.recoverAndPersist(
        store: store,
        legacyBackend: backend,
        settings: settings,
      );
      expect(second.outcome, RecoveryOutcome.cleanPaused);
      expect(second.needsPersist, isFalse);
      expect(second.state.tasks.single.focusedMs, 65000);
      expect(second.state.timer.remainingSeconds, 1440);
    });
  });

  group('Legacy migration and corrupt aggregate fallback', () {
    const settings = Settings(pomodoroLength: 25);

    LegacyPersistedData buildPhase1Legacy({
      int taskRev = 2,
      int timerRev = 2,
      int cpTaskRev = 2,
      int cpTimerRev = 2,
      String? taskAnchorId = 't1',
      int? taskAnchorMs = 10000,
      String? cpAnchorId = 't1',
      int? cpAnchorMs = 10000,
      int taskFocusedMs = 10000,
      int checkpointMs = 60000,
      int sessionStartMs = 0,
      int sessionEndMs = 1500000,
      bool timerRunning = true,
    }) {
      return LegacyPersistedData(
        rawTasksJson: jsonEncode({
          'tasks': [
            _makeTask(id: 't1', focusedMs: taskFocusedMs).toJson(),
          ],
          'activeIntervalTaskId': taskAnchorId,
          'activeIntervalStartMs': taskAnchorMs,
          'snapshotRevision': taskRev,
        }),
        rawTimerJson: jsonEncode({
          'mode': 'pomodoro',
          'remainingSeconds': 1440,
          'cycleCount': 1,
          'running': timerRunning,
          'startTimestampMs': timerRunning ? sessionStartMs : null,
          'endTimestampMs': timerRunning ? sessionEndMs : null,
          'snapshotRevision': timerRev,
        }),
        rawCheckpointJson: jsonEncode(
          RecoveryCheckpoint(
            revision: 3,
            checkpointMs: checkpointMs,
            timerMode: TimerMode.pomodoro,
            timerRunning: timerRunning,
            cycleCount: 1,
            remainingSecondsAtCheckpoint: 1440,
            sessionStartMs: timerRunning ? sessionStartMs : null,
            sessionEndMs: timerRunning ? sessionEndMs : null,
            activeTaskId: cpAnchorId,
            activeTaskAnchorMs: cpAnchorMs,
            taskSnapshotRevision: cpTaskRev,
            timerSnapshotRevision: cpTimerRev,
          ).toJson(),
        ),
      );
    }

    test('migrates pre-Phase-1 legacy data conservatively without inventing focus time', () async {
      final backend = _FakeKeyValueBackend({
        SharedPrefsTaskRepository.storageKey: jsonEncode({
          'tasks': [
            _makeTask(id: 'done', status: TaskStatus.completed, focusedMs: 300000)
                .toJson(),
            _makeTask(id: 'active', status: TaskStatus.active, focusedMs: 12000)
                .toJson(),
          ],
          'activeIntervalTaskId': 'active',
          'activeIntervalStartMs': 1000,
        }),
        SharedPrefsTimerRepository.storageKey: jsonEncode({
          'mode': 'shortBreak',
          'remainingSeconds': 180,
          'cycleCount': 2,
          'running': true,
          'startTimestampMs': 1000,
          'endTimestampMs': 181000,
        }),
      });
      final store = SharedPrefsAppStateStore(backend);

      final res = await AppStateRecoveryResolver.recoverAndPersist(
        store: store,
        legacyBackend: backend,
        settings: settings,
      );

      expect(res.outcome, RecoveryOutcome.migratedPrePhase1);
      expect(res.state.timer.mode, TimerMode.shortBreak);
      expect(res.state.timer.remainingSeconds, 180);
      expect(res.state.timer.cycleCount, 2);
      expect(res.state.timer.isRunning, isFalse);
      expect(res.state.activeInterval, isNull);
      expect(res.state.tasks.length, 2);
      expect(res.state.tasks[1].focusedMs, 12000);
      // Legacy keys must remain intact
      expect(backend.readString(SharedPrefsTaskRepository.storageKey), isNotNull);
      expect(backend.readString(SharedPrefsTimerRepository.storageKey), isNotNull);

      // Idempotent second run reads v2 aggregate cleanly
      final second = await AppStateRecoveryResolver.recoverAndPersist(
        store: store,
        legacyBackend: backend,
        settings: settings,
      );
      expect(second.outcome, RecoveryOutcome.cleanPaused);
      expect(second.state.tasks.length, 2);
      expect(second.state.tasks[1].focusedMs, 12000);
    });

    test('migrates valid matching Phase 1 checkpoint using shared cutoff', () {
      final legacy = buildPhase1Legacy();
      final res = AppStateRecoveryResolver.resolve(
        aggregateLoad: const AppStateLoadResult(status: AppStateLoadStatus.missing),
        legacyData: legacy,
        settings: settings,
      );

      expect(res.outcome, RecoveryOutcome.migratedFromValidPhase1Checkpoint);
      expect(res.effectiveCutoffMs, 60000);
      expect(res.state.timer.isRunning, isFalse);
      expect(res.state.timer.remainingSeconds, 1440); // 24:00
      // 10s prior + 50s from anchor 10000 to cutoff 60000
      expect(res.state.tasks.single.focusedMs, 60000);
      expect(res.state.activeInterval, isNull);
    });

    test('falls back conservatively on mismatched Phase 1 task rev, timer rev, or anchor', () {
      final taskMismatch = buildPhase1Legacy(
        taskRev: 3,
        cpTaskRev: 2,
        taskFocusedMs: 60000,
        taskAnchorMs: 60000,
        cpAnchorMs: 10000,
      );
      final taskRes = AppStateRecoveryResolver.resolve(
        aggregateLoad: const AppStateLoadResult(status: AppStateLoadStatus.missing),
        legacyData: taskMismatch,
        settings: settings,
      );
      expect(
        taskRes.outcome,
        RecoveryOutcome.migratedConservativelyFromMismatchedPhase1,
      );
      expect(taskRes.state.timer.isRunning, isFalse);
      expect(taskRes.state.activeInterval, isNull);
      expect(taskRes.state.tasks.single.focusedMs, 60000); // zero extra added

      final timerMismatch = buildPhase1Legacy(timerRev: 3, cpTimerRev: 2);
      final timerRes = AppStateRecoveryResolver.resolve(
        aggregateLoad: const AppStateLoadResult(status: AppStateLoadStatus.missing),
        legacyData: timerMismatch,
        settings: settings,
      );
      expect(
        timerRes.outcome,
        RecoveryOutcome.migratedConservativelyFromMismatchedPhase1,
      );
      expect(timerRes.state.tasks.single.focusedMs, 10000); // zero extra added

      final anchorMismatch = buildPhase1Legacy(
        taskAnchorMs: 25000,
        cpAnchorMs: 10000,
      );
      final anchorRes = AppStateRecoveryResolver.resolve(
        aggregateLoad: const AppStateLoadResult(status: AppStateLoadStatus.missing),
        legacyData: anchorMismatch,
        settings: settings,
      );
      expect(
        anchorRes.outcome,
        RecoveryOutcome.migratedConservativelyFromMismatchedPhase1,
      );
      expect(anchorRes.state.tasks.single.focusedMs, 10000); // zero extra added
    });

    test('validates legacy Phase 1 timer session timestamps strictly and preserves valid paused migration', () {
      LegacyPersistedData customTimerLegacy({
        required bool timerRunning,
        required int? timerStartMs,
        required int? timerEndMs,
        int cpStartMs = 0,
        int cpEndMs = 1500000,
        String? anchorId = 't1',
        int? anchorMs = 10000,
        bool cpRunning = true,
      }) {
        return LegacyPersistedData(
          rawTasksJson: jsonEncode({
            'tasks': [_makeTask(id: 't1', focusedMs: 10000).toJson()],
            'activeIntervalTaskId': anchorId,
            'activeIntervalStartMs': anchorMs,
            'snapshotRevision': 2,
          }),
          rawTimerJson: jsonEncode({
            'mode': 'pomodoro',
            'remainingSeconds': 1440,
            'cycleCount': 1,
            'running': timerRunning,
            'startTimestampMs': timerStartMs,
            'endTimestampMs': timerEndMs,
            'snapshotRevision': 2,
          }),
          rawCheckpointJson: jsonEncode(
            RecoveryCheckpoint(
              revision: 3,
              checkpointMs: 60000,
              timerMode: TimerMode.pomodoro,
              timerRunning: cpRunning,
              cycleCount: 1,
              remainingSecondsAtCheckpoint: 1440,
              sessionStartMs: cpRunning ? cpStartMs : null,
              sessionEndMs: cpRunning ? cpEndMs : null,
              activeTaskId: cpRunning ? anchorId : null,
              activeTaskAnchorMs: cpRunning ? anchorMs : null,
              taskSnapshotRevision: 2,
              timerSnapshotRevision: 2,
            ).toJson(),
          ),
        );
      }

      // Mismatched startTimestampMs
      final startMismatch = AppStateRecoveryResolver.resolve(
        aggregateLoad: const AppStateLoadResult(status: AppStateLoadStatus.missing),
        legacyData: customTimerLegacy(
          timerRunning: true,
          timerStartMs: 5000,
          timerEndMs: 1500000,
        ),
        settings: settings,
      );
      expect(
        startMismatch.outcome,
        RecoveryOutcome.migratedConservativelyFromMismatchedPhase1,
      );
      expect(startMismatch.state.tasks.single.focusedMs, 10000);
      expect(startMismatch.state.activeInterval, isNull);
      expect(startMismatch.state.timer.isRunning, isFalse);

      // Mismatched endTimestampMs
      final endMismatch = AppStateRecoveryResolver.resolve(
        aggregateLoad: const AppStateLoadResult(status: AppStateLoadStatus.missing),
        legacyData: customTimerLegacy(
          timerRunning: true,
          timerStartMs: 0,
          timerEndMs: 1505000,
        ),
        settings: settings,
      );
      expect(
        endMismatch.outcome,
        RecoveryOutcome.migratedConservativelyFromMismatchedPhase1,
      );
      expect(endMismatch.state.tasks.single.focusedMs, 10000);
      expect(endMismatch.state.activeInterval, isNull);

      // Missing startTimestampMs
      final missingStart = AppStateRecoveryResolver.resolve(
        aggregateLoad: const AppStateLoadResult(status: AppStateLoadStatus.missing),
        legacyData: customTimerLegacy(
          timerRunning: true,
          timerStartMs: null,
          timerEndMs: 1500000,
        ),
        settings: settings,
      );
      expect(
        missingStart.outcome,
        RecoveryOutcome.migratedConservativelyFromMismatchedPhase1,
      );
      expect(missingStart.state.tasks.single.focusedMs, 10000);
      expect(missingStart.state.activeInterval, isNull);

      // Missing endTimestampMs
      final missingEnd = AppStateRecoveryResolver.resolve(
        aggregateLoad: const AppStateLoadResult(status: AppStateLoadStatus.missing),
        legacyData: customTimerLegacy(
          timerRunning: true,
          timerStartMs: 0,
          timerEndMs: null,
        ),
        settings: settings,
      );
      expect(
        missingEnd.outcome,
        RecoveryOutcome.migratedConservativelyFromMismatchedPhase1,
      );
      expect(missingEnd.state.tasks.single.focusedMs, 10000);
      expect(missingEnd.state.activeInterval, isNull);

      // Invalid timestamp ordering (endTimestampMs < startTimestampMs)
      final invertedOrder = AppStateRecoveryResolver.resolve(
        aggregateLoad: const AppStateLoadResult(status: AppStateLoadStatus.missing),
        legacyData: customTimerLegacy(
          timerRunning: true,
          timerStartMs: 100000,
          timerEndMs: 90000,
        ),
        settings: settings,
      );
      expect(
        invertedOrder.outcome,
        RecoveryOutcome.migratedConservativelyFromMismatchedPhase1,
      );
      expect(invertedOrder.state.tasks.single.focusedMs, 10000);
      expect(invertedOrder.state.activeInterval, isNull);

      // Running checkpoint with paused timer snapshot
      final runningDisagreement = AppStateRecoveryResolver.resolve(
        aggregateLoad: const AppStateLoadResult(status: AppStateLoadStatus.missing),
        legacyData: customTimerLegacy(
          timerRunning: false,
          timerStartMs: 0,
          timerEndMs: 1500000,
        ),
        settings: settings,
      );
      expect(
        runningDisagreement.outcome,
        RecoveryOutcome.migratedConservativelyFromMismatchedPhase1,
      );
      expect(runningDisagreement.state.tasks.single.focusedMs, 10000);
      expect(runningDisagreement.state.activeInterval, isNull);

      // Valid paused legacy snapshot with no running session timestamps must succeed
      final validPaused = AppStateRecoveryResolver.resolve(
        aggregateLoad: const AppStateLoadResult(status: AppStateLoadStatus.missing),
        legacyData: customTimerLegacy(
          timerRunning: false,
          timerStartMs: null,
          timerEndMs: null,
          anchorId: null,
          anchorMs: null,
          cpRunning: false,
        ),
        settings: settings,
      );
      expect(
        validPaused.outcome,
        RecoveryOutcome.migratedFromValidPhase1Checkpoint,
      );
      expect(validPaused.state.timer.isRunning, isFalse);
      expect(validPaused.state.timer.remainingSeconds, 1440);
      expect(validPaused.state.tasks.single.focusedMs, 10000);
      expect(validPaused.state.activeInterval, isNull);
    });

    test('missing legacy records initializes empty paused state', () {
      final res = AppStateRecoveryResolver.resolve(
        aggregateLoad: const AppStateLoadResult(status: AppStateLoadStatus.missing),
        legacyData: const LegacyPersistedData(),
        settings: settings,
      );
      expect(res.outcome, RecoveryOutcome.initializedEmpty);
      expect(res.needsPersist, isFalse);
      expect(res.state.tasks, isEmpty);
      expect(res.state.timer.isRunning, isFalse);
      expect(res.state.timer.remainingSeconds, 25 * 60);
    });

    test('corrupt aggregate rescues valid legacy tasks and handles invalid legacy tasks safely', () {
      final withValidLegacy = AppStateRecoveryResolver.resolve(
        aggregateLoad: const AppStateLoadResult(
          status: AppStateLoadStatus.corrupt,
          rawPayload: '{corrupt',
        ),
        legacyData: LegacyPersistedData(
          rawTasksJson: jsonEncode({
            'tasks': [_makeTask(id: 'keep', focusedMs: 45000).toJson()],
          }),
          rawTimerJson: jsonEncode({
            'mode': 'pomodoro',
            'remainingSeconds': 900,
            'cycleCount': 1,
            'running': true,
          }),
        ),
        settings: settings,
      );
      expect(
        withValidLegacy.outcome,
        RecoveryOutcome.recoveredFromCorruptAggregateWithLegacyTasks,
      );
      expect(withValidLegacy.state.tasks.single.id, 'keep');
      expect(withValidLegacy.state.tasks.single.focusedMs, 45000);
      expect(withValidLegacy.state.timer.isRunning, isFalse);
      expect(withValidLegacy.state.timer.remainingSeconds, 900);
      expect(withValidLegacy.state.activeInterval, isNull);

      final withInvalidLegacy = AppStateRecoveryResolver.resolve(
        aggregateLoad: const AppStateLoadResult(
          status: AppStateLoadStatus.corrupt,
          rawPayload: '{corrupt',
        ),
        legacyData: const LegacyPersistedData(
          rawTasksJson: '{bad json',
          rawTimerJson: '{bad json',
        ),
        settings: settings,
      );
      expect(
        withInvalidLegacy.outcome,
        RecoveryOutcome.recoveredFromCorruptAggregateClean,
      );
      expect(withInvalidLegacy.state.tasks, isEmpty);
      expect(withInvalidLegacy.state.timer.isRunning, isFalse);
      expect(withInvalidLegacy.state.timer.remainingSeconds, 25 * 60);
    });
  });

  group('SharedPrefsAppStateStore concurrency and failure semantics', () {
    test('serializes concurrent task and timer read-modify-write updates with no lost updates', () async {
      final backend = _FakeKeyValueBackend();
      final store = SharedPrefsAppStateStore(backend);
      await store.writeState(
        PersistedAppState(
          revision: 10,
          checkpointMs: null,
          tasks: [_makeTask(id: 't1', title: 'Initial')],
          timer: const PersistedTimerRecord(
            mode: TimerMode.pomodoro,
            isRunning: false,
            cycleCount: 0,
            remainingSeconds: 1500,
          ),
        ),
      );

      final gate = Completer<void>();
      backend.writeGate = gate;

      // Task update starts first while write is blocked.
      final taskFuture = store.update((current) {
        return current.copyWith(
          tasks: [
            ...current.tasks,
            _makeTask(id: 't2', title: 'Added concurrently', priority: 1),
          ],
        );
      });

      // Timer update issued concurrently must wait and see rev 11 (including t2).
      final timerFuture = store.update((current) {
        return current.copyWith(
          timer: current.timer.copyWith(
            remainingSeconds: 1200,
            cycleCount: 1,
          ),
        );
      });

      backend.writeGate = null;
      gate.complete();

      final results = await Future.wait([taskFuture, timerFuture]);
      expect(results[0].revision, 11);
      expect(results[1].revision, 12);

      final persisted = store.load().state!;
      expect(persisted.revision, 12);
      expect(persisted.tasks.map((t) => t.id).toList(), ['t1', 't2']);
      expect(persisted.timer.remainingSeconds, 1200);
      expect(persisted.timer.cycleCount, 1);

      // Opposite order: timer update first, task update second
      final fTimer = store.update((current) {
        return current.copyWith(
          timer: current.timer.copyWith(remainingSeconds: 900),
        );
      });
      final fTask = store.update((current) {
        return current.copyWith(
          tasks: [
            ...current.tasks,
            _makeTask(id: 't3', title: 'Third', priority: 2),
          ],
        );
      });
      final opposite = await Future.wait([fTimer, fTask]);
      expect(opposite[0].revision, 13);
      expect(opposite[1].revision, 14);
      final finalState = store.load().state!;
      expect(finalState.timer.remainingSeconds, 900);
      expect(finalState.tasks.map((t) => t.id).toList(), ['t1', 't2', 't3']);
    });

    test('failed write throws, leaves previous state intact, and does not wedge future updates', () async {
      final backend = _FakeKeyValueBackend();
      final store = SharedPrefsAppStateStore(backend);
      await store.writeState(PersistedAppState.initial(pomodoroMinutes: 25));
      final before = store.load().state!;

      backend.throwOnWrite = StateError('Disk full');
      await expectLater(
        store.update((current) {
          return current.copyWith(
            timer: current.timer.copyWith(remainingSeconds: 600),
          );
        }),
        throwsStateError,
      );
      expect(store.load().state, before);

      // Backend returning false must also fail loudly
      backend.throwOnWrite = null;
      backend.returnFalseOnWrite = true;
      await expectLater(
        store.update((current) {
          return current.copyWith(
            timer: current.timer.copyWith(remainingSeconds: 600),
          );
        }),
        throwsStateError,
      );
      expect(store.load().state, before);

      // Subsequent write succeeds cleanly with monotonic revision
      backend.returnFalseOnWrite = false;
      final recovered = await store.update((current) {
        return current.copyWith(
          timer: current.timer.copyWith(remainingSeconds: 1200),
        );
      });
      expect(recovered.revision, before.revision + 1);
      expect(store.load().state?.timer.remainingSeconds, 1200);
    });

    test('recovery write failure does not falsely report successful recovery', () async {
      final backend = _FakeKeyValueBackend();
      final store = SharedPrefsAppStateStore(backend);
      await store.writeState(
        _runningPomodoroState(
          sessionStartMs: 0,
          sessionEndMs: 1500000,
          checkpointMs: 30000,
        ),
      );

      backend.throwOnWrite = StateError('Simulated write failure during recovery');
      await expectLater(
        AppStateRecoveryResolver.recoverAndPersist(
          store: store,
          legacyBackend: backend,
          settings: const Settings(),
        ),
        throwsStateError,
      );

      // Original running aggregate remains untouched and retries cleanly on next launch
      backend.throwOnWrite = null;
      final retry = await AppStateRecoveryResolver.recoverAndPersist(
        store: store,
        legacyBackend: backend,
        settings: const Settings(),
      );
      expect(retry.outcome, RecoveryOutcome.recoveredFromRunningAggregate);
      expect(retry.needsPersist, isFalse);
      expect(retry.state.timer.isRunning, isFalse);
      expect(retry.state.timer.remainingSeconds, 1470);
      expect(retry.state.tasks.single.focusedMs, 30000);
    });
  });
}
