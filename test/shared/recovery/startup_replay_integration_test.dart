import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tawt/features/settings/domain/settings.dart';
import 'package:tawt/features/tasks/domain/task.dart';
import 'package:tawt/features/tasks/presentation/tasks_notifier.dart';
import 'package:tawt/features/timer/domain/timer_mode.dart';
import 'package:tawt/features/timer/presentation/timer_notifier.dart';
import 'package:tawt/shared/background/native_event_journal_client.dart';
import 'package:tawt/shared/background/native_event_record.dart';
import 'package:tawt/shared/providers/app_providers.dart';
import 'package:tawt/shared/recovery/app_state_coordinator.dart';
import 'package:tawt/shared/recovery/app_state_recovery.dart';
import 'package:tawt/shared/recovery/app_state_store.dart';
import 'package:tawt/shared/recovery/persisted_app_state.dart';
import 'package:tawt/shared/services/clock.dart';
import 'package:tawt/shared/services/notification_service.dart';
import 'package:tawt/shared/services/sound_service.dart';

class _FakeClock implements Clock {
  _FakeClock([DateTime? initial])
      : _now = initial ?? DateTime.utc(2026, 1, 1, 12, 0, 0);

  DateTime _now;

  void setMs(int ms) {
    _now = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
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
  bool returnFalseOnWrite = false;
  Object? throwOnWrite;
  void Function(String key, String value)? onWriteAttempt;

  @override
  String? readString(String key) => data[key];

  @override
  Future<bool> writeString(String key, String value) async {
    writtenKeys.add(key);
    onWriteAttempt?.call(key, value);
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

Task _makeTask({
  String id = 't1',
  String title = 'Deep Work',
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

PersistedAppState _runningPomodoro({
  int revision = 4,
  int sessionStartMs = 100000,
  int sessionEndMs = 1600000, // 25m
  int checkpointMs = 130000, // 30s elapsed
  int cycleCount = 1,
  int activePlanGeneration = 3,
  int cancelledThroughPlanGeneration = 2,
  int lastTaskEventSeq = 0,
  int lastTimerEventSeq = 0,
  List<Task>? tasks,
  bool withActiveInterval = true,
}) {
  final taskList = tasks ?? [_makeTask(id: 't1', focusedMs: 10000)];
  final remaining = AppStateRecoveryResolver.remainingSecondsFromMs(
    sessionEndMs - checkpointMs,
  );
  return PersistedAppState(
    revision: revision,
    checkpointMs: checkpointMs,
    tasks: taskList,
    activeInterval: withActiveInterval && taskList.isNotEmpty
        ? ActiveIntervalRecord(
            taskId: taskList.first.id,
            anchorMs: sessionStartMs,
          )
        : null,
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

PersistedAppState? _readAggregate(_TestBackend backend) {
  final raw = backend.data[PersistedAppState.storageKey];
  if (raw == null || raw.isEmpty) return null;
  return PersistedAppState.tryFromJson(jsonDecode(raw));
}

Map<Object?, Object?> _statusMap({
  String health = 'healthy',
  int lastAssignedEventSeq = 0,
  int lastAckedEventSeq = 0,
  int acceptedPlanGeneration = -1,
  int? pendingCount,
  String? errorCode,
  String? errorMessage,
}) {
  final isReadable = health == 'healthy' || health == 'full';
  final resolvedPending =
      pendingCount ?? (isReadable ? lastAssignedEventSeq - lastAckedEventSeq : 0);
  return <Object?, Object?>{
    'schemaVersion': 1,
    'health': health,
    'pendingCount': resolvedPending,
    'fileSizeBytes': 128,
    'maxEvents': NativeJournalConstants.maxPendingEvents,
    'maxBytes': NativeJournalConstants.maxSerializedBytes,
    'lastAssignedEventSeq': isReadable ? lastAssignedEventSeq : null,
    'lastAckedEventSeq': isReadable ? lastAckedEventSeq : null,
    'acceptedPlanGeneration': isReadable ? acceptedPlanGeneration : null,
    'errorCode': errorCode,
    'errorMessage': errorMessage,
  };
}

Map<Object?, Object?> _batchMap({
  String health = 'healthy',
  int lastAssignedEventSeq = 0,
  int lastAckedEventSeq = 0,
  List<Map<Object?, Object?>> events = const <Map<Object?, Object?>>[],
}) {
  return <Object?, Object?>{
    'schemaVersion': 1,
    'lastAssignedEventSeq': lastAssignedEventSeq,
    'lastAckedEventSeq': lastAckedEventSeq,
    'health': health,
    'events': events,
  };
}

Map<Object?, Object?> _ackMap({
  required int ackedThroughEventSeq,
  int removedCount = 0,
  int remainingCount = 0,
  String health = 'healthy',
}) {
  return <Object?, Object?>{
    'schemaVersion': 1,
    'ackedThroughEventSeq': ackedThroughEventSeq,
    'removedCount': removedCount,
    'remainingCount': remainingCount,
    'health': health,
  };
}

Map<Object?, Object?> _planEvent({
  required int eventSeq,
  required String type,
  String planId = 'plan-1',
  int planGeneration = 3,
  int segmentIndex = 0,
  String expectedMode = 'pomodoro',
  int expectedCycleCount = 1,
  int scheduledAtMs = 1600000,
  int occurredAtMs = 1600000,
}) {
  return <Object?, Object?>{
    'schemaVersion': 1,
    'eventSeq': eventSeq,
    'eventId': '$planId:$planGeneration:$segmentIndex:$type:$eventSeq',
    'type': type,
    'planId': planId,
    'planGeneration': planGeneration,
    'segmentId': '$planId:$segmentIndex',
    'segmentIndex': segmentIndex,
    'expectedMode': expectedMode,
    'expectedCycleCount': expectedCycleCount,
    'scheduledAtMs': scheduledAtMs,
    'occurredAtMs': occurredAtMs,
  };
}

Map<Object?, Object?> _interruptionEvent({
  required int eventSeq,
  String type = 'interruptedByReboot',
  required int occurredAtMs,
}) {
  return <Object?, Object?>{
    'schemaVersion': 1,
    'eventSeq': eventSeq,
    'eventId': 'int-$eventSeq',
    'type': type,
    'planId': null,
    'planGeneration': null,
    'segmentId': null,
    'segmentIndex': null,
    'expectedMode': null,
    'expectedCycleCount': null,
    'scheduledAtMs': null,
    'occurredAtMs': occurredAtMs,
  };
}

Future<void> _flushAsync([int turns = 8]) async {
  for (var i = 0; i < turns; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(NativeEventJournalClient.channelName);
  const manualSettings = Settings(
    pomodoroLength: 25,
    shortBreakLength: 10,
    longBreakLength: 30,
    longBreakInterval: 1,
    taskTimerMode: TaskTimerMode.timer,
    autoAdvanceTask: false,
  );

  late List<MethodCall> channelCalls;
  late List<int> ackedSeqs;

  void mockChannel(Future<Object?> Function(MethodCall call) handler) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) {
      channelCalls.add(call);
      if (call.method == NativeEventJournalClient.methodAcknowledgeEvents) {
        final args = call.arguments as Map<Object?, Object?>;
        ackedSeqs.add(args['throughEventSeq'] as int);
      }
      return handler(call);
    });
  }

  setUp(() {
    channelCalls = <MethodCall>[];
    ackedSeqs = <int>[];
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  group('Stage C3 startup replay integration', () {
    test('hydrateSync shows paused projection, keeps running disk snapshot intact until replay, persists then acks', () async {
      final timeline = <String>[];
      final running = _runningPomodoro(
        revision: 4,
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 130000,
        tasks: [_makeTask(id: 't1', focusedMs: 10000)],
      );
      final backend = _TestBackend({
        PersistedAppState.storageKey: jsonEncode(running.toJson()),
      })
        ..onWriteAttempt = (key, value) {
          final parsed = PersistedAppState.tryFromJson(jsonDecode(value));
          timeline.add(
            'write:$key:rev=${parsed?.revision}:focused=${parsed?.tasks.single.focusedMs}:taskSeq=${parsed?.lastTaskEventSeq}:timerSeq=${parsed?.lastTimerEventSeq}',
          );
        };

      final batchGate = Completer<void>();
      mockChannel((call) async {
        if (call.method == NativeEventJournalClient.methodGetJournalStatus) {
          return _statusMap(
            lastAssignedEventSeq: 1,
            lastAckedEventSeq: 0,
            acceptedPlanGeneration: 3,
          );
        }
        if (call.method == NativeEventJournalClient.methodGetPendingEvents) {
          await batchGate.future;
          return _batchMap(
            lastAssignedEventSeq: 1,
            lastAckedEventSeq: 0,
            events: [
              _planEvent(
                eventSeq: 1,
                type: 'boundaryReached',
                scheduledAtMs: 1600000,
              ),
            ],
          );
        }
        if (call.method == NativeEventJournalClient.methodAcknowledgeEvents) {
          final seq = (call.arguments as Map)['throughEventSeq'] as int;
          timeline.add('ack:$seq');
          return _ackMap(ackedThroughEventSeq: seq, removedCount: 1);
        }
        throw UnimplementedError(call.method);
      });

      final coordinator = AppStateCoordinator(
        store: SharedPrefsAppStateStore(backend),
        legacyBackend: backend,
        nativeEventJournalClient: NativeEventJournalClient(channel: channel),
      );
      final synced = <PersistedAppState>[];
      coordinator.addStateListener((state, {required isRollback}) {
        synced.add(state);
      });

      final syncRes = coordinator.hydrateSync(settings: manualSettings);
      // UI sees conservative paused projection immediately.
      expect(syncRes.state.timer.isRunning, isFalse);
      expect(syncRes.state.tasks.single.focusedMs, 40000); // 10s + 30s checkpoint
      expect(coordinator.prePauseRunningContext, running);

      await _flushAsync();
      // Disk still holds original unrecovered running snapshot while replay awaits native.
      expect(_readAggregate(backend)?.timer.isRunning, isTrue);
      expect(_readAggregate(backend)?.timer.sessionEndMs, 1600000);
      expect(ackedSeqs, isEmpty);

      batchGate.complete();
      final finalRes = await coordinator.hydrate(settings: manualSettings);

      expect(finalRes.state.timer.isRunning, isFalse);
      expect(finalRes.state.timer.remainingSeconds, 0);
      // Full verified segment-0 focus time credited through sessionEndMs.
      expect(finalRes.state.tasks.single.focusedMs, 1510000);
      expect(finalRes.state.lastTaskEventSeq, 1);
      expect(finalRes.state.lastTimerEventSeq, 1);
      expect(coordinator.prePauseRunningContext, isNull);
      expect(synced.single.tasks.single.focusedMs, 1510000);
      // Persist happened strictly before ack.
      expect(timeline.length, 2);
      expect(timeline[0], startsWith('write:tawt-state-v3:rev=5:focused=1510000:taskSeq=1:timerSeq=1'));
      expect(timeline[1], 'ack:1');
    });

    test('multi-segment batch pauses at segment 0, closes generation, keeps transitionExecuted diagnostic-only, and acks', () async {
      final running = _runningPomodoro(
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 130000,
        activePlanGeneration: 3,
        cancelledThroughPlanGeneration: 2,
        tasks: [_makeTask(id: 't1', focusedMs: 10000)],
      );
      final backend = _TestBackend({
        PersistedAppState.storageKey: jsonEncode(running.toJson()),
      });

      mockChannel((call) async {
        return switch (call.method) {
          NativeEventJournalClient.methodGetJournalStatus => _statusMap(
              lastAssignedEventSeq: 4,
              lastAckedEventSeq: 0,
              acceptedPlanGeneration: 3,
            ),
          NativeEventJournalClient.methodGetPendingEvents => _batchMap(
              lastAssignedEventSeq: 4,
              lastAckedEventSeq: 0,
              events: [
                _planEvent(
                  eventSeq: 1,
                  type: 'boundaryReached',
                  segmentIndex: 0,
                  expectedMode: 'pomodoro',
                  expectedCycleCount: 1,
                  scheduledAtMs: 1600000,
                ),
                _planEvent(
                  eventSeq: 2,
                  type: 'transitionExecuted',
                  segmentIndex: 1,
                  expectedMode: 'shortBreak',
                  expectedCycleCount: 1,
                  scheduledAtMs: 1600000,
                ),
                _planEvent(
                  eventSeq: 3,
                  type: 'boundaryReached',
                  segmentIndex: 1,
                  expectedMode: 'shortBreak',
                  expectedCycleCount: 1,
                  scheduledAtMs: 2200000,
                ),
                _planEvent(
                  eventSeq: 4,
                  type: 'planExhausted',
                  segmentIndex: 2,
                  expectedMode: 'longBreak',
                  expectedCycleCount: 4,
                  scheduledAtMs: 4000000,
                ),
              ],
            ),
          NativeEventJournalClient.methodAcknowledgeEvents =>
            _ackMap(ackedThroughEventSeq: 4, removedCount: 4),
          _ => throw UnimplementedError(call.method),
        };
      });

      final coordinator = AppStateCoordinator(
        store: SharedPrefsAppStateStore(backend),
        legacyBackend: backend,
        nativeEventJournalClient: NativeEventJournalClient(channel: channel),
      );
      final res = await coordinator.hydrate(settings: manualSettings);

      expect(res.state.timer.isRunning, isFalse);
      expect(res.state.timer.mode, TimerMode.pomodoro);
      expect(res.state.timer.cycleCount, 1);
      expect(res.state.timer.remainingSeconds, 0);
      expect(res.state.tasks.single.focusedMs, 1510000);
      expect(res.state.activePlanGeneration, PersistedAppState.noPlanGeneration);
      expect(res.state.cancelledThroughPlanGeneration, 3);
      expect(res.state.lastTaskEventSeq, 4);
      expect(res.state.lastTimerEventSeq, 4);
      expect(coordinator.lastDiagnosticEvents, hasLength(1));
      expect(coordinator.lastDiagnosticEvents.single.type, NativeEventType.transitionExecuted);
      expect(ackedSeqs, [4]);
    });

    test('mid-segment interruption uses original pre-pause window and clamps occurredAtMs', () async {
      final running = _runningPomodoro(
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 130000,
        tasks: [_makeTask(id: 't1', focusedMs: 5000)],
      );
      final backend = _TestBackend({
        PersistedAppState.storageKey: jsonEncode(running.toJson()),
      });

      mockChannel((call) async {
        return switch (call.method) {
          NativeEventJournalClient.methodGetJournalStatus => _statusMap(
              lastAssignedEventSeq: 1,
              lastAckedEventSeq: 0,
              acceptedPlanGeneration: 3,
            ),
          NativeEventJournalClient.methodGetPendingEvents => _batchMap(
              lastAssignedEventSeq: 1,
              lastAckedEventSeq: 0,
              events: [
                _interruptionEvent(eventSeq: 1, occurredAtMs: 700000),
              ],
            ),
          NativeEventJournalClient.methodAcknowledgeEvents =>
            _ackMap(ackedThroughEventSeq: 1, removedCount: 1),
          _ => throw UnimplementedError(call.method),
        };
      });

      final coordinator = AppStateCoordinator(
        store: SharedPrefsAppStateStore(backend),
        legacyBackend: backend,
        nativeEventJournalClient: NativeEventJournalClient(channel: channel),
      );
      final res = await coordinator.hydrate(settings: manualSettings);

      // Anchor 100000 -> interruption 700000 (+600000ms), remaining = 900s.
      expect(res.state.timer.isRunning, isFalse);
      expect(res.state.timer.remainingSeconds, 900);
      expect(res.state.tasks.single.focusedMs, 605000);
      expect(res.state.activePlanGeneration, PersistedAppState.noPlanGeneration);
      expect(res.state.cancelledThroughPlanGeneration, 3);
      expect(ackedSeqs, [1]);
    });

    test('mutation queued behind pending replay waits safely and suppresses stale replay listener notification', () async {
      final running = _runningPomodoro(
        revision: 4,
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 130000,
      );
      final backend = _TestBackend({
        PersistedAppState.storageKey: jsonEncode(running.toJson()),
      });

      final batchGate = Completer<void>();
      mockChannel((call) async {
        return switch (call.method) {
          NativeEventJournalClient.methodGetJournalStatus => _statusMap(
              lastAssignedEventSeq: 1,
              lastAckedEventSeq: 0,
              acceptedPlanGeneration: 3,
            ),
          NativeEventJournalClient.methodGetPendingEvents => () async {
              await batchGate.future;
              return _batchMap(
                lastAssignedEventSeq: 1,
                lastAckedEventSeq: 0,
                events: [
                  _planEvent(
                    eventSeq: 1,
                    type: 'boundaryReached',
                    scheduledAtMs: 1600000,
                  ),
                ],
              );
            }(),
          NativeEventJournalClient.methodAcknowledgeEvents =>
            _ackMap(ackedThroughEventSeq: 1, removedCount: 1),
          _ => throw UnimplementedError(call.method),
        };
      });

      final coordinator = AppStateCoordinator(
        store: SharedPrefsAppStateStore(backend),
        legacyBackend: backend,
        nativeEventJournalClient: NativeEventJournalClient(channel: channel),
      );
      final listenerSnapshots = <PersistedAppState>[];
      coordinator.addStateListener((state, {required isRollback}) {
        listenerSnapshots.add(state);
      });

      coordinator.hydrateSync(settings: manualSettings);
      final addTaskFuture = coordinator.commitTasksOnly(
        (current) => [...current.tasks, _makeTask(id: 't2', priority: 1)],
      );

      await _flushAsync();
      // Queued mutation has NOT touched disk yet.
      expect(_readAggregate(backend)?.timer.isRunning, isTrue);
      expect(_readAggregate(backend)?.tasks, hasLength(1));

      batchGate.complete();
      final finalTaskState = await addTaskFuture;
      await coordinator.hydrate(settings: manualSettings);

      expect(finalTaskState.tasks, hasLength(2));
      expect(finalTaskState.tasks.first.focusedMs, 1510000);
      expect(finalTaskState.lastTaskEventSeq, 1);
      expect(finalTaskState.lastTimerEventSeq, 1);
      // Only the final queued mutation notifies listeners (no paused replay flash).
      expect(listenerSnapshots, hasLength(1));
      expect(listenerSnapshots.single.tasks, hasLength(2));
      expect(ackedSeqs, [1]);
    });

    test('persist failure (return false and thrown error) leaves running aggregate untouched and never acks', () async {
      for (final mode in ['returnFalse', 'throw']) {
        channelCalls.clear();
        ackedSeqs.clear();
        final running = _runningPomodoro(revision: 4);
        final backend = _TestBackend({
          PersistedAppState.storageKey: jsonEncode(running.toJson()),
        });
        if (mode == 'returnFalse') {
          backend.returnFalseOnWrite = true;
        } else {
          backend.throwOnWrite = Exception('disk full');
        }

        mockChannel((call) async {
          return switch (call.method) {
            NativeEventJournalClient.methodGetJournalStatus => _statusMap(
                lastAssignedEventSeq: 1,
                lastAckedEventSeq: 0,
                acceptedPlanGeneration: 3,
              ),
            NativeEventJournalClient.methodGetPendingEvents => _batchMap(
                lastAssignedEventSeq: 1,
                lastAckedEventSeq: 0,
                events: [
                  _planEvent(
                    eventSeq: 1,
                    type: 'boundaryReached',
                    scheduledAtMs: 1600000,
                  ),
                ],
              ),
            NativeEventJournalClient.methodAcknowledgeEvents =>
              _ackMap(ackedThroughEventSeq: 1, removedCount: 1),
            _ => throw UnimplementedError(call.method),
          };
        });

        final coordinator = AppStateCoordinator(
          store: SharedPrefsAppStateStore(backend),
          legacyBackend: backend,
          nativeEventJournalClient: NativeEventJournalClient(channel: channel),
        );

        await expectLater(
          coordinator.hydrate(settings: manualSettings),
          mode == 'returnFalse' ? throwsStateError : throwsException,
        );
        expect(coordinator.recoveryPersistFailed, isTrue);
        expect(coordinator.lastCommittedState, isNull);
        expect(ackedSeqs, isEmpty);
        // Original running aggregate untouched on disk.
        expect(_readAggregate(backend)?.revision, 4);
        expect(_readAggregate(backend)?.timer.isRunning, isTrue);

        // Subsequent mutations fail closed.
        backend.returnFalseOnWrite = false;
        backend.throwOnWrite = null;
        await expectLater(
          coordinator.commitTasksOnly(
            (current) => [...current.tasks, _makeTask(id: 't2', priority: 1)],
          ),
          throwsStateError,
        );
        expect(_readAggregate(backend)?.revision, 4);
      }
    });

    test('degraded journal errors degrade conservatively without locking local mutations or reporting persist error', () async {
      final scenarios = <String, Future<Object?> Function(MethodCall)>{
        'channelUnavailable': (_) async => throw MissingPluginException(),
        'journalCorrupt': (_) async => throw PlatformException(
              code: 'JOURNAL_CORRUPT',
              message: 'corrupt',
            ),
        'journalIoError': (_) async => throw PlatformException(
              code: 'JOURNAL_IO_ERROR',
              message: 'io',
            ),
        'malformed': (_) async => <Object?, Object?>{'bad': true},
        'unreadableStatus': (call) async => _statusMap(
              health: 'corrupt',
              errorCode: 'JOURNAL_CORRUPT',
              errorMessage: 'bad json',
            ),
        'unreadableBatch': (call) async {
          if (call.method == NativeEventJournalClient.methodGetJournalStatus) {
            return _statusMap(lastAssignedEventSeq: 1, acceptedPlanGeneration: 3);
          }
          return _batchMap(health: 'corrupt', lastAssignedEventSeq: 1);
        },
      };

      for (final entry in scenarios.entries) {
        ackedSeqs.clear();
        final reported = <Object>[];
        final running = _runningPomodoro(
          sessionStartMs: 100000,
          sessionEndMs: 1600000,
          checkpointMs: 130000,
          tasks: [_makeTask(id: 't1', focusedMs: 10000)],
        );
        final backend = _TestBackend({
          PersistedAppState.storageKey: jsonEncode(running.toJson()),
        });
        mockChannel(entry.value);

        final coordinator = AppStateCoordinator(
          store: SharedPrefsAppStateStore(backend),
          legacyBackend: backend,
          nativeEventJournalClient: NativeEventJournalClient(channel: channel),
          onPersistError: (err, _) => reported.add(err),
        );

        final res = await coordinator.hydrate(settings: manualSettings);
        expect(coordinator.nativeJournalDegraded, isTrue, reason: entry.key);
        expect(coordinator.recoveryPersistFailed, isFalse, reason: entry.key);
        expect(reported, isEmpty, reason: entry.key);
        expect(ackedSeqs, isEmpty, reason: entry.key);
        // Conservative pause at checkpointMs 130000 (+30000ms).
        expect(res.state.timer.isRunning, isFalse, reason: entry.key);
        expect(res.state.tasks.single.focusedMs, 40000, reason: entry.key);

        // Local mutations remain usable.
        final updated = await coordinator.commitTasksOnly(
          (current) => [...current.tasks, _makeTask(id: 't2', priority: 1)],
        );
        expect(updated.tasks, hasLength(2), reason: entry.key);
      }
    });

    test('bounded timeout on hung channel call releases barrier, degrades gracefully, and swallows late errors', () async {
      for (final hangOn in ['status', 'batch']) {
        ackedSeqs.clear();
        final lateCompleter = Completer<Object?>();
        final running = _runningPomodoro(
          sessionStartMs: 100000,
          sessionEndMs: 1600000,
          checkpointMs: 130000,
          tasks: [_makeTask(id: 't1', focusedMs: 10000)],
        );
        final backend = _TestBackend({
          PersistedAppState.storageKey: jsonEncode(running.toJson()),
        });

        mockChannel((call) {
          if (hangOn == 'status' &&
              call.method == NativeEventJournalClient.methodGetJournalStatus) {
            return lateCompleter.future;
          }
          if (hangOn == 'batch' &&
              call.method == NativeEventJournalClient.methodGetPendingEvents) {
            return lateCompleter.future;
          }
          if (call.method == NativeEventJournalClient.methodGetJournalStatus) {
            return Future<Object?>.value(
              _statusMap(lastAssignedEventSeq: 1, acceptedPlanGeneration: 3),
            );
          }
          return Future<Object?>.value(
            _batchMap(
              lastAssignedEventSeq: 1,
              events: [
                _planEvent(
                  eventSeq: 1,
                  type: 'boundaryReached',
                  scheduledAtMs: 1600000,
                ),
              ],
            ),
          );
        });

        final coordinator = AppStateCoordinator(
          store: SharedPrefsAppStateStore(backend),
          legacyBackend: backend,
          nativeEventJournalClient: NativeEventJournalClient(channel: channel),
          journalCallTimeout: const Duration(milliseconds: 40),
        );

        coordinator.hydrateSync(settings: manualSettings);
        final queuedMutation = coordinator.commitTasksOnly(
          (current) => [...current.tasks, _makeTask(id: 't2', priority: 1)],
        );

        final res = await coordinator.hydrate(settings: manualSettings);
        final mutated = await queuedMutation;

        expect(coordinator.nativeJournalDegraded, isTrue, reason: hangOn);
        expect(coordinator.lastJournalError, isA<TimeoutException>(), reason: hangOn);
        expect(coordinator.recoveryPersistFailed, isFalse, reason: hangOn);
        expect(coordinator.prePauseRunningContext, isNull, reason: hangOn);
        expect(res.state.timer.isRunning, isFalse, reason: hangOn);
        expect(mutated.tasks, hasLength(2), reason: hangOn);
        expect(ackedSeqs, isEmpty, reason: hangOn);

        // Late error after timeout must not surface as unhandled zone error.
        lateCompleter.completeError(
          PlatformException(code: 'JOURNAL_IO_ERROR', message: 'late error'),
        );
        await _flushAsync();
      }
    });

    test('retries bracketed status/batch consistency check and degrades if snapshot keeps changing', () async {
      final running = _runningPomodoro(
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 130000,
        activePlanGeneration: 3,
        cancelledThroughPlanGeneration: 2,
      );
      final backend = _TestBackend({
        PersistedAppState.storageKey: jsonEncode(running.toJson()),
      });

      // Attempt 1 mismatches (statusBefore=0, batch=1, statusAfter=1); Attempt 2 matches.
      var statusCall = 0;
      mockChannel((call) async {
        if (call.method == NativeEventJournalClient.methodGetJournalStatus) {
          statusCall++;
          if (statusCall == 1) {
            return _statusMap(
              lastAssignedEventSeq: 0,
              lastAckedEventSeq: 0,
              acceptedPlanGeneration: 2,
            );
          }
          return _statusMap(
            lastAssignedEventSeq: 1,
            lastAckedEventSeq: 0,
            acceptedPlanGeneration: 3,
          );
        }
        if (call.method == NativeEventJournalClient.methodGetPendingEvents) {
          return _batchMap(
            lastAssignedEventSeq: 1,
            lastAckedEventSeq: 0,
            events: [
              _planEvent(
                eventSeq: 1,
                type: 'boundaryReached',
                scheduledAtMs: 1600000,
              ),
            ],
          );
        }
        if (call.method == NativeEventJournalClient.methodAcknowledgeEvents) {
          return _ackMap(ackedThroughEventSeq: 1, removedCount: 1);
        }
        throw UnimplementedError(call.method);
      });

      final retryCoordinator = AppStateCoordinator(
        store: SharedPrefsAppStateStore(backend),
        legacyBackend: backend,
        nativeEventJournalClient: NativeEventJournalClient(channel: channel),
        maxConsistencyAttempts: 3,
      );
      final retryRes = await retryCoordinator.hydrate(settings: manualSettings);
      expect(retryCoordinator.nativeJournalDegraded, isFalse);
      expect(retryRes.state.tasks.single.focusedMs, 1510000);
      expect(ackedSeqs, [1]);

      // Exhaustion case: statusAfter always reports a different acceptedPlanGeneration.
      ackedSeqs.clear();
      var mismatchStatusCount = 0;
      final backend2 = _TestBackend({
        PersistedAppState.storageKey: jsonEncode(running.toJson()),
      });
      mockChannel((call) async {
        if (call.method == NativeEventJournalClient.methodGetJournalStatus) {
          mismatchStatusCount++;
          return _statusMap(
            lastAssignedEventSeq: 1,
            lastAckedEventSeq: 0,
            acceptedPlanGeneration: mismatchStatusCount.isOdd ? 3 : 4,
          );
        }
        if (call.method == NativeEventJournalClient.methodGetPendingEvents) {
          return _batchMap(
            lastAssignedEventSeq: 1,
            lastAckedEventSeq: 0,
            events: [
              _planEvent(
                eventSeq: 1,
                type: 'boundaryReached',
                scheduledAtMs: 1600000,
              ),
            ],
          );
        }
        throw UnimplementedError(call.method);
      });

      final exhaustCoordinator = AppStateCoordinator(
        store: SharedPrefsAppStateStore(backend2),
        legacyBackend: backend2,
        nativeEventJournalClient: NativeEventJournalClient(channel: channel),
        maxConsistencyAttempts: 2,
      );
      final exhaustRes = await exhaustCoordinator.hydrate(settings: manualSettings);
      expect(exhaustCoordinator.nativeJournalDegraded, isTrue);
      expect(exhaustCoordinator.recoveryPersistFailed, isFalse);
      expect(exhaustRes.state.timer.isRunning, isFalse);
      // Conservative pause only — never replayed mismatched metadata.
      expect(exhaustRes.state.tasks.single.focusedMs, 40000);
      expect(exhaustRes.state.lastTaskEventSeq, 0);
      expect(ackedSeqs, isEmpty);
    });

    test('ack failure keeps committed v3 state and repeated startup retries ack idempotently', () async {
      final running = _runningPomodoro(
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 130000,
        tasks: [_makeTask(id: 't1', focusedMs: 10000)],
      );
      final backend = _TestBackend({
        PersistedAppState.storageKey: jsonEncode(running.toJson()),
      });

      var failAck = true;
      mockChannel((call) async {
        return switch (call.method) {
          NativeEventJournalClient.methodGetJournalStatus => _statusMap(
              lastAssignedEventSeq: 1,
              lastAckedEventSeq: 0,
              acceptedPlanGeneration: 3,
            ),
          NativeEventJournalClient.methodGetPendingEvents => _batchMap(
              lastAssignedEventSeq: 1,
              lastAckedEventSeq: 0,
              events: [
                _planEvent(
                  eventSeq: 1,
                  type: 'boundaryReached',
                  scheduledAtMs: 1600000,
                ),
              ],
            ),
          NativeEventJournalClient.methodAcknowledgeEvents => failAck
              ? throw PlatformException(
                  code: 'JOURNAL_IO_ERROR',
                  message: 'transient ack failure',
                )
              : _ackMap(ackedThroughEventSeq: 1, removedCount: 1),
          _ => throw UnimplementedError(call.method),
        };
      });

      final first = AppStateCoordinator(
        store: SharedPrefsAppStateStore(backend),
        legacyBackend: backend,
        nativeEventJournalClient: NativeEventJournalClient(channel: channel),
      );
      final firstRes = await first.hydrate(settings: manualSettings);
      expect(first.lastAckError, isNotNull);
      expect(firstRes.state.tasks.single.focusedMs, 1510000);
      expect(firstRes.state.lastTaskEventSeq, 1);
      expect(firstRes.state.lastTimerEventSeq, 1);

      // Repeated hydrate on same coordinator is idempotent and does not rewrite.
      final writesBeforeRepeat = backend.writtenKeys.length;
      final repeatSame = await first.hydrate(settings: manualSettings);
      expect(repeatSame.state, firstRes.state);
      expect(backend.writtenKeys.length, writesBeforeRepeat);

      // Next cold start with same unacked pending batch skips double-accounting
      // and retries ack cleanly without redundant v3 write.
      failAck = false;
      ackedSeqs.clear();
      final second = AppStateCoordinator(
        store: SharedPrefsAppStateStore(backend),
        legacyBackend: backend,
        nativeEventJournalClient: NativeEventJournalClient(channel: channel),
      );
      final secondRes = await second.hydrate(settings: manualSettings);
      expect(second.lastAckError, isNull);
      expect(secondRes.state.tasks.single.focusedMs, 1510000);
      expect(backend.writtenKeys.length, writesBeforeRepeat);
      expect(ackedSeqs, [1]);
    });

    test('v2 migration reconciles native acceptedPlanGeneration floor without modifying tawt-state-v2', () async {
      final v2Json = jsonEncode(<String, Object?>{
        'schemaVersion': 2,
        'revision': 2,
        'checkpointMs': null,
        'tasks': [_makeTask(id: 't1', focusedMs: 5000).toJson()],
        'activeInterval': null,
        'timer': const PersistedTimerRecord(
          mode: TimerMode.pomodoro,
          isRunning: false,
          cycleCount: 1,
          remainingSeconds: 600,
        ).toJson(),
      });
      final backend = _TestBackend({PersistedAppState.v2StorageKey: v2Json});

      mockChannel((call) async {
        return switch (call.method) {
          NativeEventJournalClient.methodGetJournalStatus => _statusMap(
              lastAssignedEventSeq: 0,
              lastAckedEventSeq: 0,
              acceptedPlanGeneration: 5,
            ),
          NativeEventJournalClient.methodGetPendingEvents => _batchMap(
              lastAssignedEventSeq: 0,
              lastAckedEventSeq: 0,
            ),
          _ => throw UnimplementedError(call.method),
        };
      });

      final coordinator = AppStateCoordinator(
        store: SharedPrefsAppStateStore(backend),
        legacyBackend: backend,
        nativeEventJournalClient: NativeEventJournalClient(channel: channel),
      );
      final res = await coordinator.hydrate(settings: manualSettings);

      expect(res.outcome, RecoveryOutcome.migratedFromV2Aggregate);
      expect(res.state.cancelledThroughPlanGeneration, 5);
      expect(res.state.activePlanGeneration, PersistedAppState.noPlanGeneration);
      expect(backend.data[PersistedAppState.v2StorageKey], v2Json);
      expect(ackedSeqs, isEmpty);
    });

    test('TimerNotifier.commitBoundary and TasksNotifier.addTask preserve all four v3 fields', () async {
      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();
      final clock = _FakeClock(DateTime.fromMillisecondsSinceEpoch(200000, isUtc: true));
      final seeded = _runningPomodoro(
        revision: 4,
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 130000,
        activePlanGeneration: 6,
        cancelledThroughPlanGeneration: 5,
        lastTaskEventSeq: 4,
        lastTimerEventSeq: 4,
        tasks: const <Task>[],
        withActiveInterval: false,
      );
      final backend = _TestBackend({
        PersistedAppState.storageKey: jsonEncode(seeded.toJson()),
      });

      mockChannel((call) async {
        return switch (call.method) {
          NativeEventJournalClient.methodGetJournalStatus => _statusMap(
              lastAssignedEventSeq: 4,
              lastAckedEventSeq: 4,
              acceptedPlanGeneration: 6,
            ),
          NativeEventJournalClient.methodGetPendingEvents => _batchMap(
              lastAssignedEventSeq: 4,
              lastAckedEventSeq: 4,
            ),
          _ => throw UnimplementedError(call.method),
        };
      });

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

      final coordinator = container.read(appStateCoordinatorProvider);
      container.read(timerProvider);
      container.read(tasksProvider);
      await coordinator.hydrate(settings: manualSettings);

      // Start a fresh running Pomodoro via TimerNotifier.commitBoundary.
      final timerNotifier = container.read(timerProvider.notifier);
      timerNotifier.start();
      await _flushAsync();

      final afterStart = _readAggregate(backend)!;
      expect(afterStart.activePlanGeneration, 6);
      expect(afterStart.cancelledThroughPlanGeneration, 5);
      expect(afterStart.lastTaskEventSeq, 4);
      expect(afterStart.lastTimerEventSeq, 4);

      // Add a task while the Pomodoro is running with an empty queue.
      container.read(tasksProvider.notifier).addTask(
            title: 'First Task',
            targetMinutes: 25,
          );
      await _flushAsync();

      final afterAdd = _readAggregate(backend)!;
      expect(afterAdd.tasks, hasLength(1));
      expect(afterAdd.activeInterval?.taskId, afterAdd.tasks.single.id);
      expect(afterAdd.activePlanGeneration, 6);
      expect(afterAdd.cancelledThroughPlanGeneration, 5);
      expect(afterAdd.lastTaskEventSeq, 4);
      expect(afterAdd.lastTimerEventSeq, 4);
      expect(coordinator.writeFailureCount, 0);
    });

    test('ack sequence never exceeds min(lastTaskEventSeq, lastTimerEventSeq, batch.lastAssignedEventSeq)', () async {
      final running = _runningPomodoro(
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 130000,
        lastTaskEventSeq: 5,
        lastTimerEventSeq: 4,
        activePlanGeneration: 3,
        cancelledThroughPlanGeneration: 2,
      );
      final backend = _TestBackend({
        PersistedAppState.storageKey: jsonEncode(running.toJson()),
      });

      mockChannel((call) async {
        return switch (call.method) {
          NativeEventJournalClient.methodGetJournalStatus => _statusMap(
              lastAssignedEventSeq: 2,
              lastAckedEventSeq: 0,
              acceptedPlanGeneration: 3,
            ),
          NativeEventJournalClient.methodGetPendingEvents => _batchMap(
              lastAssignedEventSeq: 2,
              lastAckedEventSeq: 0,
              events: [
                _planEvent(
                  eventSeq: 1,
                  type: 'transitionExecuted',
                  segmentIndex: 0,
                  scheduledAtMs: 1600000,
                ),
                _planEvent(
                  eventSeq: 2,
                  type: 'transitionExecuted',
                  segmentIndex: 1,
                  scheduledAtMs: 2200000,
                ),
              ],
            ),
          NativeEventJournalClient.methodAcknowledgeEvents =>
            _ackMap(ackedThroughEventSeq: 2, removedCount: 2),
          _ => throw UnimplementedError(call.method),
        };
      });

      final coordinator = AppStateCoordinator(
        store: SharedPrefsAppStateStore(backend),
        legacyBackend: backend,
        nativeEventJournalClient: NativeEventJournalClient(channel: channel),
      );
      final res = await coordinator.hydrate(settings: manualSettings);
      expect(res.state.lastTaskEventSeq, 5);
      expect(res.state.lastTimerEventSeq, 4);
      expect(res.state.ackableEventSeq, 4);
      // Capped strictly at batch.lastAssignedEventSeq (2).
      expect(ackedSeqs, [2]);
    });
  });
}
