import 'package:flutter_test/flutter_test.dart';
import 'package:tawt/features/settings/domain/settings.dart';
import 'package:tawt/features/tasks/domain/task.dart';
import 'package:tawt/features/timer/domain/timer_mode.dart';
import 'package:tawt/shared/background/native_event_record.dart';
import 'package:tawt/shared/recovery/app_state_recovery.dart';
import 'package:tawt/shared/recovery/native_event_replayer.dart';
import 'package:tawt/shared/recovery/persisted_app_state.dart';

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
  int? anchorMs,
  int cycleCount = 1,
  int activePlanGeneration = 3,
  int cancelledThroughPlanGeneration = 2,
  int lastTaskEventSeq = 0,
  int lastTimerEventSeq = 0,
  List<Task>? tasks,
  TimerMode mode = TimerMode.pomodoro,
}) {
  final taskList = tasks ?? [_makeTask(id: 't1', focusedMs: 10000)];
  final resolvedAnchor = anchorMs ?? sessionStartMs;
  final remaining = AppStateRecoveryResolver.remainingSecondsFromMs(
    sessionEndMs - checkpointMs,
  );
  return PersistedAppState(
    revision: revision,
    checkpointMs: checkpointMs,
    tasks: taskList,
    activeInterval: mode == TimerMode.pomodoro && taskList.isNotEmpty
        ? ActiveIntervalRecord(
            taskId: taskList.first.id,
            anchorMs: resolvedAnchor,
          )
        : null,
    timer: PersistedTimerRecord(
      mode: mode,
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

PersistedAppState _pausedState({
  int revision = 5,
  TimerMode mode = TimerMode.pomodoro,
  int cycleCount = 1,
  int remainingSeconds = 600,
  int activePlanGeneration = 3,
  int cancelledThroughPlanGeneration = 2,
  int lastTaskEventSeq = 0,
  int lastTimerEventSeq = 0,
  List<Task>? tasks,
}) {
  return PersistedAppState(
    revision: revision,
    checkpointMs: null,
    tasks: tasks ?? [_makeTask(id: 't1', focusedMs: 40000)],
    activeInterval: null,
    timer: PersistedTimerRecord(
      mode: mode,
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

NativeEventRecord _deterministicEvent({
  required int eventSeq,
  required NativeEventType type,
  String? eventId,
  String planId = 'plan-1',
  int planGeneration = 3,
  String? segmentId,
  int segmentIndex = 0,
  TimerMode expectedMode = TimerMode.pomodoro,
  int expectedCycleCount = 1,
  int? scheduledAtMs = 1600000,
  int occurredAtMs = 1600000,
  int schemaVersion = 1,
}) {
  return NativeEventRecord(
    schemaVersion: schemaVersion,
    eventSeq: eventSeq,
    eventId: eventId ?? 'evt-$eventSeq',
    type: type,
    planId: planId,
    planGeneration: planGeneration,
    segmentId: segmentId ?? '$planId:$segmentIndex',
    segmentIndex: segmentIndex,
    expectedMode: expectedMode,
    expectedCycleCount: expectedCycleCount,
    scheduledAtMs: scheduledAtMs,
    occurredAtMs: occurredAtMs,
  );
}

NativeEventRecord _interruptionEvent({
  required int eventSeq,
  NativeEventType type = NativeEventType.interruptedByReboot,
  String? eventId,
  required int occurredAtMs,
  int schemaVersion = 1,
}) {
  return NativeEventRecord(
    schemaVersion: schemaVersion,
    eventSeq: eventSeq,
    eventId: eventId ?? 'int-$eventSeq',
    type: type,
    occurredAtMs: occurredAtMs,
  );
}

void main() {
  const manualSettings = Settings(
    pomodoroLength: 25,
    shortBreakLength: 10, // Intentionally non-default to detect live-Settings leaks
    longBreakLength: 30,
    longBreakInterval: 1,
    taskTimerMode: TaskTimerMode.timer,
    autoAdvanceTask: false,
  );

  group('Exact segment-0 boundary ownership and mismatches', () {
    test('exact segment-0 boundaryReached flushes Pomodoro tasks to sessionEndMs and pauses at 00:00', () {
      final base = _runningPomodoro(
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 130000,
        tasks: [_makeTask(id: 't1', focusedMs: 10000)],
      );

      final result = NativeEventReplayer.replayEvents(
        baseState: base,
        events: [
          _deterministicEvent(
            eventSeq: 1,
            type: NativeEventType.boundaryReached,
            planGeneration: 3,
            segmentIndex: 0,
            expectedMode: TimerMode.pomodoro,
            expectedCycleCount: 1,
            scheduledAtMs: 1600000,
          ),
        ],
        settings: manualSettings,
      );

      expect(result.didApplyStateEvent, isTrue);
      expect(result.effectiveCutoffMs, 1600000);
      expect(result.state.timer.isRunning, isFalse);
      expect(result.state.timer.mode, TimerMode.pomodoro);
      expect(result.state.timer.cycleCount, 1);
      expect(result.state.timer.remainingSeconds, 0);
      expect(result.state.checkpointMs, isNull);
      expect(result.state.activeInterval, isNull);
      expect(result.state.tasks.single.focusedMs, 1510000); // 10s + 1500s
      expect(result.state.activePlanGeneration, 3);
      expect(result.state.cancelledThroughPlanGeneration, 2);
      expect(result.state.lastTaskEventSeq, 1);
      expect(result.state.lastTimerEventSeq, 1);
      expect(result.ackableEventSeq, 1);
      expect(result.entries.single.disposition, NativeEventDisposition.applied);
      expect(result.state.revision, base.revision); // Store assigns revision.
    });

    test('rejects later segment boundaries, wrong generation, mode, cycleCount, and timestamp mismatches without clamping', () {
      final base = _runningPomodoro(
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 130000,
        cycleCount: 1,
        activePlanGeneration: 3,
        cancelledThroughPlanGeneration: 2,
      );

      final mismatches = <String, NativeEventRecord>{
        'later segmentIndex 1': _deterministicEvent(
          eventSeq: 1,
          type: NativeEventType.boundaryReached,
          segmentIndex: 1,
        ),
        'later segmentIndex 2 same mode/cycle': _deterministicEvent(
          eventSeq: 1,
          type: NativeEventType.boundaryReached,
          segmentIndex: 2,
          expectedMode: TimerMode.pomodoro,
          expectedCycleCount: 1,
        ),
        'stale planGeneration < active': _deterministicEvent(
          eventSeq: 1,
          type: NativeEventType.boundaryReached,
          planGeneration: 2,
        ),
        'future planGeneration > active': _deterministicEvent(
          eventSeq: 1,
          type: NativeEventType.boundaryReached,
          planGeneration: 4,
        ),
        'wrong expectedMode': _deterministicEvent(
          eventSeq: 1,
          type: NativeEventType.boundaryReached,
          expectedMode: TimerMode.shortBreak,
        ),
        'wrong expectedCycleCount': _deterministicEvent(
          eventSeq: 1,
          type: NativeEventType.boundaryReached,
          expectedCycleCount: 2,
        ),
        'scheduledAtMs after sessionEndMs (never clamped)': _deterministicEvent(
          eventSeq: 1,
          type: NativeEventType.boundaryReached,
          scheduledAtMs: 1660000,
        ),
        'scheduledAtMs before sessionEndMs': _deterministicEvent(
          eventSeq: 1,
          type: NativeEventType.boundaryReached,
          scheduledAtMs: 1540000,
        ),
        'missing scheduledAtMs': _deterministicEvent(
          eventSeq: 1,
          type: NativeEventType.boundaryReached,
          scheduledAtMs: null,
        ),
        'negative scheduledAtMs': _deterministicEvent(
          eventSeq: 1,
          type: NativeEventType.boundaryReached,
          scheduledAtMs: -1,
        ),
      };

      for (final entry in mismatches.entries) {
        final res = NativeEventReplayer.replayEvents(
          baseState: base,
          events: [entry.value],
          settings: manualSettings,
        );
        expect(
          res.didApplyStateEvent,
          isFalse,
          reason: '${entry.key} must not mutate domain state',
        );
        expect(
          res.state.timer,
          base.timer,
          reason: '${entry.key} must leave timer unchanged',
        );
        expect(
          res.state.tasks,
          base.tasks,
          reason: '${entry.key} must leave tasks unchanged',
        );
        expect(
          res.state.activePlanGeneration,
          base.activePlanGeneration,
          reason: '${entry.key} must preserve activePlanGeneration',
        );
        expect(
          res.state.cancelledThroughPlanGeneration,
          base.cancelledThroughPlanGeneration,
          reason: '${entry.key} must preserve cancelledThroughPlanGeneration',
        );
        expect(res.state.lastTaskEventSeq, 1);
        expect(res.state.lastTimerEventSeq, 1);
        expect(
          res.entries.single.disposition,
          NativeEventDisposition.skippedUnmatchedOrStale,
        );
      }
    });

    test('boundaryReached after timer is already paused does not mutate state and advances watermarks', () {
      final base = _pausedState(
        activePlanGeneration: 3,
        cancelledThroughPlanGeneration: 2,
        remainingSeconds: 450,
      );

      final res = NativeEventReplayer.replayEvents(
        baseState: base,
        events: [
          _deterministicEvent(
            eventSeq: 5,
            type: NativeEventType.boundaryReached,
            planGeneration: 3,
            segmentIndex: 0,
            scheduledAtMs: 1600000,
          ),
        ],
        settings: manualSettings,
      );

      expect(res.didApplyStateEvent, isFalse);
      expect(res.state.timer, base.timer);
      expect(res.state.tasks, base.tasks);
      expect(res.state.lastTaskEventSeq, 5);
      expect(res.state.lastTimerEventSeq, 5);
      expect(
        res.entries.single.disposition,
        NativeEventDisposition.skippedUnmatchedOrStale,
      );
    });

    test('boundaryReached with anchorMs > sessionEndMs credits zero negative/extra focus time and pauses at 00:00', () {
      final base = _runningPomodoro(
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 1605000,
        anchorMs: 1602000,
        tasks: [_makeTask(id: 't1', focusedMs: 50000)],
      );

      final res = NativeEventReplayer.replayEvents(
        baseState: base,
        events: [
          _deterministicEvent(
            eventSeq: 1,
            type: NativeEventType.boundaryReached,
            scheduledAtMs: 1600000,
          ),
        ],
        settings: manualSettings,
      );

      expect(res.effectiveCutoffMs, 1600000);
      expect(res.state.tasks.single.focusedMs, 50000);
      expect(res.state.timer.isRunning, isFalse);
      expect(res.state.timer.remainingSeconds, 0);
    });
  });

  group('planExhausted terminal semantics', () {
    test('single-segment boundaryReached + planExhausted flushes once, stays at seg-0 00:00, and closes generation', () {
      final base = _runningPomodoro(
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 130000,
        cycleCount: 1,
        activePlanGeneration: 3,
        cancelledThroughPlanGeneration: 2,
        tasks: [_makeTask(id: 't1', focusedMs: 5000)],
      );

      final res = NativeEventReplayer.replayEvents(
        baseState: base,
        events: [
          _deterministicEvent(
            eventSeq: 1,
            type: NativeEventType.boundaryReached,
            planGeneration: 3,
            segmentIndex: 0,
            expectedMode: TimerMode.pomodoro,
            expectedCycleCount: 1,
            scheduledAtMs: 1600000,
          ),
          _deterministicEvent(
            eventSeq: 2,
            type: NativeEventType.planExhausted,
            planGeneration: 3,
            segmentIndex: 0,
            expectedMode: TimerMode.pomodoro,
            expectedCycleCount: 1,
            scheduledAtMs: 1600000,
          ),
        ],
        settings: manualSettings,
      );

      expect(res.state.timer.isRunning, isFalse);
      expect(res.state.timer.mode, TimerMode.pomodoro);
      expect(res.state.timer.cycleCount, 1);
      expect(res.state.timer.remainingSeconds, 0);
      expect(res.state.tasks.single.focusedMs, 1505000); // Flushed once
      expect(res.state.activePlanGeneration, -1);
      expect(res.state.cancelledThroughPlanGeneration, 3);
      expect(res.state.lastTaskEventSeq, 2);
      expect(res.state.lastTimerEventSeq, 2);
      expect(res.ackableEventSeq, 2);
    });

    test('multi-segment planExhausted closes generation without jumping timer to later segment mode/cycle', () {
      final base = _runningPomodoro(
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 130000,
        mode: TimerMode.pomodoro,
        cycleCount: 1,
        activePlanGeneration: 4,
        cancelledThroughPlanGeneration: 3,
        tasks: [_makeTask(id: 't1', focusedMs: 0)],
      );

      final res = NativeEventReplayer.replayEvents(
        baseState: base,
        events: [
          _deterministicEvent(
            eventSeq: 1,
            type: NativeEventType.boundaryReached,
            planGeneration: 4,
            segmentIndex: 0,
            expectedMode: TimerMode.pomodoro,
            expectedCycleCount: 1,
            scheduledAtMs: 1600000,
          ),
          _deterministicEvent(
            eventSeq: 2,
            type: NativeEventType.boundaryReached,
            planGeneration: 4,
            segmentIndex: 1,
            expectedMode: TimerMode.shortBreak,
            expectedCycleCount: 1,
            scheduledAtMs: 1900000,
          ),
          _deterministicEvent(
            eventSeq: 3,
            type: NativeEventType.planExhausted,
            planGeneration: 4,
            segmentIndex: 2,
            expectedMode: TimerMode.longBreak,
            expectedCycleCount: 3,
            scheduledAtMs: 2500000,
          ),
        ],
        settings: manualSettings,
      );

      expect(res.state.timer.isRunning, isFalse);
      expect(res.state.timer.mode, TimerMode.pomodoro);
      expect(res.state.timer.cycleCount, 1);
      expect(res.state.timer.remainingSeconds, 0);
      expect(res.state.tasks.single.focusedMs, 1500000); // Segment 0 only
      expect(res.state.activePlanGeneration, -1);
      expect(res.state.cancelledThroughPlanGeneration, 4);
      expect(res.state.lastTaskEventSeq, 3);
      expect(res.state.lastTimerEventSeq, 3);
      expect(
        res.entries[1].disposition,
        NativeEventDisposition.skippedUnmatchedOrStale,
      );
      expect(res.entries[2].appliedTaskDomain, isFalse);
      expect(res.entries[2].appliedTimerDomain, isFalse);
      expect(res.entries[2].disposition, NativeEventDisposition.applied);
    });

    test('stale planExhausted after interruption or cancellation does not mutate state', () {
      final base = _runningPomodoro(
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 130000,
        activePlanGeneration: 3,
        cancelledThroughPlanGeneration: 2,
        tasks: [_makeTask(id: 't1', focusedMs: 0)],
      );

      final res = NativeEventReplayer.replayEvents(
        baseState: base,
        events: [
          _interruptionEvent(
            eventSeq: 1,
            type: NativeEventType.interruptedByReboot,
            occurredAtMs: 400000, // 300s elapsed
          ),
          _deterministicEvent(
            eventSeq: 2,
            type: NativeEventType.planExhausted,
            planGeneration: 3,
            segmentIndex: 0,
            expectedMode: TimerMode.pomodoro,
            expectedCycleCount: 1,
            scheduledAtMs: 1600000,
          ),
        ],
        settings: manualSettings,
      );

      expect(res.state.timer.remainingSeconds, 1200); // Kept interruption state, not 0
      expect(res.state.tasks.single.focusedMs, 300000);
      expect(res.state.activePlanGeneration, -1);
      expect(res.state.cancelledThroughPlanGeneration, 3);
      expect(res.state.lastTaskEventSeq, 2);
      expect(res.state.lastTimerEventSeq, 2);
      expect(
        res.entries[1].disposition,
        NativeEventDisposition.skippedUnmatchedOrStale,
      );
    });
  });

  group('Diagnostic-only transitionExecuted', () {
    test('transitionExecuted performs zero timer, task, or generation mutation in any order or with gaps', () {
      final base = _runningPomodoro(
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 130000,
        activePlanGeneration: 3,
        cancelledThroughPlanGeneration: 2,
        tasks: [_makeTask(id: 't1', focusedMs: 5000)],
      );

      final boundaryOnly = NativeEventReplayer.replayEvents(
        baseState: base,
        events: [
          _deterministicEvent(
            eventSeq: 1,
            type: NativeEventType.boundaryReached,
            segmentIndex: 0,
            scheduledAtMs: 1600000,
          ),
        ],
        settings: manualSettings,
      );

      final withDiagnostics = NativeEventReplayer.replayEvents(
        baseState: base,
        events: [
          _deterministicEvent(
            eventSeq: 1,
            type: NativeEventType.transitionExecuted,
            segmentIndex: 2, // Gap allowed by Stage B
            scheduledAtMs: 2500000,
          ),
          _deterministicEvent(
            eventSeq: 2,
            type: NativeEventType.boundaryReached,
            segmentIndex: 0,
            scheduledAtMs: 1600000,
          ),
          _deterministicEvent(
            eventSeq: 3,
            type: NativeEventType.transitionExecuted,
            segmentIndex: 3,
            planGeneration: 1, // Stale diagnostic
            scheduledAtMs: 3000000,
          ),
        ],
        settings: manualSettings,
      );

      expect(withDiagnostics.state.timer, boundaryOnly.state.timer);
      expect(withDiagnostics.state.tasks, boundaryOnly.state.tasks);
      expect(
        withDiagnostics.state.activePlanGeneration,
        boundaryOnly.state.activePlanGeneration,
      );
      expect(
        withDiagnostics.state.cancelledThroughPlanGeneration,
        boundaryOnly.state.cancelledThroughPlanGeneration,
      );
      expect(withDiagnostics.state.lastTaskEventSeq, 3);
      expect(withDiagnostics.state.lastTimerEventSeq, 3);
      expect(withDiagnostics.diagnosticEvents.length, 2);
      expect(
        withDiagnostics.entries[0].disposition,
        NativeEventDisposition.diagnosticOnly,
      );
      expect(
        withDiagnostics.entries[2].disposition,
        NativeEventDisposition.diagnosticOnly,
      );
    });

    test('standalone transitionExecuted on running aggregate leaves domains untouched until optional cold-start pause', () {
      final base = _runningPomodoro(
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 130000,
        tasks: [_makeTask(id: 't1', focusedMs: 10000)],
      );

      final noFinalPause = NativeEventReplayer.replayEvents(
        baseState: base,
        events: [
          _deterministicEvent(
            eventSeq: 1,
            type: NativeEventType.transitionExecuted,
            segmentIndex: 0,
            scheduledAtMs: 1600000,
          ),
        ],
        settings: manualSettings,
        requireFinalPausedIfRunning: false,
      );

      expect(noFinalPause.didApplyStateEvent, isFalse);
      expect(noFinalPause.appliedConservativePause, isFalse);
      expect(noFinalPause.state.timer.isRunning, isTrue);
      expect(noFinalPause.state.tasks.single.focusedMs, 10000);
      expect(noFinalPause.state.lastTaskEventSeq, 1);
      expect(noFinalPause.state.lastTimerEventSeq, 1);

      final withFinalPause = NativeEventReplayer.replayEvents(
        baseState: base,
        events: [
          _deterministicEvent(
            eventSeq: 1,
            type: NativeEventType.transitionExecuted,
            segmentIndex: 0,
            scheduledAtMs: 1600000,
          ),
        ],
        settings: manualSettings,
        requireFinalPausedIfRunning: true,
      );

      expect(withFinalPause.didApplyStateEvent, isFalse);
      expect(withFinalPause.appliedConservativePause, isTrue);
      expect(withFinalPause.effectiveCutoffMs, 130000); // min(checkpointMs, sessionEndMs)
      expect(withFinalPause.state.timer.isRunning, isFalse);
      expect(withFinalPause.state.timer.remainingSeconds, 1470);
      expect(withFinalPause.state.tasks.single.focusedMs, 40000); // 10s + 30s
      expect(withFinalPause.state.activePlanGeneration, 3);
      expect(withFinalPause.state.cancelledThroughPlanGeneration, 2);
      expect(withFinalPause.state.lastTaskEventSeq, 1);
      expect(withFinalPause.state.lastTimerEventSeq, 1);
    });
  });

  group('Interruption event clamping and shared cutoffs', () {
    test('clamps before, within, and after session window for all interruption types', () {
      final base = _runningPomodoro(
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 130000,
        activePlanGeneration: 5,
        cancelledThroughPlanGeneration: 4,
        tasks: [_makeTask(id: 't1', focusedMs: 10000)],
      );

      // Before sessionStartMs -> clamped to sessionStartMs
      final before = NativeEventReplayer.replayEvents(
        baseState: base,
        events: [
          _interruptionEvent(
            eventSeq: 1,
            type: NativeEventType.interruptedByReboot,
            occurredAtMs: 50000,
          ),
        ],
        settings: manualSettings,
      );
      expect(before.effectiveCutoffMs, 100000);
      expect(before.state.tasks.single.focusedMs, 10000);
      expect(before.state.timer.remainingSeconds, 1500);
      expect(before.state.timer.isRunning, isFalse);
      expect(before.state.activePlanGeneration, -1);
      expect(before.state.cancelledThroughPlanGeneration, 5);

      // Within session window -> exact shared cutoff
      final during = NativeEventReplayer.replayEvents(
        baseState: base,
        events: [
          _interruptionEvent(
            eventSeq: 1,
            type: NativeEventType.interruptedByTaskRemoved,
            occurredAtMs: 700000, // 600s after start
          ),
        ],
        settings: manualSettings,
      );
      expect(during.effectiveCutoffMs, 700000);
      expect(during.state.tasks.single.focusedMs, 610000); // 10s + 600s
      expect(during.state.timer.remainingSeconds, 900);
      expect(during.state.timer.isRunning, isFalse);
      expect(during.state.activePlanGeneration, -1);
      expect(during.state.cancelledThroughPlanGeneration, 5);

      // After sessionEndMs -> clamped to sessionEndMs
      final after = NativeEventReplayer.replayEvents(
        baseState: base,
        events: [
          _interruptionEvent(
            eventSeq: 1,
            type: NativeEventType.alarmPermissionLost,
            occurredAtMs: 9000000,
          ),
        ],
        settings: manualSettings,
      );
      expect(after.effectiveCutoffMs, 1600000);
      expect(after.state.tasks.single.focusedMs, 1510000); // 10s + 1500s
      expect(after.state.timer.remainingSeconds, 0);
      expect(after.state.timer.isRunning, isFalse);
      expect(after.state.activePlanGeneration, -1);
      expect(after.state.cancelledThroughPlanGeneration, 5);
    });

    test('clamps anchorMs > sessionEndMs safely without crediting past sessionEndMs', () {
      final base = _runningPomodoro(
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 1650000,
        anchorMs: 1620000,
        tasks: [_makeTask(id: 't1', focusedMs: 25000)],
      );

      final res = NativeEventReplayer.replayEvents(
        baseState: base,
        events: [
          _interruptionEvent(
            eventSeq: 1,
            occurredAtMs: 1700000,
          ),
        ],
        settings: manualSettings,
      );

      expect(res.effectiveCutoffMs, 1600000);
      expect(res.state.tasks.single.focusedMs, 25000); // Zero delta
      expect(res.state.timer.remainingSeconds, 0);
      expect(res.state.timer.isRunning, isFalse);
    });

    test('backwards clock jump (sessionStartMs <= occurredAtMs < anchorMs) accrues zero negative task time', () {
      final base = _runningPomodoro(
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 500000,
        anchorMs: 400000,
        tasks: [_makeTask(id: 't1', focusedMs: 75000)],
      );

      final res = NativeEventReplayer.replayEvents(
        baseState: base,
        events: [
          _interruptionEvent(
            eventSeq: 1,
            occurredAtMs: 250000,
          ),
        ],
        settings: manualSettings,
      );

      expect(res.effectiveCutoffMs, 250000);
      expect(res.state.tasks.single.focusedMs, 75000);
      expect(res.state.timer.remainingSeconds, 1350);
      expect(res.state.timer.isRunning, isFalse);
    });

    test('interruption on already-paused state consumes event without domain mutation', () {
      final base = _pausedState(
        activePlanGeneration: -1,
        cancelledThroughPlanGeneration: 4,
        remainingSeconds: 800,
      );

      final res = NativeEventReplayer.replayEvents(
        baseState: base,
        events: [
          _interruptionEvent(
            eventSeq: 7,
            occurredAtMs: 500000,
          ),
        ],
        settings: manualSettings,
      );

      expect(res.didApplyStateEvent, isFalse);
      expect(res.state.timer, base.timer);
      expect(res.state.tasks, base.tasks);
      expect(res.state.lastTaskEventSeq, 7);
      expect(res.state.lastTimerEventSeq, 7);
      expect(
        res.entries.single.disposition,
        NativeEventDisposition.skippedUnmatchedOrStale,
      );
    });
  });

  group('Independent watermarks, duplicates, ordering, and invalid payloads', () {
    test('skewed watermarks skip task double-application and advance only lagging domain', () {
      final base = _runningPomodoro(
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 130000,
        lastTaskEventSeq: 5,
        lastTimerEventSeq: 3,
        tasks: [_makeTask(id: 't1', focusedMs: 99999)],
      );

      final res = NativeEventReplayer.replayEvents(
        baseState: base,
        events: [
          _deterministicEvent(
            eventSeq: 3,
            type: NativeEventType.transitionExecuted,
            segmentIndex: 0,
          ),
          _deterministicEvent(
            eventSeq: 4,
            type: NativeEventType.transitionExecuted,
            segmentIndex: 1,
          ),
          _deterministicEvent(
            eventSeq: 5,
            type: NativeEventType.boundaryReached,
            segmentIndex: 0,
            scheduledAtMs: 1600000,
          ),
        ],
        settings: manualSettings,
      );

      // Event 3 already applied to both domains
      expect(
        res.entries[0].disposition,
        NativeEventDisposition.skippedAlreadyApplied,
      );
      // Event 5 skips task accounting (already at 5) and applies timer pause only
      expect(res.entries[2].appliedTaskDomain, isFalse);
      expect(res.entries[2].appliedTimerDomain, isTrue);
      expect(res.state.tasks.single.focusedMs, 99999);
      expect(res.state.timer.isRunning, isFalse);
      expect(res.state.timer.remainingSeconds, 0);
      expect(res.state.lastTaskEventSeq, 5);
      expect(res.state.lastTimerEventSeq, 5);
      expect(res.ackableEventSeq, 5);
    });

    test('reconciles native acceptedPlanGeneration floor when requested for fresh/migrated/corrupt state', () {
      final base = PersistedAppState.initial(pomodoroMinutes: 25);

      final res = NativeEventReplayer.replayEvents(
        baseState: base,
        events: const <NativeEventRecord>[],
        settings: manualSettings,
        nativeAcceptedPlanGeneration: 7,
        reconcilePlanGenerationFloor: true,
      );

      expect(res.observedNativePlanGeneration, 7);
      expect(res.state.activePlanGeneration, -1);
      expect(res.state.cancelledThroughPlanGeneration, 7);
      expect(res.state.highestKnownPlanGeneration, 7);
    });

    test('skips invalid event envelopes without advancing watermarks and rejects non-ascending sequences', () {
      final base = _runningPomodoro(
        lastTaskEventSeq: 2,
        lastTimerEventSeq: 2,
      );

      final invalidEnvelopeResult = NativeEventReplayer.replayEvents(
        baseState: base,
        events: [
          _interruptionEvent(
            eventSeq: 0,
            occurredAtMs: 200000,
          ),
          _interruptionEvent(
            eventSeq: 3,
            eventId: '   ',
            occurredAtMs: 200000,
          ),
          _interruptionEvent(
            eventSeq: 4,
            schemaVersion: 99,
            occurredAtMs: 200000,
          ),
          _interruptionEvent(
            eventSeq: 5,
            occurredAtMs: -1,
          ),
        ],
        settings: manualSettings,
      );

      expect(invalidEnvelopeResult.didApplyStateEvent, isFalse);
      expect(invalidEnvelopeResult.state, base);
      expect(invalidEnvelopeResult.state.lastTaskEventSeq, 2);
      expect(invalidEnvelopeResult.state.lastTimerEventSeq, 2);
      expect(
        invalidEnvelopeResult.entries.every(
          (e) => e.disposition == NativeEventDisposition.skippedInvalidEvent,
        ),
        isTrue,
      );

      expect(
        () => NativeEventReplayer.replayEvents(
          baseState: base,
          events: [
            _interruptionEvent(eventSeq: 4, occurredAtMs: 200000),
            _interruptionEvent(eventSeq: 4, occurredAtMs: 210000),
          ],
          settings: manualSettings,
        ),
        throwsArgumentError,
      );
      expect(
        () => NativeEventReplayer.replayEvents(
          baseState: base,
          events: [
            _interruptionEvent(eventSeq: 5, occurredAtMs: 200000),
            _interruptionEvent(eventSeq: 4, occurredAtMs: 210000),
          ],
          settings: manualSettings,
        ),
        throwsArgumentError,
      );
    });
  });

  group('Focused C2 correction: independent watermark recovery & planExhausted bounds', () {
    test('contradictory timer watermark ahead of task watermark while exact segment 0 is still running fails conservatively', () {
      // Unreachable from valid NativeEventReplayer transitions because applying
      // a boundary to the timer domain always pauses it and clears session
      // timestamps/activeInterval. If encountered via skew/corruption, replay
      // must skip mutation rather than crediting task time on a contradictory
      // state, advance lastTaskEventSeq, and stay idempotent on replay.
      final base = _runningPomodoro(
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 130000,
        lastTaskEventSeq: 3,
        lastTimerEventSeq: 5,
        tasks: [_makeTask(id: 't1', focusedMs: 10000)],
      );
      final boundary = _deterministicEvent(
        eventSeq: 5,
        type: NativeEventType.boundaryReached,
        planGeneration: 3,
        segmentIndex: 0,
        expectedMode: TimerMode.pomodoro,
        expectedCycleCount: 1,
        scheduledAtMs: 1600000,
      );

      final firstBoundary = NativeEventReplayer.replayEvents(
        baseState: base,
        events: [boundary],
        settings: manualSettings,
      );
      expect(firstBoundary.didApplyStateEvent, isFalse);
      expect(firstBoundary.effectiveCutoffMs, isNull);
      expect(
        firstBoundary.entries.single.disposition,
        NativeEventDisposition.skippedUnmatchedOrStale,
      );
      expect(firstBoundary.entries.single.appliedTaskDomain, isFalse);
      expect(firstBoundary.entries.single.appliedTimerDomain, isFalse);
      expect(firstBoundary.entries.single.reason, contains('Contradictory state'));
      expect(firstBoundary.state.tasks, base.tasks);
      expect(firstBoundary.state.activeInterval, base.activeInterval);
      expect(firstBoundary.state.timer, base.timer);
      expect(firstBoundary.state.activePlanGeneration, 3);
      expect(firstBoundary.state.lastTaskEventSeq, 5);
      expect(firstBoundary.state.lastTimerEventSeq, 5);
      expect(firstBoundary.ackableEventSeq, 5);

      final secondBoundary = NativeEventReplayer.replayEvents(
        baseState: firstBoundary.state,
        events: [boundary],
        settings: manualSettings,
      );
      expect(secondBoundary.changed, isFalse);
      expect(secondBoundary.state, firstBoundary.state);
      expect(
        secondBoundary.entries.single.disposition,
        NativeEventDisposition.skippedAlreadyApplied,
      );

      final exhausted = _deterministicEvent(
        eventSeq: 5,
        type: NativeEventType.planExhausted,
        planGeneration: 3,
        segmentIndex: 0,
        expectedMode: TimerMode.pomodoro,
        expectedCycleCount: 1,
        scheduledAtMs: 1600000,
      );
      final exhaustedResult = NativeEventReplayer.replayEvents(
        baseState: base,
        events: [exhausted],
        settings: manualSettings,
      );
      expect(exhaustedResult.didApplyStateEvent, isFalse);
      expect(exhaustedResult.state.tasks, base.tasks);
      expect(exhaustedResult.state.activeInterval, base.activeInterval);
      expect(exhaustedResult.state.timer, base.timer);
      expect(exhaustedResult.state.activePlanGeneration, 3);
      expect(exhaustedResult.state.cancelledThroughPlanGeneration, 2);
      expect(exhaustedResult.state.lastTaskEventSeq, 5);
      expect(exhaustedResult.state.lastTimerEventSeq, 5);
      expect(exhaustedResult.ackableEventSeq, 5);
      expect(
        exhaustedResult.entries.single.disposition,
        NativeEventDisposition.skippedUnmatchedOrStale,
      );
      expect(
        exhaustedResult.entries.single.reason,
        contains('Contradictory state'),
      );
    });

    test('task watermark ahead of timer watermark pauses timer without double-counting tasks and is idempotent', () {
      final base = _runningPomodoro(
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 130000,
        lastTaskEventSeq: 5,
        lastTimerEventSeq: 3,
        tasks: [_makeTask(id: 't1', focusedMs: 1510000)],
      );
      final event = _deterministicEvent(
        eventSeq: 5,
        type: NativeEventType.boundaryReached,
        planGeneration: 3,
        segmentIndex: 0,
        expectedMode: TimerMode.pomodoro,
        expectedCycleCount: 1,
        scheduledAtMs: 1600000,
      );

      final first = NativeEventReplayer.replayEvents(
        baseState: base,
        events: [event],
        settings: manualSettings,
      );

      expect(first.changed, isTrue);
      expect(first.didApplyStateEvent, isTrue);
      expect(first.effectiveCutoffMs, 1600000);
      expect(first.entries.single.disposition, NativeEventDisposition.applied);
      expect(first.entries.single.appliedTaskDomain, isFalse);
      expect(first.entries.single.appliedTimerDomain, isTrue);
      // Task focus time untouched (no double-counting).
      expect(first.state.tasks.single.focusedMs, 1510000);
      expect(first.state.activeInterval, isNull);
      expect(first.state.checkpointMs, isNull);
      expect(first.state.timer.isRunning, isFalse);
      expect(first.state.timer.remainingSeconds, 0);
      expect(first.state.timer.mode, TimerMode.pomodoro);
      expect(first.state.timer.cycleCount, 1);
      expect(first.state.lastTaskEventSeq, 5);
      expect(first.state.lastTimerEventSeq, 5);
      expect(first.ackableEventSeq, 5);
      expect(PersistedAppState.validate(first.state), isNull);

      final second = NativeEventReplayer.replayEvents(
        baseState: first.state,
        events: [event],
        settings: manualSettings,
      );
      expect(second.changed, isFalse);
      expect(second.didApplyStateEvent, isFalse);
      expect(second.state, first.state);
      expect(
        second.entries.single.disposition,
        NativeEventDisposition.skippedAlreadyApplied,
      );
      expect(second.entries.single.appliedTaskDomain, isFalse);
      expect(second.entries.single.appliedTimerDomain, isFalse);

      // Realistic variant where the task domain already cleared activeInterval.
      final clearedIntervalBase = base.copyWith(activeInterval: () => null);
      expect(PersistedAppState.validate(clearedIntervalBase), isNull);
      final clearedIntervalResult = NativeEventReplayer.replayEvents(
        baseState: clearedIntervalBase,
        events: [event],
        settings: manualSettings,
      );
      expect(clearedIntervalResult.entries.single.appliedTaskDomain, isFalse);
      expect(clearedIntervalResult.entries.single.appliedTimerDomain, isTrue);
      expect(clearedIntervalResult.state.tasks.single.focusedMs, 1510000);
      expect(clearedIntervalResult.state.timer.isRunning, isFalse);
      expect(clearedIntervalResult.state.timer.remainingSeconds, 0);
      expect(clearedIntervalResult.state.lastTaskEventSeq, 5);
      expect(clearedIntervalResult.state.lastTimerEventSeq, 5);
      expect(clearedIntervalResult.ackableEventSeq, 5);
    });

    test('unprovable task cutoff after timer already paused fails conservatively without guessing focus time', () {
      final paused = _pausedState(
        mode: TimerMode.pomodoro,
        cycleCount: 1,
        remainingSeconds: 0,
        activePlanGeneration: 3,
        cancelledThroughPlanGeneration: 2,
        lastTaskEventSeq: 3,
        lastTimerEventSeq: 5,
        tasks: [_makeTask(id: 't1', focusedMs: 40000)],
      );

      final boundary = _deterministicEvent(
        eventSeq: 5,
        type: NativeEventType.boundaryReached,
        planGeneration: 3,
        segmentIndex: 0,
        expectedMode: TimerMode.pomodoro,
        expectedCycleCount: 1,
        scheduledAtMs: 1600000,
      );
      final boundaryResult = NativeEventReplayer.replayEvents(
        baseState: paused,
        events: [boundary],
        settings: manualSettings,
      );
      expect(boundaryResult.didApplyStateEvent, isFalse);
      expect(boundaryResult.effectiveCutoffMs, isNull);
      expect(boundaryResult.state.tasks, paused.tasks);
      expect(boundaryResult.state.timer, paused.timer);
      expect(boundaryResult.state.activePlanGeneration, 3);
      expect(boundaryResult.state.lastTaskEventSeq, 5);
      expect(boundaryResult.state.lastTimerEventSeq, 5);
      expect(boundaryResult.ackableEventSeq, 5);
      expect(
        boundaryResult.entries.single.disposition,
        NativeEventDisposition.skippedUnmatchedOrStale,
      );
      expect(boundaryResult.entries.single.appliedTaskDomain, isFalse);
      expect(boundaryResult.entries.single.appliedTimerDomain, isFalse);
      expect(
        boundaryResult.entries.single.reason,
        contains('cannot be proven conservatively'),
      );

      final boundaryReplay = NativeEventReplayer.replayEvents(
        baseState: boundaryResult.state,
        events: [boundary],
        settings: manualSettings,
      );
      expect(
        boundaryReplay.entries.single.disposition,
        NativeEventDisposition.skippedAlreadyApplied,
      );

      final exhausted = _deterministicEvent(
        eventSeq: 5,
        type: NativeEventType.planExhausted,
        planGeneration: 3,
        segmentIndex: 0,
        expectedMode: TimerMode.pomodoro,
        expectedCycleCount: 1,
        scheduledAtMs: 1600000,
      );
      final exhaustedResult = NativeEventReplayer.replayEvents(
        baseState: paused,
        events: [exhausted],
        settings: manualSettings,
      );
      // Zero guessed task or timer mutation; matching generation closes safely
      // and watermark advances so journal cannot wedge.
      expect(exhaustedResult.state.tasks, paused.tasks);
      expect(exhaustedResult.state.timer, paused.timer);
      expect(exhaustedResult.state.activePlanGeneration, PersistedAppState.noPlanGeneration);
      expect(exhaustedResult.state.cancelledThroughPlanGeneration, 3);
      expect(exhaustedResult.state.lastTaskEventSeq, 5);
      expect(exhaustedResult.state.lastTimerEventSeq, 5);
      expect(exhaustedResult.ackableEventSeq, 5);
      expect(exhaustedResult.entries.single.appliedTaskDomain, isFalse);
      expect(exhaustedResult.entries.single.appliedTimerDomain, isFalse);
      expect(
        exhaustedResult.entries.single.reason,
        contains('task cutoff could not be proven after timer pause'),
      );

      final exhaustedReplay = NativeEventReplayer.replayEvents(
        baseState: exhaustedResult.state,
        events: [exhausted],
        settings: manualSettings,
      );
      expect(
        exhaustedReplay.entries.single.disposition,
        NativeEventDisposition.skippedAlreadyApplied,
      );
    });

    test('invalid planExhausted deterministic identity never closes activePlanGeneration', () {
      final invalidCases = <String, NativeEventRecord>{
        'blank planId': const NativeEventRecord(
          eventSeq: 1,
          eventId: 'pe-blank-plan',
          type: NativeEventType.planExhausted,
          planId: '   ',
          planGeneration: 3,
          segmentId: 'plan-1:0',
          segmentIndex: 0,
          expectedMode: TimerMode.pomodoro,
          expectedCycleCount: 1,
          scheduledAtMs: 1600000,
          occurredAtMs: 1600000,
        ),
        'padded planId': const NativeEventRecord(
          eventSeq: 1,
          eventId: 'pe-padded-plan',
          type: NativeEventType.planExhausted,
          planId: ' plan-1 ',
          planGeneration: 3,
          segmentId: 'plan-1:0',
          segmentIndex: 0,
          expectedMode: TimerMode.pomodoro,
          expectedCycleCount: 1,
          scheduledAtMs: 1600000,
          occurredAtMs: 1600000,
        ),
        'oversized planId': NativeEventRecord(
          eventSeq: 1,
          eventId: 'pe-long-plan',
          type: NativeEventType.planExhausted,
          planId: 'a' * (NativeJournalConstants.maxIdLength + 1),
          planGeneration: 3,
          segmentId: 'plan-1:0',
          segmentIndex: 0,
          expectedMode: TimerMode.pomodoro,
          expectedCycleCount: 1,
          scheduledAtMs: 1600000,
          occurredAtMs: 1600000,
        ),
        'blank segmentId': const NativeEventRecord(
          eventSeq: 1,
          eventId: 'pe-blank-seg',
          type: NativeEventType.planExhausted,
          planId: 'plan-1',
          planGeneration: 3,
          segmentId: '',
          segmentIndex: 0,
          expectedMode: TimerMode.pomodoro,
          expectedCycleCount: 1,
          scheduledAtMs: 1600000,
          occurredAtMs: 1600000,
        ),
        'negative segmentIndex': const NativeEventRecord(
          eventSeq: 1,
          eventId: 'pe-neg-seg',
          type: NativeEventType.planExhausted,
          planId: 'plan-1',
          planGeneration: 3,
          segmentId: 'plan-1:0',
          segmentIndex: -1,
          expectedMode: TimerMode.pomodoro,
          expectedCycleCount: 1,
          scheduledAtMs: 1600000,
          occurredAtMs: 1600000,
        ),
        'out-of-range segmentIndex': const NativeEventRecord(
          eventSeq: 1,
          eventId: 'pe-max-seg',
          type: NativeEventType.planExhausted,
          planId: 'plan-1',
          planGeneration: 3,
          segmentId: 'plan-1:128',
          segmentIndex: NativeJournalConstants.maxSegmentIndex + 1,
          expectedMode: TimerMode.pomodoro,
          expectedCycleCount: 1,
          scheduledAtMs: 1600000,
          occurredAtMs: 1600000,
        ),
        'missing expectedMode': const NativeEventRecord(
          eventSeq: 1,
          eventId: 'pe-no-mode',
          type: NativeEventType.planExhausted,
          planId: 'plan-1',
          planGeneration: 3,
          segmentId: 'plan-1:0',
          segmentIndex: 0,
          expectedMode: null,
          expectedCycleCount: 1,
          scheduledAtMs: 1600000,
          occurredAtMs: 1600000,
        ),
        'negative expectedCycleCount': const NativeEventRecord(
          eventSeq: 1,
          eventId: 'pe-neg-cycle',
          type: NativeEventType.planExhausted,
          planId: 'plan-1',
          planGeneration: 3,
          segmentId: 'plan-1:0',
          segmentIndex: 0,
          expectedMode: TimerMode.pomodoro,
          expectedCycleCount: -1,
          scheduledAtMs: 1600000,
          occurredAtMs: 1600000,
        ),
        'missing scheduledAtMs': const NativeEventRecord(
          eventSeq: 1,
          eventId: 'pe-no-sched',
          type: NativeEventType.planExhausted,
          planId: 'plan-1',
          planGeneration: 3,
          segmentId: 'plan-1:0',
          segmentIndex: 0,
          expectedMode: TimerMode.pomodoro,
          expectedCycleCount: 1,
          scheduledAtMs: null,
          occurredAtMs: 1600000,
        ),
        'negative scheduledAtMs': const NativeEventRecord(
          eventSeq: 1,
          eventId: 'pe-neg-sched',
          type: NativeEventType.planExhausted,
          planId: 'plan-1',
          planGeneration: 3,
          segmentId: 'plan-1:0',
          segmentIndex: 0,
          expectedMode: TimerMode.pomodoro,
          expectedCycleCount: 1,
          scheduledAtMs: -1,
          occurredAtMs: 1600000,
        ),
      };

      final paused = _pausedState(
        activePlanGeneration: 3,
        cancelledThroughPlanGeneration: 2,
      );
      final running = _runningPomodoro(
        activePlanGeneration: 3,
        cancelledThroughPlanGeneration: 2,
      );

      for (final entry in invalidCases.entries) {
        expect(
          NativeEventReplayer.hasValidDeterministicIdentity(entry.value),
          isFalse,
          reason: 'Expected invalid identity for ${entry.key}',
        );
        for (final state in [paused, running]) {
          final result = NativeEventReplayer.replayEvents(
            baseState: state,
            events: [entry.value],
            settings: manualSettings,
          );
          expect(
            result.didApplyStateEvent,
            isFalse,
            reason: '${entry.key} must not mutate state',
          );
          expect(
            result.state.activePlanGeneration,
            3,
            reason: '${entry.key} must not close activePlanGeneration',
          );
          expect(result.state.cancelledThroughPlanGeneration, 2);
          expect(result.state.timer, state.timer);
          expect(result.state.tasks, state.tasks);
          expect(
            result.entries.single.disposition,
            NativeEventDisposition.skippedUnmatchedOrStale,
          );
          expect(
            result.entries.single.reason,
            contains('invalid deterministic terminal segment identity'),
          );
          expect(result.state.lastTaskEventSeq, 1);
          expect(result.state.lastTimerEventSeq, 1);
        }
      }
    });

    test('mismatched valid-identity planExhausted while segment 0 is still running does not close activePlanGeneration', () {
      final running = _runningPomodoro(
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 130000,
        cycleCount: 1,
        mode: TimerMode.pomodoro,
        activePlanGeneration: 3,
        cancelledThroughPlanGeneration: 2,
      );

      final mismatches = <String, NativeEventRecord>{
        'later segmentIndex': _deterministicEvent(
          eventSeq: 1,
          type: NativeEventType.planExhausted,
          segmentIndex: 1,
          expectedMode: TimerMode.shortBreak,
          expectedCycleCount: 1,
          scheduledAtMs: 1900000,
        ),
        'wrong scheduledAtMs': _deterministicEvent(
          eventSeq: 1,
          type: NativeEventType.planExhausted,
          segmentIndex: 0,
          expectedMode: TimerMode.pomodoro,
          expectedCycleCount: 1,
          scheduledAtMs: 1599999,
        ),
        'wrong mode': _deterministicEvent(
          eventSeq: 1,
          type: NativeEventType.planExhausted,
          segmentIndex: 0,
          expectedMode: TimerMode.shortBreak,
          expectedCycleCount: 1,
          scheduledAtMs: 1600000,
        ),
        'wrong cycleCount': _deterministicEvent(
          eventSeq: 1,
          type: NativeEventType.planExhausted,
          segmentIndex: 0,
          expectedMode: TimerMode.pomodoro,
          expectedCycleCount: 2,
          scheduledAtMs: 1600000,
        ),
      };

      for (final entry in mismatches.entries) {
        final result = NativeEventReplayer.replayEvents(
          baseState: running,
          events: [entry.value],
          settings: manualSettings,
        );
        expect(
          result.didApplyStateEvent,
          isFalse,
          reason: '${entry.key} must not mutate running segment 0',
        );
        expect(
          result.state.activePlanGeneration,
          3,
          reason: '${entry.key} must not close activePlanGeneration',
        );
        expect(result.state.cancelledThroughPlanGeneration, 2);
        expect(result.state.timer, running.timer);
        expect(result.state.tasks, running.tasks);
        expect(
          result.entries.single.disposition,
          NativeEventDisposition.skippedUnmatchedOrStale,
        );
      }
    });

    test('valid planExhausted after segment-0 boundary has paused the timer closes activePlanGeneration without jumping mode or cycle', () {
      final running = _runningPomodoro(
        sessionStartMs: 100000,
        sessionEndMs: 1600000,
        checkpointMs: 130000,
        cycleCount: 1,
        mode: TimerMode.pomodoro,
        activePlanGeneration: 3,
        cancelledThroughPlanGeneration: 2,
        tasks: [_makeTask(id: 't1', focusedMs: 10000)],
      );

      // Single-segment terminal planExhausted (segment 0).
      final singleSegResult = NativeEventReplayer.replayEvents(
        baseState: running,
        events: [
          _deterministicEvent(
            eventSeq: 1,
            type: NativeEventType.boundaryReached,
            planGeneration: 3,
            segmentIndex: 0,
            expectedMode: TimerMode.pomodoro,
            expectedCycleCount: 1,
            scheduledAtMs: 1600000,
          ),
          _deterministicEvent(
            eventSeq: 2,
            type: NativeEventType.planExhausted,
            planGeneration: 3,
            segmentIndex: 0,
            expectedMode: TimerMode.pomodoro,
            expectedCycleCount: 1,
            scheduledAtMs: 1600000,
          ),
        ],
        settings: manualSettings,
      );
      expect(singleSegResult.state.timer.isRunning, isFalse);
      expect(singleSegResult.state.timer.mode, TimerMode.pomodoro);
      expect(singleSegResult.state.timer.cycleCount, 1);
      expect(singleSegResult.state.timer.remainingSeconds, 0);
      expect(singleSegResult.state.tasks.single.focusedMs, 1510000);
      expect(
        singleSegResult.state.activePlanGeneration,
        PersistedAppState.noPlanGeneration,
      );
      expect(singleSegResult.state.cancelledThroughPlanGeneration, 3);
      expect(singleSegResult.ackableEventSeq, 2);

      // Multi-segment terminal planExhausted (segment 2) after segment-0 pause.
      final multiSegResult = NativeEventReplayer.replayEvents(
        baseState: running,
        events: [
          _deterministicEvent(
            eventSeq: 1,
            type: NativeEventType.boundaryReached,
            planGeneration: 3,
            segmentIndex: 0,
            expectedMode: TimerMode.pomodoro,
            expectedCycleCount: 1,
            scheduledAtMs: 1600000,
          ),
          _deterministicEvent(
            eventSeq: 2,
            type: NativeEventType.planExhausted,
            planGeneration: 3,
            segmentIndex: 2,
            expectedMode: TimerMode.longBreak,
            expectedCycleCount: 4,
            scheduledAtMs: 3600000,
          ),
        ],
        settings: manualSettings,
      );
      expect(multiSegResult.state.timer.isRunning, isFalse);
      expect(multiSegResult.state.timer.mode, TimerMode.pomodoro);
      expect(multiSegResult.state.timer.cycleCount, 1);
      expect(multiSegResult.state.timer.remainingSeconds, 0);
      expect(multiSegResult.state.tasks.single.focusedMs, 1510000);
      expect(
        multiSegResult.state.activePlanGeneration,
        PersistedAppState.noPlanGeneration,
      );
      expect(multiSegResult.state.cancelledThroughPlanGeneration, 3);
      expect(multiSegResult.entries[1].disposition, NativeEventDisposition.applied);
      expect(multiSegResult.entries[1].appliedTaskDomain, isFalse);
      expect(multiSegResult.entries[1].appliedTimerDomain, isFalse);
      expect(multiSegResult.ackableEventSeq, 2);
    });
  });
}
