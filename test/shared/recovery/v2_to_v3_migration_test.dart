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

class _FakeKeyValueBackend implements KeyValueStorageBackend {
  _FakeKeyValueBackend([Map<String, String>? initial])
      : _data = Map<String, String>.from(initial ?? const {});

  final Map<String, String> _data;
  final Map<String, int> writeCounts = <String, int>{};
  Completer<void>? writeGate;

  int writesTo(String key) => writeCounts[key] ?? 0;

  @override
  String? readString(String key) => _data[key];

  @override
  Future<bool> writeString(String key, String value) async {
    final gate = writeGate;
    if (gate != null) {
      await gate.future;
    }
    writeCounts[key] = writesTo(key) + 1;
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

Map<String, dynamic> _v2PausedJson({
  int revision = 3,
  List<Task>? tasks,
  TimerMode mode = TimerMode.pomodoro,
  int cycleCount = 1,
  int remainingSeconds = 900,
}) {
  final taskList = tasks ?? [_makeTask(id: 't1', focusedMs: 60000)];
  return <String, dynamic>{
    'schemaVersion': PersistedAppState.v2SchemaVersion,
    'revision': revision,
    'checkpointMs': null,
    'tasks': taskList.map((t) => t.toJson()).toList(growable: false),
    'activeInterval': null,
    'timer': <String, dynamic>{
      'mode': mode.id,
      'isRunning': false,
      'cycleCount': cycleCount,
      'remainingSeconds': remainingSeconds,
      'sessionStartMs': null,
      'sessionEndMs': null,
    },
  };
}

Map<String, dynamic> _v2RunningJson({
  int revision = 5,
  int sessionStartMs = 100000,
  int sessionEndMs = 1600000,
  int checkpointMs = 130000,
  int cycleCount = 2,
  List<Task>? tasks,
}) {
  final taskList = tasks ?? [_makeTask(id: 't1', focusedMs: 15000)];
  final remaining =
      AppStateRecoveryResolver.remainingSecondsFromMs(sessionEndMs - checkpointMs);
  return <String, dynamic>{
    'schemaVersion': PersistedAppState.v2SchemaVersion,
    'revision': revision,
    'checkpointMs': checkpointMs,
    'tasks': taskList.map((t) => t.toJson()).toList(growable: false),
    'activeInterval': <String, dynamic>{
      'taskId': taskList.first.id,
      'anchorMs': sessionStartMs,
    },
    'timer': <String, dynamic>{
      'mode': TimerMode.pomodoro.id,
      'isRunning': true,
      'cycleCount': cycleCount,
      'remainingSeconds': remaining,
      'sessionStartMs': sessionStartMs,
      'sessionEndMs': sessionEndMs,
    },
  };
}

PersistedAppState _v3RunningState({
  int revision = 4,
  int sessionStartMs = 100000,
  int sessionEndMs = 1600000,
  int checkpointMs = 145000,
  int cycleCount = 1,
  int activePlanGeneration = 3,
  int cancelledThroughPlanGeneration = 2,
  int lastTaskEventSeq = 10,
  int lastTimerEventSeq = 8,
  List<Task>? tasks,
}) {
  final taskList = tasks ?? [_makeTask(id: 't1', focusedMs: 5000)];
  final remaining =
      AppStateRecoveryResolver.remainingSecondsFromMs(sessionEndMs - checkpointMs);
  return PersistedAppState(
    revision: revision,
    checkpointMs: checkpointMs,
    tasks: taskList,
    activeInterval: ActiveIntervalRecord(
      taskId: taskList.first.id,
      anchorMs: sessionStartMs,
    ),
    timer: PersistedTimerRecord(
      mode: TimerMode.pomodoro,
      isRunning: true,
      cycleCount: cycleCount,
      remainingSeconds: remaining,
      sessionStartMs: sessionStartMs,
      sessionEndMs: sessionEndMs,
    ),
    activePlanGeneration: activePlanGeneration,
    cancelledThroughPlanGeneration: cancelledThroughPlanGeneration,
    lastTaskEventSeq: lastTaskEventSeq,
    lastTimerEventSeq: lastTimerEventSeq,
  );
}

void main() {
  const settings = Settings(
    pomodoroLength: 25,
    taskTimerMode: TaskTimerMode.timer,
    autoAdvanceTask: false,
  );

  group('PersistedAppState v3 schema, defaults, and strict validation', () {
    test('uses tawt-state-v3 key and schemaVersion 3 with exact v3 keys', () {
      expect(PersistedAppState.currentSchemaVersion, 3);
      expect(PersistedAppState.storageKey, 'tawt-state-v3');
      expect(PersistedAppState.v2SchemaVersion, 2);
      expect(PersistedAppState.v2StorageKey, 'tawt-state-v2');

      final initial = PersistedAppState.initial(pomodoroMinutes: 25);
      final json = initial.toJson();

      expect(json.keys.toSet(), <String>{
        'schemaVersion',
        'revision',
        'checkpointMs',
        'tasks',
        'activeInterval',
        'timer',
        'activePlanGeneration',
        'cancelledThroughPlanGeneration',
        'lastTaskEventSeq',
        'lastTimerEventSeq',
      });
      expect(json.containsKey('activeSegmentIndex'), isFalse);
      expect(initial.schemaVersion, 3);
      expect(initial.activePlanGeneration, -1);
      expect(initial.cancelledThroughPlanGeneration, -1);
      expect(initial.lastTaskEventSeq, 0);
      expect(initial.lastTimerEventSeq, 0);
      expect(initial.ackableEventSeq, 0);
      expect(initial.highestKnownPlanGeneration, -1);
    });

    test('round-trips v3 aggregate with all four background fields', () {
      final running = _v3RunningState(
        activePlanGeneration: 5,
        cancelledThroughPlanGeneration: 4,
        lastTaskEventSeq: 12,
        lastTimerEventSeq: 9,
      );
      expect(running.ackableEventSeq, 9);
      expect(running.highestKnownPlanGeneration, 5);

      final decoded = PersistedAppState.tryFromJson(jsonDecode(jsonEncode(running.toJson())));
      expect(decoded, running);
      expect(decoded!.activePlanGeneration, 5);
      expect(decoded.cancelledThroughPlanGeneration, 4);
      expect(decoded.lastTaskEventSeq, 12);
      expect(decoded.lastTimerEventSeq, 9);

      final pausedAllCancelled = running.copyWith(
        checkpointMs: () => null,
        activeInterval: () => null,
        timer: const PersistedTimerRecord(
          mode: TimerMode.pomodoro,
          isRunning: false,
          cycleCount: 1,
          remainingSeconds: 0,
        ),
        activePlanGeneration: -1,
        cancelledThroughPlanGeneration: 5,
        lastTaskEventSeq: 15,
        lastTimerEventSeq: 15,
      );
      expect(pausedAllCancelled.ackableEventSeq, 15);
      expect(pausedAllCancelled.highestKnownPlanGeneration, 5);
      expect(
        PersistedAppState.tryFromJson(pausedAllCancelled.toJson()),
        pausedAllCancelled,
      );
    });

    test('rejects v2 payload under v3 parser, missing/wrong-typed/negative fields, and invalid generation pairs', () {
      expect(PersistedAppState.tryFromJson(_v2PausedJson()), isNull);

      final base = _v3RunningState().toJson();

      final invalidPayloads = <String, Map<String, dynamic>>{
        'missing activePlanGeneration': {...base}..remove('activePlanGeneration'),
        'missing cancelledThroughPlanGeneration': {...base}
          ..remove('cancelledThroughPlanGeneration'),
        'missing lastTaskEventSeq': {...base}..remove('lastTaskEventSeq'),
        'missing lastTimerEventSeq': {...base}..remove('lastTimerEventSeq'),
        'null activePlanGeneration': {...base, 'activePlanGeneration': null},
        'null cancelledThroughPlanGeneration': {
          ...base,
          'cancelledThroughPlanGeneration': null,
        },
        'null lastTaskEventSeq': {...base, 'lastTaskEventSeq': null},
        'null lastTimerEventSeq': {...base, 'lastTimerEventSeq': null},
        'string activePlanGeneration': {...base, 'activePlanGeneration': '3'},
        'double lastTaskEventSeq': {...base, 'lastTaskEventSeq': 10.0},
        'bool lastTimerEventSeq': {...base, 'lastTimerEventSeq': false},
        'activePlanGeneration < -1': {...base, 'activePlanGeneration': -2},
        'cancelledThroughPlanGeneration < -1': {
          ...base,
          'cancelledThroughPlanGeneration': -2,
        },
        'negative lastTaskEventSeq': {...base, 'lastTaskEventSeq': -1},
        'negative lastTimerEventSeq': {...base, 'lastTimerEventSeq': -1},
        'active == cancelled': {
          ...base,
          'activePlanGeneration': 4,
          'cancelledThroughPlanGeneration': 4,
        },
        'active < cancelled': {
          ...base,
          'activePlanGeneration': 3,
          'cancelledThroughPlanGeneration': 5,
        },
      };

      for (final entry in invalidPayloads.entries) {
        expect(
          PersistedAppState.tryFromJson(entry.value),
          isNull,
          reason: 'tryFromJson should reject ${entry.key}',
        );
      }

      // Direct validate() also rejects invalid generation/watermark values
      final invalidStates = <String, PersistedAppState>{
        'activePlanGeneration < -1': _v3RunningState(activePlanGeneration: -2),
        'cancelledThroughPlanGeneration < -1':
            _v3RunningState(cancelledThroughPlanGeneration: -2),
        'active == cancelled': _v3RunningState(
          activePlanGeneration: 3,
          cancelledThroughPlanGeneration: 3,
        ),
        'active < cancelled': _v3RunningState(
          activePlanGeneration: 2,
          cancelledThroughPlanGeneration: 4,
        ),
        'negative lastTaskEventSeq': _v3RunningState(lastTaskEventSeq: -1),
        'negative lastTimerEventSeq': _v3RunningState(lastTimerEventSeq: -1),
      };

      for (final entry in invalidStates.entries) {
        expect(
          PersistedAppState.validate(entry.value),
          isNotNull,
          reason: 'validate should reject ${entry.key}',
        );
      }
    });
  });

  group('v2-to-v3 migration and read-only preservation', () {
    test('migrates valid paused v2 aggregate to v3 with safe defaults and leaves v2 untouched', () async {
      final rawV2 = jsonEncode(_v2PausedJson(
        revision: 7,
        cycleCount: 2,
        remainingSeconds: 600,
        tasks: [_makeTask(id: 'alpha', focusedMs: 120000)],
      ));
      final backend = _FakeKeyValueBackend(<String, String>{
        PersistedAppState.v2StorageKey: rawV2,
      });
      final store = SharedPrefsAppStateStore(backend);

      final first = await AppStateRecoveryResolver.recoverAndPersist(
        store: store,
        legacyBackend: backend,
        settings: settings,
      );

      expect(first.outcome, RecoveryOutcome.migratedFromV2Aggregate);
      expect(first.needsPersist, isFalse);
      expect(first.state.schemaVersion, 3);
      expect(first.state.revision, 8);
      expect(first.state.tasks.single.id, 'alpha');
      expect(first.state.tasks.single.focusedMs, 120000);
      expect(first.state.timer.isRunning, isFalse);
      expect(first.state.timer.cycleCount, 2);
      expect(first.state.timer.remainingSeconds, 600);
      expect(first.state.activePlanGeneration, -1);
      expect(first.state.cancelledThroughPlanGeneration, -1);
      expect(first.state.lastTaskEventSeq, 0);
      expect(first.state.lastTimerEventSeq, 0);

      // v2 key is completely untouched (zero writes, identical payload).
      expect(backend.writesTo(PersistedAppState.v2StorageKey), 0);
      expect(backend.readString(PersistedAppState.v2StorageKey), rawV2);
      expect(backend.writesTo(PersistedAppState.storageKey), 1);

      // Second cold start is idempotent and performs zero writes.
      final second = await AppStateRecoveryResolver.recoverAndPersist(
        store: store,
        legacyBackend: backend,
        settings: settings,
      );
      expect(second.outcome, RecoveryOutcome.cleanPaused);
      expect(second.state, first.state);
      expect(backend.writesTo(PersistedAppState.storageKey), 1);
      expect(backend.writesTo(PersistedAppState.v2StorageKey), 0);
    });

    test('migrates valid running v2 aggregate conservatively paused at min(checkpointMs, sessionEndMs)', () async {
      final rawV2 = jsonEncode(_v2RunningJson(
        revision: 4,
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 130000,
        cycleCount: 3,
        tasks: [_makeTask(id: 'work', focusedMs: 10000)],
      ));
      final backend = _FakeKeyValueBackend(<String, String>{
        PersistedAppState.v2StorageKey: rawV2,
      });
      final store = SharedPrefsAppStateStore(backend);

      final migrated = await AppStateRecoveryResolver.recoverAndPersist(
        store: store,
        legacyBackend: backend,
        settings: settings,
      );

      expect(migrated.outcome, RecoveryOutcome.migratedFromV2Aggregate);
      expect(migrated.effectiveCutoffMs, 130000);
      expect(migrated.state.schemaVersion, 3);
      expect(migrated.state.revision, 5);
      expect(migrated.state.timer.isRunning, isFalse);
      expect(migrated.state.timer.cycleCount, 3);
      expect(migrated.state.timer.remainingSeconds, 1470);
      expect(migrated.state.tasks.single.focusedMs, 40000); // 10s + 30s
      expect(migrated.state.activeInterval, isNull);
      expect(migrated.state.checkpointMs, isNull);
      expect(migrated.state.activePlanGeneration, -1);
      expect(migrated.state.cancelledThroughPlanGeneration, -1);
      expect(migrated.state.lastTaskEventSeq, 0);
      expect(migrated.state.lastTimerEventSeq, 0);

      expect(backend.writesTo(PersistedAppState.v2StorageKey), 0);
      expect(backend.readString(PersistedAppState.v2StorageKey), rawV2);
    });

    test('handles malformed/invalid v2 safely without modifying v2 key', () async {
      const malformedV2 = '{not valid json';
      final backendOnlyBadV2 = _FakeKeyValueBackend(<String, String>{
        PersistedAppState.v2StorageKey: malformedV2,
      });
      final storeOnlyBadV2 = SharedPrefsAppStateStore(backendOnlyBadV2);

      final res = await AppStateRecoveryResolver.recoverAndPersist(
        store: storeOnlyBadV2,
        legacyBackend: backendOnlyBadV2,
        settings: settings,
      );
      expect(res.outcome, RecoveryOutcome.migratedPrePhase1);
      expect(res.state.schemaVersion, 3);
      expect(res.state.tasks, isEmpty);
      expect(res.state.timer.isRunning, isFalse);
      expect(res.state.timer.remainingSeconds, 25 * 60);
      expect(res.state.activePlanGeneration, -1);
      expect(res.state.cancelledThroughPlanGeneration, -1);
      expect(res.state.lastTaskEventSeq, 0);
      expect(res.state.lastTimerEventSeq, 0);
      expect(backendOnlyBadV2.writesTo(PersistedAppState.v2StorageKey), 0);
      expect(backendOnlyBadV2.readString(PersistedAppState.v2StorageKey), malformedV2);

      // Invalid v2 alongside valid Phase 0 legacy data falls back conservatively.
      final backendWithLegacy = _FakeKeyValueBackend(<String, String>{
        PersistedAppState.v2StorageKey: jsonEncode({'schemaVersion': 2, 'bad': true}),
        SharedPrefsTaskRepository.storageKey: jsonEncode({
          'tasks': [_makeTask(id: 'rescued', focusedMs: 5000).toJson()],
        }),
        SharedPrefsTimerRepository.storageKey: jsonEncode({
          'mode': 'pomodoro',
          'remainingSeconds': 720,
          'cycleCount': 1,
          'running': true,
        }),
      });
      final storeWithLegacy = SharedPrefsAppStateStore(backendWithLegacy);
      final fallback = await AppStateRecoveryResolver.recoverAndPersist(
        store: storeWithLegacy,
        legacyBackend: backendWithLegacy,
        settings: settings,
      );
      expect(fallback.outcome, RecoveryOutcome.migratedPrePhase1);
      expect(fallback.state.tasks.single.id, 'rescued');
      expect(fallback.state.timer.isRunning, isFalse);
      expect(fallback.state.timer.remainingSeconds, 720);
      expect(backendWithLegacy.writesTo(PersistedAppState.v2StorageKey), 0);
    });

    test('corrupt v3 falls back conservatively to valid read-only v2 when available', () async {
      final rawV2 = jsonEncode(_v2PausedJson(
        revision: 6,
        cycleCount: 1,
        remainingSeconds: 800,
        tasks: [_makeTask(id: 'safe-v2', focusedMs: 30000)],
      ));
      final backend = _FakeKeyValueBackend(<String, String>{
        PersistedAppState.storageKey: '{corrupt-v3',
        PersistedAppState.v2StorageKey: rawV2,
      });
      final store = SharedPrefsAppStateStore(backend);

      final res = await AppStateRecoveryResolver.recoverAndPersist(
        store: store,
        legacyBackend: backend,
        settings: settings,
      );
      expect(
        res.outcome,
        RecoveryOutcome.recoveredFromCorruptAggregateWithV2Fallback,
      );
      expect(res.state.schemaVersion, 3);
      expect(res.state.revision, 7);
      expect(res.state.tasks.single.id, 'safe-v2');
      expect(res.state.tasks.single.focusedMs, 30000);
      expect(res.state.timer.isRunning, isFalse);
      expect(res.state.timer.remainingSeconds, 800);
      expect(res.state.activePlanGeneration, -1);
      expect(res.state.cancelledThroughPlanGeneration, -1);
      expect(res.state.lastTaskEventSeq, 0);
      expect(res.state.lastTimerEventSeq, 0);
      expect(backend.writesTo(PersistedAppState.v2StorageKey), 0);
      expect(backend.readString(PersistedAppState.v2StorageKey), rawV2);
    });
  });

  group('Conservative pause and store monotonicity invariants', () {
    test('conservative pause preserves all four v3 fields and shares min(checkpointMs, sessionEndMs)', () async {
      final running = _v3RunningState(
        revision: 12,
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 190000, // 90s elapsed
        activePlanGeneration: 7,
        cancelledThroughPlanGeneration: 6,
        lastTaskEventSeq: 11,
        lastTimerEventSeq: 9,
        tasks: [_makeTask(id: 'focus', focusedMs: 20000)],
      );

      final paused = AppStateRecoveryResolver.conservativePauseFromAggregate(
        aggregate: running,
        settings: settings,
      );
      expect(paused.effectiveCutoffMs, 190000);
      expect(paused.state.schemaVersion, 3);
      expect(paused.state.revision, 13);
      expect(paused.state.timer.isRunning, isFalse);
      expect(paused.state.timer.remainingSeconds, 1410);
      expect(paused.state.tasks.single.focusedMs, 110000); // 20s + 90s
      expect(paused.state.activeInterval, isNull);
      expect(paused.state.checkpointMs, isNull);
      expect(paused.state.activePlanGeneration, 7);
      expect(paused.state.cancelledThroughPlanGeneration, 6);
      expect(paused.state.lastTaskEventSeq, 11);
      expect(paused.state.lastTimerEventSeq, 9);

      // Expired session where checkpointMs > sessionEndMs caps both domains at sessionEndMs
      final expired = running.copyWith(
        checkpointMs: () => 1800000, // 200s past endMs
      );
      final pausedExpired =
          AppStateRecoveryResolver.conservativePauseFromAggregate(
        aggregate: expired,
        settings: settings,
      );
      expect(pausedExpired.effectiveCutoffMs, 1600000);
      expect(pausedExpired.state.timer.remainingSeconds, 0);
      expect(pausedExpired.state.tasks.single.focusedMs, 1520000); // 20s + 1500s
      expect(pausedExpired.state.activePlanGeneration, 7);
      expect(pausedExpired.state.cancelledThroughPlanGeneration, 6);
      expect(pausedExpired.state.lastTaskEventSeq, 11);
      expect(pausedExpired.state.lastTimerEventSeq, 9);
    });

    test('store preserves FIFO serialization and rejects watermark/generation regressions', () async {
      final backend = _FakeKeyValueBackend();
      final store = SharedPrefsAppStateStore(backend);
      await store.writeState(
        _v3RunningState(
          revision: 20,
          activePlanGeneration: 5,
          cancelledThroughPlanGeneration: 4,
          lastTaskEventSeq: 10,
          lastTimerEventSeq: 8,
        ),
      );
      final baseline = store.load().state!;

      // Reject each monotonicity regression without modifying persisted state.
      final regressions = <PersistedAppState>[
        baseline.copyWith(lastTaskEventSeq: 9),
        baseline.copyWith(lastTimerEventSeq: 7),
        baseline.copyWith(cancelledThroughPlanGeneration: 3),
        baseline.copyWith(
          activePlanGeneration: -1,
          cancelledThroughPlanGeneration: 4,
        ),
      ];
      for (final regressed in regressions) {
        await expectLater(
          store.update((_) => regressed),
          throwsStateError,
        );
        expect(store.load().state, baseline);
      }

      // Closing activePlanGeneration is allowed when cancelledThrough advances to match.
      final gate = Completer<void>();
      backend.writeGate = gate;

      final f1 = store.update((current) {
        return current.copyWith(
          activePlanGeneration: -1,
          cancelledThroughPlanGeneration: 5,
          lastTimerEventSeq: 10,
        );
      });
      final f2 = store.update((current) {
        return current.copyWith(
          lastTaskEventSeq: 12,
          lastTimerEventSeq: 12,
        );
      });

      backend.writeGate = null;
      gate.complete();

      final results = await Future.wait([f1, f2]);
      expect(results[0].revision, 21);
      expect(results[1].revision, 22);

      final finalState = store.load().state!;
      expect(finalState.revision, 22);
      expect(finalState.activePlanGeneration, -1);
      expect(finalState.cancelledThroughPlanGeneration, 5);
      expect(finalState.lastTaskEventSeq, 12);
      expect(finalState.lastTimerEventSeq, 12);
    });
  });
}
