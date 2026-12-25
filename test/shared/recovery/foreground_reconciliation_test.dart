import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tawt/features/settings/domain/settings.dart';
import 'package:tawt/features/tasks/domain/task.dart';
import 'package:tawt/features/tasks/presentation/tasks_notifier.dart';
import 'package:tawt/features/timer/domain/timer_engine.dart';
import 'package:tawt/features/timer/domain/timer_mode.dart';
import 'package:tawt/features/timer/domain/timer_state.dart';
import 'package:tawt/features/timer/presentation/timer_notifier.dart';
import 'package:tawt/shared/background/native_event_journal_client.dart';
import 'package:tawt/shared/background/native_event_record.dart';
import 'package:tawt/shared/providers/app_providers.dart';
import 'package:tawt/shared/recovery/app_state_coordinator.dart';
import 'package:tawt/shared/recovery/app_state_recovery.dart';
import 'package:tawt/shared/recovery/app_state_store.dart';
import 'package:tawt/shared/recovery/native_event_replayer.dart';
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

class _FakeNotificationService implements NotificationService {
  int initCount = 0;
  int permissionCount = 0;
  int scheduleCount = 0;
  int cancelCount = 0;
  int? lastScheduledEndMs;
  TimerMode? lastScheduledMode;

  @override
  Future<void> init() async {
    initCount++;
  }

  @override
  Future<void> requestPermissionsIfNeeded() async {
    permissionCount++;
  }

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

class _FakeTimer implements Timer {
  _FakeTimer(this.onTick);

  final void Function() onTick;
  bool _active = true;
  int _ticks = 0;

  void fire() {
    if (!_active) return;
    _ticks++;
    onTick();
  }

  @override
  void cancel() {
    _active = false;
  }

  @override
  bool get isActive => _active;

  @override
  int get tick => _ticks;
}

class _TestBackend implements KeyValueStorageBackend {
  _TestBackend([Map<String, String>? initial])
      : data = Map<String, String>.from(initial ?? const {});

  final Map<String, String> data;
  final List<String> writtenKeys = <String>[];
  bool returnFalseOnWrite = false;
  Object? throwOnWrite;
  void Function(String key, String value)? onWriteAttempt;
  Future<void> Function(String key, String value)? beforeWrite;

  int get writeCount => writtenKeys.length;

  @override
  String? readString(String key) => data[key];

  @override
  Future<bool> writeString(String key, String value) async {
    writtenKeys.add(key);
    onWriteAttempt?.call(key, value);
    final hook = beforeWrite;
    if (hook != null) {
      await hook(key, value);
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
  int? anchorMs,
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
            anchorMs: anchorMs ?? sessionStartMs,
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

PersistedAppState _pausedPomodoro({
  int revision = 4,
  int remainingSeconds = 1500,
  int cycleCount = 1,
  int activePlanGeneration = 3,
  int cancelledThroughPlanGeneration = 2,
  int lastTaskEventSeq = 0,
  int lastTimerEventSeq = 0,
  List<Task>? tasks,
}) {
  return PersistedAppState(
    revision: revision,
    checkpointMs: null,
    tasks: tasks ?? [_makeTask(id: 't1', focusedMs: 10000)],
    activeInterval: null,
    timer: PersistedTimerRecord(
      mode: TimerMode.pomodoro,
      isRunning: false,
      cycleCount: cycleCount,
      remainingSeconds: remainingSeconds,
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
  int acceptedPlanGeneration = 3,
  int? pendingCount,
  String? errorCode,
  String? errorMessage,
}) {
  final isReadable = health == 'healthy' || health == 'full';
  final resolvedPending = pendingCount ??
      (isReadable ? lastAssignedEventSeq - lastAckedEventSeq : 0);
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
  String? planId,
  int? planGeneration,
  required int occurredAtMs,
}) {
  return <Object?, Object?>{
    'schemaVersion': 1,
    'eventSeq': eventSeq,
    'eventId': 'int-$eventSeq',
    'type': type,
    'planId': planId,
    'planGeneration': planGeneration,
    'segmentId': null,
    'segmentIndex': null,
    'expectedMode': null,
    'expectedCycleCount': null,
    'scheduledAtMs': null,
    'occurredAtMs': occurredAtMs,
  };
}

Future<void> _flushAsync([int turns = 12]) async {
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

  Future<ProviderContainer> buildRunningContainer({
    required _FakeClock clock,
    required _FakeNotificationService notifications,
    required _TestBackend backend,
    List<Task>? initialTasks,
    int targetMinutes = 25,
    int initialFocusedMs = 10000,
    int sessionStartMs = 100000,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final tasks = initialTasks ??
        [
          _makeTask(
            id: 't1',
            title: 'Task 1',
            targetMinutes: targetMinutes,
            focusedMs: initialFocusedMs,
            priority: 0,
          ),
          _makeTask(
            id: 't2',
            title: 'Task 2',
            targetMinutes: targetMinutes,
            focusedMs: 0,
            priority: 1,
          ),
        ];
    backend.data[PersistedAppState.storageKey] = jsonEncode(
      _pausedPomodoro(
        revision: 4,
        remainingSeconds: 1500,
        activePlanGeneration: 3,
        cancelledThroughPlanGeneration: 2,
        tasks: tasks,
      ).toJson(),
    );

    mockChannel((call) async {
      return switch (call.method) {
        NativeEventJournalClient.methodGetJournalStatus => _statusMap(
            lastAssignedEventSeq: 0,
            lastAckedEventSeq: 0,
            acceptedPlanGeneration: 3,
          ),
        NativeEventJournalClient.methodGetPendingEvents => _batchMap(
            lastAssignedEventSeq: 0,
            lastAckedEventSeq: 0,
          ),
        _ => throw UnimplementedError(call.method),
      };
    });

    clock.setMs(sessionStartMs);
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        clockProvider.overrideWithValue(clock),
        keyValueStorageBackendProvider.overrideWithValue(backend),
        notificationServiceProvider.overrideWithValue(notifications),
        soundServiceProvider.overrideWithValue(const NoopSoundService()),
      ],
    );
    addTearDown(container.dispose);

    final coordinator = container.read(appStateCoordinatorProvider);
    container.read(timerProvider);
    container.read(tasksProvider);
    await coordinator.hydrate(settings: manualSettings);

    container.read(timerProvider.notifier).start();
    await _flushAsync();
    return container;
  }

  setUp(() {
    channelCalls = <MethodCall>[];
    ackedSeqs = <int>[];
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  group('Stage C4 single-flight, coalescing, and lifecycle safety', () {
    test(
        'overlapping calls during startup wait share the same Future and avoid redundant trailing passes',
        () async {
      final backend = _TestBackend({
        PersistedAppState.storageKey: jsonEncode(_pausedPomodoro().toJson()),
      });
      final startupGate = Completer<void>();
      var batchFetches = 0;

      mockChannel((call) async {
        if (call.method == NativeEventJournalClient.methodGetJournalStatus) {
          return _statusMap(
            lastAssignedEventSeq: 0,
            lastAckedEventSeq: 0,
            acceptedPlanGeneration: 3,
          );
        }
        if (call.method == NativeEventJournalClient.methodGetPendingEvents) {
          batchFetches++;
          if (batchFetches == 1) {
            await startupGate.future;
          }
          return _batchMap(lastAssignedEventSeq: 0, lastAckedEventSeq: 0);
        }
        throw UnimplementedError(call.method);
      });

      final coordinator = AppStateCoordinator(
        store: SharedPrefsAppStateStore(backend),
        legacyBackend: backend,
        nativeEventJournalClient: NativeEventJournalClient(channel: channel),
      );
      addTearDown(coordinator.dispose);

      coordinator.hydrateSync(settings: manualSettings);
      await _flushAsync();
      expect(batchFetches, 1);

      final f1 = coordinator.reconcileNativeEvents(
        getSettings: () => manualSettings,
      );
      final f2 = coordinator.reconcileNativeEvents(
        getSettings: () => manualSettings,
      );
      final f3 = coordinator.reconcileNativeEvents(
        getSettings: () => manualSettings,
      );

      expect(identical(f1, f2), isTrue);
      expect(identical(f2, f3), isTrue);
      // No parallel journal fetches while startup replay is still active.
      expect(batchFetches, 1);

      startupGate.complete();
      await Future.wait([f1, f2, f3]);

      // Startup fetch (1) + single post-startup reconciliation pass (2), with
      // zero trailing pass triggered by the coalesced startup callbacks.
      expect(batchFetches, 2);
    });

    test(
        'callbacks during active snapshot trigger at most one trailing pass and read fresh settings per pass',
        () async {
      final backend = _TestBackend({
        PersistedAppState.storageKey: jsonEncode(_pausedPomodoro().toJson()),
      });
      var batchFetches = 0;
      var startupDone = false;
      final pass0Gate = Completer<void>();
      final pass1Gate = Completer<void>();
      final observedPomodoroLengths = <int>[];

      mockChannel((call) async {
        if (call.method == NativeEventJournalClient.methodGetJournalStatus) {
          return _statusMap(
            lastAssignedEventSeq: 0,
            lastAckedEventSeq: 0,
            acceptedPlanGeneration: 3,
          );
        }
        if (call.method == NativeEventJournalClient.methodGetPendingEvents) {
          if (!startupDone) {
            return _batchMap(lastAssignedEventSeq: 0, lastAckedEventSeq: 0);
          }
          batchFetches++;
          if (batchFetches == 1) {
            await pass0Gate.future;
          } else if (batchFetches == 2) {
            await pass1Gate.future;
          }
          return _batchMap(lastAssignedEventSeq: 0, lastAckedEventSeq: 0);
        }
        throw UnimplementedError(call.method);
      });

      final coordinator = AppStateCoordinator(
        store: SharedPrefsAppStateStore(backend),
        legacyBackend: backend,
        nativeEventJournalClient: NativeEventJournalClient(channel: channel),
      );
      addTearDown(coordinator.dispose);

      await coordinator.hydrate(settings: manualSettings);
      startupDone = true;

      var currentSettings = manualSettings.copyWith(pomodoroLength: 25);
      final burstFuture = coordinator.reconcileNativeEvents(
        getSettings: () {
          observedPomodoroLengths.add(currentSettings.pomodoroLength);
          return currentSettings;
        },
      );
      await _flushAsync();
      expect(batchFetches, 1);

      // Update settings and fire overlapping callbacks during pass 0.
      currentSettings = manualSettings.copyWith(pomodoroLength: 35);
      final mid0a = coordinator.reconcileNativeEvents(
        getSettings: () => currentSettings,
      );
      final mid0b = coordinator.reconcileNativeEvents(
        getSettings: () => currentSettings,
      );
      expect(identical(burstFuture, mid0a), isTrue);
      expect(identical(burstFuture, mid0b), isTrue);

      pass0Gate.complete();
      await _flushAsync();
      expect(batchFetches, 2);

      // Even more callbacks during pass 1 must NOT trigger a 3rd pass.
      currentSettings = manualSettings.copyWith(pomodoroLength: 45);
      final mid1 = coordinator.reconcileNativeEvents(
        getSettings: () => currentSettings,
      );
      expect(identical(burstFuture, mid1), isTrue);

      pass1Gate.complete();
      await burstFuture;

      expect(batchFetches, AppStateCoordinator.maxReconcilePassesPerBurst);
      expect(observedPomodoroLengths, [25, 35]);
    });

    test('cleanup runs unconditionally after startup persistence failure',
        () async {
      final backend = _TestBackend({
        PersistedAppState.storageKey: jsonEncode(_runningPomodoro().toJson()),
      })
        ..returnFalseOnWrite = true;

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
                _planEvent(eventSeq: 1, type: 'boundaryReached'),
              ],
            ),
          _ => throw UnimplementedError(call.method),
        };
      });

      final coordinator = AppStateCoordinator(
        store: SharedPrefsAppStateStore(backend),
        legacyBackend: backend,
        nativeEventJournalClient: NativeEventJournalClient(channel: channel),
      );
      addTearDown(coordinator.dispose);

      final hydrateFuture = coordinator.hydrate(settings: manualSettings);
      final reconcileDuringStartup = coordinator.reconcileNativeEvents(
        getSettings: () => manualSettings,
      );

      await expectLater(hydrateFuture, throwsA(isA<StateError>()));
      // Coalesced reconciliation completes cleanly without unhandled error.
      await reconcileDuringStartup;
      expect(coordinator.recoveryPersistFailed, isTrue);
      expect(ackedSeqs, isEmpty);

      // Subsequent calls return immediately as no-ops when recovery failed.
      await coordinator.reconcileNativeEvents(
        getSettings: () => manualSettings,
      );
      expect(ackedSeqs, isEmpty);
    });

    test(
        'retrieval timeout degrades safely, swallows late errors, and keeps local mutations working',
        () async {
      final backend = _TestBackend({
        PersistedAppState.storageKey: jsonEncode(_pausedPomodoro().toJson()),
      });
      var hang = false;
      final lateErrorCompleter = Completer<Object?>();

      mockChannel((call) async {
        if (call.method == NativeEventJournalClient.methodGetJournalStatus) {
          if (hang) {
            return lateErrorCompleter.future;
          }
          return _statusMap(
            lastAssignedEventSeq: 0,
            lastAckedEventSeq: 0,
            acceptedPlanGeneration: 3,
          );
        }
        if (call.method == NativeEventJournalClient.methodGetPendingEvents) {
          return _batchMap(lastAssignedEventSeq: 0, lastAckedEventSeq: 0);
        }
        throw UnimplementedError(call.method);
      });

      final coordinator = AppStateCoordinator(
        store: SharedPrefsAppStateStore(backend),
        legacyBackend: backend,
        nativeEventJournalClient: NativeEventJournalClient(channel: channel),
        journalCallTimeout: const Duration(milliseconds: 30),
      );
      addTearDown(coordinator.dispose);

      await coordinator.hydrate(settings: manualSettings);
      hang = true;

      await coordinator.reconcileNativeEvents(
        getSettings: () => manualSettings,
      );
      expect(coordinator.nativeJournalDegraded, isTrue);
      expect(coordinator.lastJournalError, isA<TimeoutException>());
      expect(ackedSeqs, isEmpty);

      // Complete the stale native call with an error; must not escape unhandled.
      lateErrorCompleter.completeError(
        PlatformException(code: 'LATE', message: 'late failure'),
      );
      await _flushAsync();

      // Local mutations continue to commit normally.
      final updated = await coordinator.commitTasksOnly(
        (current) => [...current.tasks, _makeTask(id: 't2', priority: 1)],
      );
      expect(updated.tasks.length, 2);

      // Recovery on a later foreground pass clears degraded state.
      hang = false;
      await coordinator.reconcileNativeEvents(
        getSettings: () => manualSettings,
      );
      expect(coordinator.nativeJournalDegraded, isFalse);
      expect(coordinator.lastJournalError, isNull);
    });

    test('disposal cancels active reconciliation and suppresses writes/acks',
        () async {
      final backend = _TestBackend({
        PersistedAppState.storageKey: jsonEncode(_runningPomodoro().toJson()),
      });
      var startupDone = false;
      final batchGate = Completer<void>();

      mockChannel((call) async {
        if (call.method == NativeEventJournalClient.methodGetJournalStatus) {
          return _statusMap(
            lastAssignedEventSeq: startupDone ? 1 : 0,
            lastAckedEventSeq: 0,
            acceptedPlanGeneration: 3,
          );
        }
        if (call.method == NativeEventJournalClient.methodGetPendingEvents) {
          if (!startupDone) {
            return _batchMap(lastAssignedEventSeq: 0, lastAckedEventSeq: 0);
          }
          await batchGate.future;
          return _batchMap(
            lastAssignedEventSeq: 1,
            lastAckedEventSeq: 0,
            events: [
              _planEvent(eventSeq: 1, type: 'boundaryReached'),
            ],
          );
        }
        if (call.method == NativeEventJournalClient.methodAcknowledgeEvents) {
          return _ackMap(ackedThroughEventSeq: 1, removedCount: 1);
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

      await coordinator.hydrate(settings: manualSettings);
      startupDone = true;
      final writesBefore = backend.writeCount;
      final syncedBefore = synced.length;

      final reconcileFuture = coordinator.reconcileNativeEvents(
        getSettings: () => manualSettings,
      );
      await _flushAsync();

      coordinator.dispose();
      batchGate.complete();
      await reconcileFuture;

      expect(backend.writeCount, writesBefore);
      expect(synced.length, syncedBefore);
      expect(ackedSeqs, isEmpty);
    });
  });

  group('Stage C4 replay semantics, watermarks, and ack guarantees', () {
    test(
        'empty batch takes zero-write fast path including fresh-install missing storage',
        () async {
      final backend = _TestBackend();
      mockChannel((call) async {
        return switch (call.method) {
          NativeEventJournalClient.methodGetJournalStatus => _statusMap(
              lastAssignedEventSeq: 0,
              lastAckedEventSeq: 0,
              acceptedPlanGeneration: -1,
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
      addTearDown(coordinator.dispose);

      await coordinator.hydrate(settings: manualSettings);
      final writesAfterHydrate = backend.writeCount;

      await coordinator.reconcileNativeEvents(
        getSettings: () => manualSettings,
      );
      expect(backend.writeCount, writesAfterHydrate);
      expect(ackedSeqs, isEmpty);
    });

    test(
        'exact segment-0 boundaryReached persists before ack, credits focus time, pauses timer, and notifies listeners',
        () async {
      final timeline = <String>[];
      final backend = _TestBackend({
        PersistedAppState.storageKey: jsonEncode(
          _runningPomodoro(
            revision: 4,
            sessionStartMs: 100000,
            sessionEndMs: 1600000,
            checkpointMs: 130000,
            tasks: [_makeTask(id: 't1', focusedMs: 10000)],
          ).toJson(),
        ),
      })
        ..onWriteAttempt = (key, value) {
          final parsed = PersistedAppState.tryFromJson(jsonDecode(value));
          timeline.add(
            'write:rev=${parsed?.revision}:focused=${parsed?.tasks.single.focusedMs}:running=${parsed?.timer.isRunning}',
          );
        };

      var startupDone = false;
      mockChannel((call) async {
        if (call.method == NativeEventJournalClient.methodGetJournalStatus) {
          return _statusMap(
            lastAssignedEventSeq: startupDone ? 1 : 0,
            lastAckedEventSeq: 0,
            acceptedPlanGeneration: 3,
          );
        }
        if (call.method == NativeEventJournalClient.methodGetPendingEvents) {
          if (!startupDone) {
            return _batchMap(lastAssignedEventSeq: 0, lastAckedEventSeq: 0);
          }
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
      addTearDown(coordinator.dispose);

      // Start with paused storage during hydrate, then simulate running snapshot
      // written before foreground reconciliation.
      backend.data[PersistedAppState.storageKey] = jsonEncode(
        _pausedPomodoro(revision: 4).toJson(),
      );
      await coordinator.hydrate(settings: manualSettings);
      timeline.clear();

      backend.data[PersistedAppState.storageKey] = jsonEncode(
        _runningPomodoro(
          revision: 4,
          sessionStartMs: 100000,
          sessionEndMs: 1600000,
          checkpointMs: 130000,
          tasks: [_makeTask(id: 't1', focusedMs: 10000)],
        ).toJson(),
      );
      startupDone = true;

      final synced = <PersistedAppState>[];
      coordinator.addStateListener((state, {required isRollback}) {
        expect(isRollback, isFalse);
        synced.add(state);
      });

      await coordinator.reconcileNativeEvents(
        getSettings: () => manualSettings,
      );

      final committed = _readAggregate(backend)!;
      expect(committed.timer.isRunning, isFalse);
      expect(committed.timer.remainingSeconds, 0);
      expect(committed.tasks.single.focusedMs, 1510000);
      expect(committed.lastTaskEventSeq, 1);
      expect(committed.lastTimerEventSeq, 1);
      expect(synced.single.tasks.single.focusedMs, 1510000);
      expect(timeline, [
        'write:rev=5:focused=1510000:running=false',
        'ack:1',
      ]);
    });

    test(
        'interruption events share clamped cutoff and close activePlanGeneration',
        () async {
      final backend = _TestBackend({
        PersistedAppState.storageKey: jsonEncode(_pausedPomodoro().toJson()),
      });
      var startupDone = false;
      mockChannel((call) async {
        if (call.method == NativeEventJournalClient.methodGetJournalStatus) {
          return _statusMap(
            lastAssignedEventSeq: startupDone ? 1 : 0,
            lastAckedEventSeq: 0,
            acceptedPlanGeneration: 3,
          );
        }
        if (call.method == NativeEventJournalClient.methodGetPendingEvents) {
          if (!startupDone) {
            return _batchMap(lastAssignedEventSeq: 0, lastAckedEventSeq: 0);
          }
          return _batchMap(
            lastAssignedEventSeq: 1,
            lastAckedEventSeq: 0,
            events: [
              _interruptionEvent(
                eventSeq: 1,
                type: 'interruptedByTaskRemoved',
                planId: 'plan-3',
                planGeneration: 3,
                occurredAtMs: 700000, // 600s elapsed since sessionStartMs 100000
              ),
            ],
          );
        }
        if (call.method == NativeEventJournalClient.methodAcknowledgeEvents) {
          return _ackMap(ackedThroughEventSeq: 1, removedCount: 1);
        }
        throw UnimplementedError(call.method);
      });

      final coordinator = AppStateCoordinator(
        store: SharedPrefsAppStateStore(backend),
        legacyBackend: backend,
        nativeEventJournalClient: NativeEventJournalClient(channel: channel),
      );
      addTearDown(coordinator.dispose);

      await coordinator.hydrate(settings: manualSettings);
      backend.data[PersistedAppState.storageKey] = jsonEncode(
        _runningPomodoro(
          revision: 4,
          sessionStartMs: 100000,
          sessionEndMs: 1600000,
          checkpointMs: 130000,
          activePlanGeneration: 3,
          cancelledThroughPlanGeneration: 2,
          tasks: [_makeTask(id: 't1', focusedMs: 5000)],
        ).toJson(),
      );
      startupDone = true;

      await coordinator.reconcileNativeEvents(
        getSettings: () => manualSettings,
      );

      final committed = _readAggregate(backend)!;
      expect(committed.timer.isRunning, isFalse);
      expect(committed.timer.remainingSeconds, 900);
      expect(committed.tasks.single.focusedMs, 605000);
      expect(committed.cancelledThroughPlanGeneration, 3);
      expect(
        committed.activePlanGeneration,
        PersistedAppState.noPlanGeneration,
      );
      expect(committed.lastTaskEventSeq, 1);
      expect(committed.lastTimerEventSeq, 1);
      expect(ackedSeqs, [1]);
    });

    test(
        'stale-plan events advance watermarks without mutating domain state or generation',
        () async {
      final backend = _TestBackend({
        PersistedAppState.storageKey: jsonEncode(_pausedPomodoro().toJson()),
      });
      var startupDone = false;
      mockChannel((call) async {
        if (call.method == NativeEventJournalClient.methodGetJournalStatus) {
          return _statusMap(
            lastAssignedEventSeq: startupDone ? 2 : 0,
            lastAckedEventSeq: startupDone ? 1 : 0,
            acceptedPlanGeneration: 5,
          );
        }
        if (call.method == NativeEventJournalClient.methodGetPendingEvents) {
          if (!startupDone) {
            return _batchMap(lastAssignedEventSeq: 0, lastAckedEventSeq: 0);
          }
          return _batchMap(
            lastAssignedEventSeq: 2,
            lastAckedEventSeq: 1,
            events: [
              _planEvent(
                eventSeq: 2,
                type: 'boundaryReached',
                planGeneration: 2, // older than active generation 5
              ),
            ],
          );
        }
        if (call.method == NativeEventJournalClient.methodAcknowledgeEvents) {
          return _ackMap(ackedThroughEventSeq: 2, removedCount: 1);
        }
        throw UnimplementedError(call.method);
      });

      final coordinator = AppStateCoordinator(
        store: SharedPrefsAppStateStore(backend),
        legacyBackend: backend,
        nativeEventJournalClient: NativeEventJournalClient(channel: channel),
      );
      addTearDown(coordinator.dispose);

      await coordinator.hydrate(settings: manualSettings);
      backend.data[PersistedAppState.storageKey] = jsonEncode(
        _runningPomodoro(
          revision: 7,
          activePlanGeneration: 5,
          cancelledThroughPlanGeneration: 4,
          tasks: [_makeTask(id: 't1', focusedMs: 12000)],
        ).toJson(),
      );
      startupDone = true;

      await coordinator.reconcileNativeEvents(
        getSettings: () => manualSettings,
      );

      final committed = _readAggregate(backend)!;
      expect(committed.timer.isRunning, isTrue);
      expect(committed.tasks.single.focusedMs, 12000);
      expect(committed.activePlanGeneration, 5);
      expect(committed.lastTaskEventSeq, 2);
      expect(committed.lastTimerEventSeq, 2);
      expect(ackedSeqs, [2]);
    });

    test(
        'diagnostic-only transitionExecuted leaves running timer running, advances watermarks, and acks',
        () async {
      final backend = _TestBackend({
        PersistedAppState.storageKey: jsonEncode(_pausedPomodoro().toJson()),
      });
      var startupDone = false;
      mockChannel((call) async {
        if (call.method == NativeEventJournalClient.methodGetJournalStatus) {
          return _statusMap(
            lastAssignedEventSeq: startupDone ? 3 : 0,
            lastAckedEventSeq: startupDone ? 2 : 0,
            acceptedPlanGeneration: 3,
          );
        }
        if (call.method == NativeEventJournalClient.methodGetPendingEvents) {
          if (!startupDone) {
            return _batchMap(lastAssignedEventSeq: 0, lastAckedEventSeq: 0);
          }
          return _batchMap(
            lastAssignedEventSeq: 3,
            lastAckedEventSeq: 2,
            events: [
              _planEvent(
                eventSeq: 3,
                type: 'transitionExecuted',
                planGeneration: 3,
              ),
            ],
          );
        }
        if (call.method == NativeEventJournalClient.methodAcknowledgeEvents) {
          return _ackMap(ackedThroughEventSeq: 3, removedCount: 1);
        }
        throw UnimplementedError(call.method);
      });

      final coordinator = AppStateCoordinator(
        store: SharedPrefsAppStateStore(backend),
        legacyBackend: backend,
        nativeEventJournalClient: NativeEventJournalClient(channel: channel),
      );
      addTearDown(coordinator.dispose);

      await coordinator.hydrate(settings: manualSettings);
      backend.data[PersistedAppState.storageKey] = jsonEncode(
        _runningPomodoro(
          revision: 4,
          activePlanGeneration: 3,
          cancelledThroughPlanGeneration: 2,
          tasks: [_makeTask(id: 't1', focusedMs: 20000)],
        ).toJson(),
      );
      startupDone = true;

      await coordinator.reconcileNativeEvents(
        getSettings: () => manualSettings,
      );

      final committed = _readAggregate(backend)!;
      // requireFinalPausedIfRunning is false in foreground reconciliation.
      expect(committed.timer.isRunning, isTrue);
      expect(committed.tasks.single.focusedMs, 20000);
      expect(committed.activePlanGeneration, 3);
      expect(committed.lastTaskEventSeq, 3);
      expect(committed.lastTimerEventSeq, 3);
      expect(coordinator.lastDiagnosticEvents, hasLength(1));
      expect(ackedSeqs, [3]);
    });

    test(
        'duplicate events perform zero disk write, keep revision unchanged, skip listener notification, and retry ack',
        () async {
      final backend = _TestBackend({
        PersistedAppState.storageKey: jsonEncode(
          _pausedPomodoro(
            revision: 9,
            lastTaskEventSeq: 5,
            lastTimerEventSeq: 5,
          ).toJson(),
        ),
      });
      var startupDone = false;
      var failAck = true;

      mockChannel((call) async {
        if (call.method == NativeEventJournalClient.methodGetJournalStatus) {
          return _statusMap(
            lastAssignedEventSeq: startupDone ? 5 : 0,
            lastAckedEventSeq: startupDone ? 4 : 0,
            acceptedPlanGeneration: 3,
          );
        }
        if (call.method == NativeEventJournalClient.methodGetPendingEvents) {
          if (!startupDone) {
            return _batchMap(lastAssignedEventSeq: 0, lastAckedEventSeq: 0);
          }
          return _batchMap(
            lastAssignedEventSeq: 5,
            lastAckedEventSeq: 4,
            events: [
              _planEvent(eventSeq: 5, type: 'boundaryReached'),
            ],
          );
        }
        if (call.method == NativeEventJournalClient.methodAcknowledgeEvents) {
          if (failAck) {
            throw PlatformException(code: 'ACK_FAIL', message: 'retry later');
          }
          return _ackMap(ackedThroughEventSeq: 5, removedCount: 1);
        }
        throw UnimplementedError(call.method);
      });

      final coordinator = AppStateCoordinator(
        store: SharedPrefsAppStateStore(backend),
        legacyBackend: backend,
        nativeEventJournalClient: NativeEventJournalClient(channel: channel),
      );
      addTearDown(coordinator.dispose);

      await coordinator.hydrate(settings: manualSettings);
      startupDone = true;

      final synced = <PersistedAppState>[];
      coordinator.addStateListener((state, {required isRollback}) {
        synced.add(state);
      });
      final writesBefore = backend.writeCount;

      await coordinator.reconcileNativeEvents(
        getSettings: () => manualSettings,
      );
      expect(backend.writeCount, writesBefore);
      expect(_readAggregate(backend)?.revision, 9);
      expect(synced, isEmpty);
      expect(coordinator.lastAckError, isA<NativeEventBridgeException>());

      failAck = false;
      await coordinator.reconcileNativeEvents(
        getSettings: () => manualSettings,
      );
      expect(backend.writeCount, writesBefore);
      expect(synced, isEmpty);
      expect(coordinator.lastAckError, isNull);
      expect(ackedSeqs, [5, 5]);
    });

    test(
        'persistent snapshot mismatch retries boundedly and degrades without ack',
        () async {
      final backend = _TestBackend({
        PersistedAppState.storageKey: jsonEncode(_pausedPomodoro().toJson()),
      });
      var startupDone = false;
      var statusCalls = 0;

      mockChannel((call) async {
        if (call.method == NativeEventJournalClient.methodGetJournalStatus) {
          if (!startupDone) {
            return _statusMap(
              lastAssignedEventSeq: 0,
              lastAckedEventSeq: 0,
              acceptedPlanGeneration: 3,
            );
          }
          statusCalls++;
          return _statusMap(
            lastAssignedEventSeq: statusCalls.isOdd ? 1 : 2,
            lastAckedEventSeq: 0,
            acceptedPlanGeneration: 3,
          );
        }
        if (call.method == NativeEventJournalClient.methodGetPendingEvents) {
          if (!startupDone) {
            return _batchMap(lastAssignedEventSeq: 0, lastAckedEventSeq: 0);
          }
          return _batchMap(
            lastAssignedEventSeq: 1,
            lastAckedEventSeq: 0,
            events: [
              _planEvent(eventSeq: 1, type: 'boundaryReached'),
            ],
          );
        }
        throw UnimplementedError(call.method);
      });

      final coordinator = AppStateCoordinator(
        store: SharedPrefsAppStateStore(backend),
        legacyBackend: backend,
        nativeEventJournalClient: NativeEventJournalClient(channel: channel),
        maxConsistencyAttempts: 3,
      );
      addTearDown(coordinator.dispose);

      await coordinator.hydrate(settings: manualSettings);
      startupDone = true;
      final writesBefore = backend.writeCount;

      await coordinator.reconcileNativeEvents(
        getSettings: () => manualSettings,
      );
      // 3 attempts * 2 status calls (before + after).
      expect(statusCalls, 6);
      expect(coordinator.nativeJournalDegraded, isTrue);
      expect(backend.writeCount, writesBefore);
      expect(ackedSeqs, isEmpty);
    });

    test(
        'missing storage allows fallbackIfMissing while corrupt storage throws, preserves disk payload, and never acks',
        () async {
      final missingBackend = _TestBackend();
      final missingStore = SharedPrefsAppStateStore(missingBackend);
      var fallbackCalls = 0;
      final created = await missingStore.update(
        (current) => current.copyWith(revision: current.revision),
        fallbackIfMissing: () {
          fallbackCalls++;
          return _pausedPomodoro(revision: 0);
        },
      );
      expect(fallbackCalls, 1);
      expect(created.revision, 1);

      const corruptPayload = '{not-valid-json';
      final corruptBackend = _TestBackend({
        PersistedAppState.storageKey: jsonEncode(_pausedPomodoro().toJson()),
      });
      var startupDone = false;
      mockChannel((call) async {
        if (call.method == NativeEventJournalClient.methodGetJournalStatus) {
          return _statusMap(
            lastAssignedEventSeq: startupDone ? 1 : 0,
            lastAckedEventSeq: 0,
            acceptedPlanGeneration: 3,
          );
        }
        if (call.method == NativeEventJournalClient.methodGetPendingEvents) {
          if (!startupDone) {
            return _batchMap(lastAssignedEventSeq: 0, lastAckedEventSeq: 0);
          }
          return _batchMap(
            lastAssignedEventSeq: 1,
            lastAckedEventSeq: 0,
            events: [
              _planEvent(eventSeq: 1, type: 'boundaryReached'),
            ],
          );
        }
        throw UnimplementedError(call.method);
      });

      final coordinator = AppStateCoordinator(
        store: SharedPrefsAppStateStore(corruptBackend),
        legacyBackend: corruptBackend,
        nativeEventJournalClient: NativeEventJournalClient(channel: channel),
      );
      addTearDown(coordinator.dispose);

      await coordinator.hydrate(settings: manualSettings);
      corruptBackend.data[PersistedAppState.storageKey] = corruptPayload;
      startupDone = true;

      final rollbacks = <bool>[];
      coordinator.addStateListener((state, {required isRollback}) {
        rollbacks.add(isRollback);
      });

      await coordinator.reconcileNativeEvents(
        getSettings: () => manualSettings,
      );
      expect(corruptBackend.data[PersistedAppState.storageKey], corruptPayload);
      expect(coordinator.writeFailureCount, 1);
      expect(coordinator.lastWriteError, isA<StateError>());
      expect(rollbacks, isEmpty);
      expect(ackedSeqs, isEmpty);
    });

    test(
        'local mutation during suspended event retrieval commits immediately and replay observes fresh aggregate',
        () async {
      final backend = _TestBackend({
        PersistedAppState.storageKey: jsonEncode(_pausedPomodoro().toJson()),
      });
      var startupDone = false;
      final batchGate = Completer<void>();

      mockChannel((call) async {
        if (call.method == NativeEventJournalClient.methodGetJournalStatus) {
          return _statusMap(
            lastAssignedEventSeq: startupDone ? 1 : 0,
            lastAckedEventSeq: 0,
            acceptedPlanGeneration: 3,
          );
        }
        if (call.method == NativeEventJournalClient.methodGetPendingEvents) {
          if (!startupDone) {
            return _batchMap(lastAssignedEventSeq: 0, lastAckedEventSeq: 0);
          }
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
          return _ackMap(ackedThroughEventSeq: 1, removedCount: 1);
        }
        throw UnimplementedError(call.method);
      });

      final coordinator = AppStateCoordinator(
        store: SharedPrefsAppStateStore(backend),
        legacyBackend: backend,
        nativeEventJournalClient: NativeEventJournalClient(channel: channel),
      );
      addTearDown(coordinator.dispose);

      await coordinator.hydrate(settings: manualSettings);
      backend.data[PersistedAppState.storageKey] = jsonEncode(
        _runningPomodoro(
          revision: 4,
          sessionStartMs: 100000,
          sessionEndMs: 1600000,
          checkpointMs: 130000,
          tasks: [_makeTask(id: 't1', focusedMs: 10000)],
        ).toJson(),
      );
      startupDone = true;

      final notified = <PersistedAppState>[];
      coordinator.addStateListener((state, {required isRollback}) {
        notified.add(state);
      });

      final reconcileFuture = coordinator.reconcileNativeEvents(
        getSettings: () => manualSettings,
      );
      await _flushAsync();

      // Local mutation commits immediately without waiting on journal channel.
      final localCommitted = await coordinator.commitTasksOnly(
        (current) => [...current.tasks, _makeTask(id: 't2', priority: 1)],
      );
      expect(localCommitted.tasks.map((t) => t.id), ['t1', 't2']);

      batchGate.complete();
      await reconcileFuture;

      // Replay sees the fresh aggregate containing t2 and credits t1.
      final finalState = _readAggregate(backend)!;
      expect(finalState.tasks.map((t) => t.id), ['t1', 't2']);
      expect(finalState.tasks.first.focusedMs, 1510000);
      expect(finalState.timer.isRunning, isFalse);
      expect(notified.last.tasks.map((t) => t.id), ['t1', 't2']);
    });
  });

  group('Stage C4 TaskFlushSpec conservation and stale pause protection', () {
    Future<void> runQueuedBehindReplay({
      required void Function(ProviderContainer container) queueMutation,
      required void Function(PersistedAppState finalState) verify,
      int initialFocusedMs = 10000,
      int mutationClockMs = 200000,
      int sessionStartMs = 100000,
    }) async {
      final clock = _FakeClock();
      final notifications = _FakeNotificationService();
      final backend = _TestBackend();
      final container = await buildRunningContainer(
        clock: clock,
        notifications: notifications,
        backend: backend,
        initialFocusedMs: initialFocusedMs,
        sessionStartMs: sessionStartMs,
      );

      final coordinator = container.read(appStateCoordinatorProvider);
      final replayWriteEntered = Completer<void>();
      final replayWriteRelease = Completer<void>();
      var interceptNextWrite = true;
      backend.beforeWrite = (key, value) async {
        if (!interceptNextWrite) return;
        interceptNextWrite = false;
        replayWriteEntered.complete();
        await replayWriteRelease.future;
      };

      final sessionEndMs = sessionStartMs + 1500000;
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
                  scheduledAtMs: sessionEndMs,
                  occurredAtMs: sessionEndMs,
                ),
              ],
            ),
          NativeEventJournalClient.methodAcknowledgeEvents =>
            _ackMap(ackedThroughEventSeq: 1, removedCount: 1),
          _ => throw UnimplementedError(call.method),
        };
      });

      final reconcileFuture = coordinator.reconcileNativeEvents(
        getSettings: () => manualSettings,
      );
      await replayWriteEntered.future;

      // Queue the stale UI mutation while replay holds the FIFO store lock.
      clock.setMs(mutationClockMs);
      queueMutation(container);

      replayWriteRelease.complete();
      await reconcileFuture;
      await _flushAsync();

      verify(_readAggregate(backend)!);
    }

    test('editTask preserves replay focusedMs and paused 00:00 timer',
        () async {
      await runQueuedBehindReplay(
        queueMutation: (container) {
          container.read(tasksProvider.notifier).editTask('t1', 'Renamed', 30);
        },
        verify: (finalState) {
          final t1 = finalState.tasks.singleWhere((t) => t.id == 't1');
          expect(t1.title, 'Renamed');
          expect(t1.targetMinutes, 30);
          expect(t1.focusedMs, 1510000);
          expect(finalState.timer.isRunning, isFalse);
          expect(finalState.timer.remainingSeconds, 0);
        },
      );
    });

    test('completeTask preserves replay focusedMs and paused 00:00 timer',
        () async {
      await runQueuedBehindReplay(
        queueMutation: (container) {
          container.read(tasksProvider.notifier).completeTask('t1');
        },
        verify: (finalState) {
          final t1 = finalState.tasks.singleWhere((t) => t.id == 't1');
          expect(t1.status, TaskStatus.completed);
          expect(t1.focusedMs, 1510000);
          expect(finalState.timer.isRunning, isFalse);
          expect(finalState.timer.remainingSeconds, 0);
          expect(finalState.activeInterval, isNull);
        },
      );
    });

    test('deleteTask preserves paused 00:00 timer and removes head task',
        () async {
      await runQueuedBehindReplay(
        queueMutation: (container) {
          container.read(tasksProvider.notifier).deleteTask('t1');
        },
        verify: (finalState) {
          expect(finalState.tasks.any((t) => t.id == 't1'), isFalse);
          expect(finalState.timer.isRunning, isFalse);
          expect(finalState.timer.remainingSeconds, 0);
          expect(finalState.activeInterval, isNull);
        },
      );
    });

    test('reorderTasks preserves replay focusedMs and paused 00:00 timer',
        () async {
      await runQueuedBehindReplay(
        queueMutation: (container) {
          container.read(tasksProvider.notifier).reorderTasks(1, 0);
        },
        verify: (finalState) {
          final t1 = finalState.tasks.singleWhere((t) => t.id == 't1');
          final t2 = finalState.tasks.singleWhere((t) => t.id == 't2');
          expect(t2.priority, lessThan(t1.priority));
          expect(t1.focusedMs, 1510000);
          expect(finalState.timer.isRunning, isFalse);
          expect(finalState.timer.remainingSeconds, 0);
        },
      );
    });

    test('moveTaskPriority preserves replay focusedMs and paused 00:00 timer',
        () async {
      await runQueuedBehindReplay(
        queueMutation: (container) {
          container
              .read(tasksProvider.notifier)
              .moveTaskPriority('t2', moveUp: true);
        },
        verify: (finalState) {
          final t1 = finalState.tasks.singleWhere((t) => t.id == 't1');
          final t2 = finalState.tasks.singleWhere((t) => t.id == 't2');
          expect(t2.priority, lessThan(t1.priority));
          expect(t1.focusedMs, 1510000);
          expect(finalState.timer.isRunning, isFalse);
          expect(finalState.timer.remainingSeconds, 0);
        },
      );
    });

    test('checkpointIfDue queued behind replay pause skips write completely',
        () async {
      final clock = _FakeClock();
      final notifications = _FakeNotificationService();
      final backend = _TestBackend();
      final container = await buildRunningContainer(
        clock: clock,
        notifications: notifications,
        backend: backend,
      );

      final coordinator = container.read(appStateCoordinatorProvider);
      final replayWriteEntered = Completer<void>();
      final replayWriteRelease = Completer<void>();
      var interceptNextWrite = true;
      backend.beforeWrite = (key, value) async {
        if (!interceptNextWrite) return;
        interceptNextWrite = false;
        replayWriteEntered.complete();
        await replayWriteRelease.future;
      };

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

      final writesBeforeReplay = backend.writeCount;
      final reconcileFuture = coordinator.reconcileNativeEvents(
        getSettings: () => manualSettings,
      );
      await replayWriteEntered.future;

      clock.setMs(200000);
      container.read(tasksProvider.notifier).checkpointIfDue(maxEndMs: 1600000);

      replayWriteRelease.complete();
      await reconcileFuture;
      await _flushAsync();

      expect(backend.writeCount, writesBeforeReplay + 1);
      expect(_readAggregate(backend)?.timer.isRunning, isFalse);
      expect(_readAggregate(backend)?.tasks.first.focusedMs, 1510000);
    });

    test(
        'stale pause() behind replay preserves replay paused 00:00 timer and credited focus time',
        () async {
      await runQueuedBehindReplay(
        mutationClockMs: 250000,
        queueMutation: (container) {
          container.read(timerProvider.notifier).pause();
        },
        verify: (finalState) {
          final t1 = finalState.tasks.singleWhere((t) => t.id == 't1');
          expect(t1.focusedMs, 1510000);
          expect(finalState.timer.isRunning, isFalse);
          expect(finalState.timer.remainingSeconds, 0);
        },
      );
    });

    test(
        'TaskFlushSpec evaluates from durable activeInterval.anchorMs without double-counting',
        () {
      final durable = _runningPomodoro(
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 160000,
        anchorMs: 160000, // already flushed through 160000
        tasks: [_makeTask(id: 't1', focusedMs: 70000)],
      );

      const spec = TaskFlushSpec(
        expectedTaskId: 't1',
        cutoffMs: 200000,
        keepRunning: true,
        taskTimerMode: TaskTimerMode.timer,
        autoAdvanceTask: false,
      );

      final result = spec.applyTo(durable);
      expect(result.didApply, isTrue);
      // Only credits 200000 - 160000 = 40000ms (not 100000ms from stale anchor).
      expect(result.tasks.single.focusedMs, 110000);
      expect(result.nextInterval?.anchorMs, 200000);
    });
  });

  group('Stage C4 external pause ticker and notification cleanup', () {
    test('TimerEngine.stopTicker cancels periodic timer idempotently', () {
      final clock = _FakeClock();
      var state = const TimerState(
        mode: TimerMode.pomodoro,
        remainingSeconds: 1500,
        running: false,
        cycleCount: 0,
      );
      final timers = <_FakeTimer>[];
      var scheduleCallbacks = 0;

      final engine = TimerEngine(
        clock: clock,
        getTimerState: () => state,
        setTimerState: (next) => state = next,
        getSettings: () => manualSettings,
        onSessionComplete: (_) {},
        onPomodoroTick: (_, _) {},
        onScheduleChanged: (_, _) => scheduleCallbacks++,
        timerFactory: (interval, onTick) {
          final timer = _FakeTimer(onTick);
          timers.add(timer);
          return timer;
        },
      );

      engine.start();
      expect(timers, hasLength(1));
      expect(timers.single.isActive, isTrue);
      expect(scheduleCallbacks, 1);

      engine.stopTicker();
      expect(timers.single.isActive, isFalse);
      // Idempotent and does not fire schedule callbacks.
      engine.stopTicker();
      expect(scheduleCallbacks, 1);
    });

    test(
        'external running->paused cancels scheduled notification once; local pause has no duplicate cancel',
        () async {
      final clock = _FakeClock();
      final notifications = _FakeNotificationService();
      final backend = _TestBackend();
      final container = await buildRunningContainer(
        clock: clock,
        notifications: notifications,
        backend: backend,
      );

      expect(notifications.scheduleCount, 1);
      // buildRunningContainer hydrates a paused pomodoro before calling start(),
      // so Stage D2 queues one cold-start cleanup during initial build.
      final cancelsBeforeReplay = notifications.cancelCount;
      expect(cancelsBeforeReplay, 1);

      // External replay pause.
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

      await container
          .read(appStateCoordinatorProvider)
          .reconcileNativeEvents(getSettings: () => manualSettings);
      await _flushAsync();

      expect(container.read(timerProvider).running, isFalse);
      expect(notifications.cancelCount, cancelsBeforeReplay + 1);

      // Reset back to a full pomodoro, start again, and perform a local pause:
      // cancelScheduled should fire once for reset and once for local pause.
      container.read(timerProvider.notifier).reset();
      await _flushAsync();
      final cancelsAfterReset = notifications.cancelCount;

      container.read(timerProvider.notifier).start();
      await _flushAsync();
      expect(container.read(timerProvider).running, isTrue);

      clock.setMs(120000);
      container.read(timerProvider.notifier).pause();
      await _flushAsync();

      expect(container.read(timerProvider).running, isFalse);
      expect(notifications.cancelCount, cancelsAfterReset + 1);
    });

    test('rollback-to-paused cancels scheduled notification exactly once',
        () async {
      final clock = _FakeClock();
      final notifications = _FakeNotificationService();
      final backend = _TestBackend();
      final container = await buildRunningContainer(
        clock: clock,
        notifications: notifications,
        backend: backend,
      );

      // Pause cleanly first so committed state is paused.
      container.read(timerProvider.notifier).pause();
      await _flushAsync();
      final cancelsAfterPause = notifications.cancelCount;

      // Fail write on start() so coordinator rolls back from running -> paused.
      backend.returnFalseOnWrite = true;
      container.read(timerProvider.notifier).start();
      await _flushAsync();

      expect(container.read(timerProvider).running, isFalse);
      expect(notifications.cancelCount, cancelsAfterPause + 1);
    });
  });

  group('Stage D1 live interruption ownership gate', () {
    test(
        'reconcileNativeEvents rejects unowned, blank-id, inactive, cancelled, mismatched, and pre-start interruptions while advancing watermarks and acking',
        () async {
      final cases = <({
        String label,
        int activeGen,
        int cancelledGen,
        String? planId,
        int? planGen,
        int occurredAtMs,
      })>[
        (
          label: 'null planId and planGeneration',
          activeGen: 5,
          cancelledGen: 4,
          planId: null,
          planGen: null,
          occurredAtMs: 500000,
        ),
        (
          label: 'no active plan generation',
          activeGen: PersistedAppState.noPlanGeneration,
          cancelledGen: 4,
          planId: 'plan-5',
          planGen: 5,
          occurredAtMs: 500000,
        ),
        (
          label: 'cancelled or stale plan generation',
          activeGen: 5,
          cancelledGen: 4,
          planId: 'plan-4',
          planGen: 4,
          occurredAtMs: 500000,
        ),
        (
          label: 'mismatched higher plan generation',
          activeGen: 5,
          cancelledGen: 4,
          planId: 'plan-6',
          planGen: 6,
          occurredAtMs: 500000,
        ),
        (
          label: 'occurred before sessionStartMs',
          activeGen: 5,
          cancelledGen: 4,
          planId: 'plan-5',
          planGen: 5,
          occurredAtMs: 99999,
        ),
      ];

      for (final c in cases) {
        final backend = _TestBackend({
          PersistedAppState.storageKey: jsonEncode(_pausedPomodoro().toJson()),
        });
        var startupDone = false;
        final ackedSeqs = <int>[];
        mockChannel((call) async {
          if (call.method == NativeEventJournalClient.methodGetJournalStatus) {
            return _statusMap(
              lastAssignedEventSeq: startupDone ? 1 : 0,
              lastAckedEventSeq: 0,
              acceptedPlanGeneration: c.planGen ?? 5,
            );
          }
          if (call.method == NativeEventJournalClient.methodGetPendingEvents) {
            if (!startupDone) {
              return _batchMap(lastAssignedEventSeq: 0, lastAckedEventSeq: 0);
            }
            return _batchMap(
              lastAssignedEventSeq: 1,
              lastAckedEventSeq: 0,
              events: [
                _interruptionEvent(
                  eventSeq: 1,
                  type: 'interruptedByReboot',
                  planId: c.planId,
                  planGeneration: c.planGen,
                  occurredAtMs: c.occurredAtMs,
                ),
              ],
            );
          }
          if (call.method ==
              NativeEventJournalClient.methodAcknowledgeEvents) {
            final args = call.arguments as Map<Object?, Object?>;
            ackedSeqs.add(args['throughEventSeq'] as int);
            return _ackMap(ackedThroughEventSeq: 1, removedCount: 1);
          }
          throw UnimplementedError(call.method);
        });

        final coordinator = AppStateCoordinator(
          store: SharedPrefsAppStateStore(backend),
          legacyBackend: backend,
          nativeEventJournalClient: NativeEventJournalClient(channel: channel),
        );
        addTearDown(coordinator.dispose);

        await coordinator.hydrate(settings: manualSettings);
        backend.data[PersistedAppState.storageKey] = jsonEncode(
          _runningPomodoro(
            revision: 4,
            sessionStartMs: 100000,
            sessionEndMs: 1600000,
            checkpointMs: 130000,
            activePlanGeneration: c.activeGen,
            cancelledThroughPlanGeneration: c.cancelledGen,
            tasks: [_makeTask(id: 't1', focusedMs: 5000)],
          ).toJson(),
        );
        startupDone = true;

        await coordinator.reconcileNativeEvents(
          getSettings: () => manualSettings,
        );

        final committed = _readAggregate(backend)!;
        expect(committed.timer.isRunning, isTrue, reason: c.label);
        expect(committed.timer.remainingSeconds, 1470, reason: c.label);
        expect(committed.tasks.single.focusedMs, 5000, reason: c.label);
        expect(committed.activePlanGeneration, c.activeGen, reason: c.label);
        expect(
          committed.cancelledThroughPlanGeneration,
          c.cancelledGen,
          reason: c.label,
        );
        expect(committed.lastTaskEventSeq, 1, reason: c.label);
        expect(committed.lastTimerEventSeq, 1, reason: c.label);
        expect(
          coordinator.lastReplayResult!.entries.single.disposition,
          NativeEventDisposition.skippedUnmatchedOrStale,
          reason: c.label,
        );
        expect(ackedSeqs, [1], reason: c.label);
      }
    });

    test(
        'NativeEventReplayer preserves conservative Stage C cold-start recovery when requireInterruptionOwnership is false',
        () {
      final base = _runningPomodoro(
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 130000,
        activePlanGeneration: 5,
        cancelledThroughPlanGeneration: 4,
        tasks: [_makeTask(id: 't1', focusedMs: 5000)],
      );

      final replay = NativeEventReplayer.replayEvents(
        baseState: base,
        events: const [
          NativeEventRecord(
            schemaVersion: 1,
            eventSeq: 1,
            eventId: 'legacy-reboot-1',
            type: NativeEventType.interruptedByReboot,
            occurredAtMs: 50000, // Pre-start + unowned legacy event
          ),
        ],
        settings: manualSettings,
        // Default is false (Stage C cold-start contract).
      );

      expect(replay.state.timer.isRunning, isFalse);
      expect(replay.effectiveCutoffMs, 100000);
      expect(replay.state.tasks.single.focusedMs, 5000);
      expect(replay.state.timer.remainingSeconds, 1500);
      expect(replay.state.activePlanGeneration,
          PersistedAppState.noPlanGeneration);
      expect(replay.state.cancelledThroughPlanGeneration, 5);
      expect(replay.entries.single.disposition, NativeEventDisposition.applied);
    });

    test(
        'blank planId is rejected by direct live replayer and fails closed at the MethodChannel bridge',
        () async {
      final base = _runningPomodoro(
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 130000,
        activePlanGeneration: 5,
        cancelledThroughPlanGeneration: 4,
        tasks: [_makeTask(id: 't1', focusedMs: 5000)],
      );

      final direct = NativeEventReplayer.replayEvents(
        baseState: base,
        events: const [
          NativeEventRecord(
            schemaVersion: 1,
            eventSeq: 1,
            eventId: 'blank-plan-id-1',
            type: NativeEventType.interruptedByReboot,
            planId: '   ',
            planGeneration: 5,
            occurredAtMs: 500000,
          ),
        ],
        settings: manualSettings,
        requireInterruptionOwnership: true,
      );

      expect(direct.state.timer.isRunning, isTrue);
      expect(direct.state.timer.remainingSeconds, 1470);
      expect(direct.state.tasks.single.focusedMs, 5000);
      expect(direct.state.activePlanGeneration, 5);
      expect(direct.state.lastTaskEventSeq, 1);
      expect(direct.state.lastTimerEventSeq, 1);
      expect(
        direct.entries.single.disposition,
        NativeEventDisposition.skippedUnmatchedOrStale,
      );

      // Over MethodChannel, Stage B rejects malformed blank planId strictly.
      final backend = _TestBackend({
        PersistedAppState.storageKey: jsonEncode(_pausedPomodoro().toJson()),
      });
      var startupDone = false;
      final ackedSeqs = <int>[];
      mockChannel((call) async {
        if (call.method == NativeEventJournalClient.methodGetJournalStatus) {
          return _statusMap(
            lastAssignedEventSeq: startupDone ? 1 : 0,
            lastAckedEventSeq: 0,
            acceptedPlanGeneration: 5,
          );
        }
        if (call.method == NativeEventJournalClient.methodGetPendingEvents) {
          if (!startupDone) {
            return _batchMap(lastAssignedEventSeq: 0, lastAckedEventSeq: 0);
          }
          return _batchMap(
            lastAssignedEventSeq: 1,
            lastAckedEventSeq: 0,
            events: [
              _interruptionEvent(
                eventSeq: 1,
                type: 'interruptedByReboot',
                planId: '   ',
                planGeneration: 5,
                occurredAtMs: 500000,
              ),
            ],
          );
        }
        if (call.method == NativeEventJournalClient.methodAcknowledgeEvents) {
          final args = call.arguments as Map<Object?, Object?>;
          ackedSeqs.add(args['throughEventSeq'] as int);
          return _ackMap(ackedThroughEventSeq: 1, removedCount: 1);
        }
        throw UnimplementedError(call.method);
      });

      final coordinator = AppStateCoordinator(
        store: SharedPrefsAppStateStore(backend),
        legacyBackend: backend,
        nativeEventJournalClient: NativeEventJournalClient(channel: channel),
      );
      addTearDown(coordinator.dispose);

      await coordinator.hydrate(settings: manualSettings);
      backend.data[PersistedAppState.storageKey] = jsonEncode(base.toJson());
      startupDone = true;

      await coordinator.reconcileNativeEvents(
        getSettings: () => manualSettings,
      );

      final committed = _readAggregate(backend)!;
      expect(coordinator.nativeJournalDegraded, isTrue);
      expect(committed.timer.isRunning, isTrue);
      expect(committed.timer.remainingSeconds, 1470);
      expect(committed.tasks.single.focusedMs, 5000);
      expect(committed.activePlanGeneration, 5);
      expect(committed.lastTaskEventSeq, 0);
      expect(committed.lastTimerEventSeq, 0);
      expect(ackedSeqs, isEmpty);
    });
  });
}
