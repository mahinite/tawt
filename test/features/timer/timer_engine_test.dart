import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:tawt/features/settings/domain/settings.dart';
import 'package:tawt/features/timer/domain/timer_engine.dart';
import 'package:tawt/features/timer/domain/timer_mode.dart';
import 'package:tawt/features/timer/domain/timer_state.dart';
import 'package:tawt/shared/services/clock.dart';

class FakeClock implements Clock {
  FakeClock([DateTime? initial])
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

class FakeTimer implements Timer {
  FakeTimer(this.onTick);
  final void Function() onTick;
  bool cancelled = false;

  @override
  void cancel() {
    cancelled = true;
  }

  @override
  bool get isActive => !cancelled;

  @override
  int get tick => 0;
}

void main() {
  late FakeClock clock;
  late TimerState state;
  late Settings settings;
  late List<SessionCompletedPayload> completedSessions;
  late List<(int, int)> pomodoroTicks;
  late int soundCount;
  late List<(int?, TimerMode)> schedules;
  late List<FakeTimer> createdTimers;
  late List<void Function()> queuedAutoStarts;
  late TimerEngine engine;

  setUp(() {
    clock = FakeClock();
    settings = const Settings();
    state = TimerState.initial(pomodoroMinutes: settings.pomodoroLength);
    completedSessions = [];
    pomodoroTicks = [];
    soundCount = 0;
    schedules = [];
    createdTimers = [];
    queuedAutoStarts = [];

    engine = TimerEngine(
      clock: clock,
      getTimerState: () => state,
      setTimerState: (next) => state = next,
      getSettings: () => settings,
      onSessionComplete: completedSessions.add,
      onPomodoroTick: (rem, cycle) => pomodoroTicks.add((rem, cycle)),
      onPlayCompletionSound: () => soundCount++,
      onScheduleChanged: (endMs, mode) => schedules.add((endMs, mode)),
      timerFactory: (_, cb) {
        final t = FakeTimer(cb);
        createdTimers.add(t);
        return t;
      },
      autoStartScheduler: queuedAutoStarts.add,
    );
  });

  tearDown(() {
    engine.dispose();
  });

  test('initial state starts paused at 25:00', () {
    expect(state.mode, TimerMode.pomodoro);
    expect(state.remainingSeconds, 1500);
    expect(state.running, isFalse);
    expect(state.cycleCount, 0);
  });

  test('start schedules end timestamp and ticks via wall clock', () {
    engine.start();

    expect(state.running, isTrue);
    expect(state.startTimestampMs, clock.nowMs());
    expect(state.endTimestampMs, clock.nowMs() + 1500 * 1000);
    expect(schedules.last, (state.endTimestampMs, TimerMode.pomodoro));

    clock.advance(const Duration(seconds: 30));
    engine.tick();

    expect(state.remainingSeconds, 1470);
    expect(pomodoroTicks.last, (1470, 0));
  });

  test('pause preserves remaining and clears schedule', () {
    engine.start();
    clock.advance(const Duration(seconds: 45));
    engine.pause();

    expect(state.running, isFalse);
    expect(state.remainingSeconds, 1455);
    expect(state.endTimestampMs, isNull);
    expect(schedules.last.$1, isNull);
    expect(createdTimers.single.cancelled, isTrue);

    // Resuming starts from 1455s
    engine.start();
    expect(state.endTimestampMs, clock.nowMs() + 1455 * 1000);
  });

  test('reset restores full mode duration and pauses', () {
    engine.start();
    clock.advance(const Duration(minutes: 5));
    engine.tick();
    engine.reset();

    expect(state.running, isFalse);
    expect(state.remainingSeconds, 1500);
    expect(state.endTimestampMs, isNull);
  });

  test('25-minute session completes accurately and transitions to short break',
      () {
    engine.start();
    clock.advance(const Duration(minutes: 25));
    engine.tick();

    expect(soundCount, 1);
    expect(completedSessions.length, 1);
    expect(completedSessions.single.mode, TimerMode.pomodoro);
    expect(completedSessions.single.durationSeconds, 1500);
    expect(state.mode, TimerMode.shortBreak);
    expect(state.remainingSeconds, 300);
    expect(state.running, isFalse);
    expect(state.cycleCount, 0);
  });

  test('cycle math triggers long break after 4th pomodoro', () {
    for (var i = 0; i < 3; i++) {
      // Pomodoro -> Short Break
      engine.skip();
      expect(state.mode, TimerMode.shortBreak);
      expect(state.cycleCount, i);

      // Short Break -> Pomodoro (cycleCount increments)
      engine.skip();
      expect(state.mode, TimerMode.pomodoro);
      expect(state.cycleCount, i + 1);
    }

    // 4th Pomodoro -> Long Break
    expect(state.cycleCount, 3);
    expect(TimerEngine.nextModeFor(state, settings), TimerMode.longBreak);
    engine.skip();
    expect(state.mode, TimerMode.longBreak);
    expect(state.remainingSeconds, 900);
    expect(soundCount, 0); // skip never plays sound

    // Long Break -> Pomodoro (cycleCount increments to 4)
    engine.skip();
    expect(state.mode, TimerMode.pomodoro);
    expect(state.cycleCount, 4);
  });

  test('longBreakInterval == 0 safely falls back to shortBreak without DivByZero',
      () {
    settings = settings.copyWith(longBreakInterval: 0);
    engine.skip();
    expect(state.mode, TimerMode.shortBreak);
  });

  test('autoAdvance triggers queued starts for both Focus->Break and Break->Focus', () {
    settings = settings.copyWith(autoAdvance: true);

    engine.start();
    clock.advance(const Duration(minutes: 25));
    engine.tick();

    expect(state.mode, TimerMode.shortBreak);
    expect(state.running, isFalse);
    expect(queuedAutoStarts.length, 1);

    queuedAutoStarts.removeLast()();
    expect(state.running, isTrue);

    clock.advance(const Duration(minutes: 5));
    engine.tick();
    expect(state.mode, TimerMode.pomodoro);
    expect(state.cycleCount, 1);
    expect(queuedAutoStarts.length, 1);
    queuedAutoStarts.removeLast()();
    expect(state.running, isTrue);
  });

  test('autoAdvance == false stays paused on both Focus->Break and Break->Focus', () {
    settings = settings.copyWith(autoAdvance: false);

    engine.start();
    clock.advance(const Duration(minutes: 25));
    engine.tick();

    expect(state.mode, TimerMode.shortBreak);
    expect(state.running, isFalse);
    expect(state.cycleCount, 0);
    expect(queuedAutoStarts, isEmpty);

    engine.start();
    clock.advance(const Duration(minutes: 5));
    engine.tick();

    expect(state.mode, TimerMode.pomodoro);
    expect(state.running, isFalse);
    expect(state.cycleCount, 1);
    expect(queuedAutoStarts, isEmpty);
  });

  test('reconcileWithClock catches up background elapsed time without double sound',
      () {
    engine.start();
    // Simulate backgrounding for 10 minutes
    clock.advance(const Duration(minutes: 10));
    engine.reconcileWithClock();

    expect(state.running, isTrue);
    expect(state.remainingSeconds, 900);
    expect(pomodoroTicks.last, (900, 0));

    // Simulate backgrounding past completion
    clock.advance(const Duration(minutes: 16));
    engine.reconcileWithClock();

    expect(soundCount, 0); // silent on background completion
    expect(completedSessions.length, 1);
    expect(state.mode, TimerMode.shortBreak);
  });

  test('syncWithSettings updates duration when paused, ignores when running',
      () {
    settings = settings.copyWith(pomodoroLength: 40);
    engine.syncWithSettings();
    expect(state.remainingSeconds, 2400);

    engine.start();
    settings = settings.copyWith(pomodoroLength: 50);
    engine.syncWithSettings();
    expect(state.remainingSeconds, 2400);
  });

  test('resetCycleCount resets cycle count to zero without affecting timer', () {
    // Advance through a few cycles
    for (var i = 0; i < 3; i++) {
      engine.skip();
      engine.skip();
    }
    expect(state.cycleCount, 3);

    // Reset cycle count
    engine.resetCycleCount();

    expect(state.cycleCount, 0);
    expect(state.mode, TimerMode.pomodoro);
    expect(state.remainingSeconds, 1500);
    expect(state.running, isFalse);
  });

  test('reset timer does not change cycle count', () {
    // Complete a full cycle: Pomodoro -> Short Break -> Pomodoro (cycleCount = 1)
    engine.skip(); // Pomodoro -> Short Break
    engine.skip(); // Short Break -> Pomodoro (cycleCount = 1)
    expect(state.cycleCount, 1);

    engine.reset();
    expect(state.cycleCount, 1);
    expect(state.remainingSeconds, 1500);
    expect(state.running, isFalse);
  });

  test('resetCycleCount while timer runs preserves running state and remaining', () {
    engine.start();
    clock.advance(const Duration(minutes: 10));
    engine.tick();
    expect(state.running, isTrue);
    expect(state.remainingSeconds, 900);
    expect(state.cycleCount, 0);

    engine.resetCycleCount();

    expect(state.running, isTrue);
    expect(state.remainingSeconds, 900);
    expect(state.cycleCount, 0);
    expect(state.mode, TimerMode.pomodoro);
  });

  test('resetCycleCount while timer is paused preserves paused state and remaining', () {
    engine.start();
    clock.advance(const Duration(minutes: 10));
    engine.tick();
    engine.pause();
    expect(state.running, isFalse);
    expect(state.remainingSeconds, 900);
    expect(state.cycleCount, 0);

    engine.resetCycleCount();

    expect(state.running, isFalse);
    expect(state.remainingSeconds, 900);
    expect(state.cycleCount, 0);
    expect(state.mode, TimerMode.pomodoro);
  });

  test('resetCycleCount does not change remaining duration or mode', () {
    settings = settings.copyWith(pomodoroLength: 45);
    engine.syncWithSettings();
    engine.start();
    clock.advance(const Duration(minutes: 15));
    engine.tick();
    expect(state.remainingSeconds, 1800);
    expect(state.mode, TimerMode.pomodoro);

    engine.resetCycleCount();

    expect(state.remainingSeconds, 1800);
    expect(state.mode, TimerMode.pomodoro);
  });

  test('resetCycleCount preserves mode across different modes', () {
    // Complete a pomodoro to get to short break
    engine.skip();
    expect(state.mode, TimerMode.shortBreak);

    engine.resetCycleCount();

    expect(state.mode, TimerMode.shortBreak);
    expect(state.cycleCount, 0);
  });

  group('start() at 00:00 delegates to skip()', () {
    test('paused Pomodoro at 00:00 transitions to short break silently without running at zero', () {
      final observedStates = <TimerState>[];
      final trackingEngine = TimerEngine(
        clock: clock,
        getTimerState: () => state,
        setTimerState: (next) {
          state = next;
          observedStates.add(next);
        },
        getSettings: () => settings,
        onSessionComplete: completedSessions.add,
        onPomodoroTick: (rem, cycle) => pomodoroTicks.add((rem, cycle)),
        onPlayCompletionSound: () => soundCount++,
        onScheduleChanged: (endMs, mode) => schedules.add((endMs, mode)),
        timerFactory: (_, cb) {
          final t = FakeTimer(cb);
          createdTimers.add(t);
          return t;
        },
        autoStartScheduler: queuedAutoStarts.add,
      );
      addTearDown(trackingEngine.dispose);

      state = const TimerState(
        mode: TimerMode.pomodoro,
        remainingSeconds: 0,
        running: false,
        cycleCount: 1,
      );

      trackingEngine.start();

      expect(
        observedStates.any((s) => s.running && s.remainingSeconds == 0),
        isFalse,
      );
      expect(state.mode, TimerMode.shortBreak);
      expect(state.remainingSeconds, settings.shortBreakLength * 60);
      expect(state.running, isFalse);
      expect(state.cycleCount, 1);
      expect(soundCount, 0);
      expect(completedSessions, hasLength(1));
      expect(schedules.last, (null, TimerMode.pomodoro));
      expect(queuedAutoStarts, isEmpty);
      expect(createdTimers, isEmpty);
    });

    test('paused 4th Pomodoro at 00:00 transitions to long break without incrementing cycleCount', () {
      state = const TimerState(
        mode: TimerMode.pomodoro,
        remainingSeconds: 0,
        running: false,
        cycleCount: 3,
      );

      engine.start();

      expect(state.mode, TimerMode.longBreak);
      expect(state.remainingSeconds, settings.longBreakLength * 60);
      expect(state.running, isFalse);
      expect(state.cycleCount, 3);
      expect(soundCount, 0);
    });

    test('paused break at 00:00 transitions to Pomodoro and increments cycleCount exactly once', () {
      state = const TimerState(
        mode: TimerMode.shortBreak,
        remainingSeconds: 0,
        running: false,
        cycleCount: 2,
      );

      engine.start();

      expect(state.mode, TimerMode.pomodoro);
      expect(state.remainingSeconds, settings.pomodoroLength * 60);
      expect(state.running, isFalse);
      expect(state.cycleCount, 3);
      expect(soundCount, 0);
      expect(completedSessions, hasLength(1));
    });

    test('honors autoAdvance on the transitioned non-zero session', () {
      settings = settings.copyWith(autoAdvance: true);

      // Paused Pomodoro at 00:00 -> Short Break -> queued auto-start runs Short Break.
      state = const TimerState(
        mode: TimerMode.pomodoro,
        remainingSeconds: 0,
        running: false,
        cycleCount: 0,
      );
      engine.start();

      expect(state.mode, TimerMode.shortBreak);
      expect(state.remainingSeconds, settings.shortBreakLength * 60);
      expect(state.running, isFalse);
      expect(queuedAutoStarts, hasLength(1));

      queuedAutoStarts.removeLast()();
      expect(state.running, isTrue);
      expect(state.mode, TimerMode.shortBreak);
      expect(state.endTimestampMs, clock.nowMs() + settings.shortBreakLength * 60000);
      expect(soundCount, 0);

      // Paused Short Break at 00:00 -> Pomodoro (cycleCount 1) -> queued auto-start runs Pomodoro.
      state = const TimerState(
        mode: TimerMode.shortBreak,
        remainingSeconds: 0,
        running: false,
        cycleCount: 0,
      );
      engine.start();

      expect(state.mode, TimerMode.pomodoro);
      expect(state.remainingSeconds, settings.pomodoroLength * 60);
      expect(state.cycleCount, 1);
      expect(state.running, isFalse);
      expect(queuedAutoStarts, hasLength(1));

      queuedAutoStarts.removeLast()();
      expect(state.running, isTrue);
      expect(state.mode, TimerMode.pomodoro);
      expect(state.endTimestampMs, clock.nowMs() + settings.pomodoroLength * 60000);
      expect(soundCount, 0);
    });

    test('already-running session at zero remains a no-op on start()', () {
      state = TimerState(
        mode: TimerMode.pomodoro,
        remainingSeconds: 0,
        running: true,
        cycleCount: 0,
        startTimestampMs: clock.nowMs() - 1500000,
        endTimestampMs: clock.nowMs(),
      );

      engine.start();

      expect(state.mode, TimerMode.pomodoro);
      expect(state.running, isTrue);
      expect(state.remainingSeconds, 0);
      expect(completedSessions, isEmpty);
      expect(soundCount, 0);
    });
  });

  group('Stage D2 deadline completion accuracy & schedule ownership', () {
    test('tick() does not complete or cancel schedule during final 999 ms', () {
      engine.start();
      final endMs = state.endTimestampMs!;

      // Advance to 999 ms before deadline.
      clock.advance(const Duration(minutes: 25) - const Duration(milliseconds: 999));
      engine.tick();
      expect(state.running, isTrue);
      expect(state.mode, TimerMode.pomodoro);
      expect(state.remainingSeconds, 1);
      expect(completedSessions, isEmpty);
      expect(soundCount, 0);
      expect(schedules, [(endMs, TimerMode.pomodoro)]);

      // Advance to 500 ms before deadline.
      clock.advance(const Duration(milliseconds: 499));
      engine.tick();
      expect(state.running, isTrue);
      expect(state.remainingSeconds, 1);
      expect(completedSessions, isEmpty);
      expect(schedules, [(endMs, TimerMode.pomodoro)]);

      // Advance to 1 ms before deadline.
      clock.advance(const Duration(milliseconds: 499));
      engine.tick();
      expect(state.running, isTrue);
      expect(state.remainingSeconds, 1);
      expect(completedSessions, isEmpty);
      expect(soundCount, 0);
      expect(schedules, [(endMs, TimerMode.pomodoro)]);

      // Exact deadline completes and plays sound once.
      clock.advance(const Duration(milliseconds: 1));
      engine.tick();
      expect(state.running, isFalse);
      expect(state.mode, TimerMode.shortBreak);
      expect(completedSessions, hasLength(1));
      expect(soundCount, 1);
      expect(schedules, [
        (endMs, TimerMode.pomodoro),
        (null, TimerMode.pomodoro),
      ]);
    });

    test('tick() completes when overdue past deadline', () {
      engine.start();
      final endMs = state.endTimestampMs!;

      clock.advance(const Duration(minutes: 25, milliseconds: 250));
      engine.tick();

      expect(state.running, isFalse);
      expect(state.mode, TimerMode.shortBreak);
      expect(completedSessions, hasLength(1));
      expect(soundCount, 1);
      expect(schedules, [
        (endMs, TimerMode.pomodoro),
        (null, TimerMode.pomodoro),
      ]);
    });

    test('reconcileWithClock() stays running during final 999 ms and completes at/after deadline', () {
      engine.start();
      final endMs = state.endTimestampMs!;

      // 999 ms before deadline: stays running at 00:01, keeps schedule.
      clock.advance(const Duration(minutes: 25) - const Duration(milliseconds: 999));
      engine.reconcileWithClock();
      expect(state.running, isTrue);
      expect(state.remainingSeconds, 1);
      expect(completedSessions, isEmpty);
      expect(schedules, [(endMs, TimerMode.pomodoro)]);

      // 1 ms before deadline: still running at 00:01, keeps schedule.
      clock.advance(const Duration(milliseconds: 998));
      engine.reconcileWithClock();
      expect(state.running, isTrue);
      expect(state.remainingSeconds, 1);
      expect(completedSessions, isEmpty);
      expect(schedules, [(endMs, TimerMode.pomodoro)]);

      // Exact deadline: completes silently (playSound: false).
      clock.advance(const Duration(milliseconds: 1));
      engine.reconcileWithClock();
      expect(state.running, isFalse);
      expect(state.mode, TimerMode.shortBreak);
      expect(completedSessions, hasLength(1));
      expect(soundCount, 0);
      expect(schedules, [
        (endMs, TimerMode.pomodoro),
        (null, TimerMode.pomodoro),
      ]);
    });

    test('reconcileWithClock() completes silently when overdue', () {
      engine.start();
      final endMs = state.endTimestampMs!;

      clock.advance(const Duration(minutes: 25, seconds: 5));
      engine.reconcileWithClock();

      expect(state.running, isFalse);
      expect(state.mode, TimerMode.shortBreak);
      expect(completedSessions, hasLength(1));
      expect(soundCount, 0);
      expect(schedules, [
        (endMs, TimerMode.pomodoro),
        (null, TimerMode.pomodoro),
      ]);
    });

    test('autoAdvance schedules next session after cancel without cancelling the next session', () {
      settings = settings.copyWith(autoAdvance: true);

      engine.start();
      final focusEndMs = state.endTimestampMs!;

      // Final 999 ms: must not auto-advance or cancel early.
      clock.advance(const Duration(minutes: 25) - const Duration(milliseconds: 1));
      engine.tick();
      expect(state.running, isTrue);
      expect(state.mode, TimerMode.pomodoro);
      expect(queuedAutoStarts, isEmpty);
      expect(schedules, [(focusEndMs, TimerMode.pomodoro)]);

      // Exact deadline: cancels completed Focus once, queues next-session start.
      clock.advance(const Duration(milliseconds: 1));
      engine.tick();
      expect(state.running, isFalse);
      expect(state.mode, TimerMode.shortBreak);
      expect(queuedAutoStarts, hasLength(1));
      expect(schedules, [
        (focusEndMs, TimerMode.pomodoro),
        (null, TimerMode.pomodoro),
      ]);

      // Run queued auto-start: schedules Short Break with no trailing cancel.
      queuedAutoStarts.removeLast()();
      final breakEndMs = state.endTimestampMs!;
      expect(state.running, isTrue);
      expect(state.mode, TimerMode.shortBreak);
      expect(schedules, [
        (focusEndMs, TimerMode.pomodoro),
        (null, TimerMode.pomodoro),
        (breakEndMs, TimerMode.shortBreak),
      ]);
    });

    test('autoAdvance disabled clears completed schedule once and stays paused', () {
      settings = settings.copyWith(autoAdvance: false);

      engine.start();
      final focusEndMs = state.endTimestampMs!;

      clock.advance(const Duration(minutes: 25));
      engine.tick();

      expect(state.running, isFalse);
      expect(state.mode, TimerMode.shortBreak);
      expect(queuedAutoStarts, isEmpty);
      expect(schedules, [
        (focusEndMs, TimerMode.pomodoro),
        (null, TimerMode.pomodoro),
      ]);
    });

    test('explicit pause during final 999 ms preserves 1 second and cancels scheduled notification', () {
      engine.start();
      final endMs = state.endTimestampMs!;

      clock.advance(const Duration(minutes: 25) - const Duration(milliseconds: 450));
      engine.pause();

      expect(state.running, isFalse);
      expect(state.mode, TimerMode.pomodoro);
      expect(state.remainingSeconds, 1);
      expect(completedSessions, isEmpty);
      expect(schedules, [
        (endMs, TimerMode.pomodoro),
        (null, TimerMode.pomodoro),
      ]);
    });
  });
}
