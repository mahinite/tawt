import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../shared/providers/app_providers.dart';
import '../../settings/domain/settings.dart';
import '../../settings/presentation/settings_notifier.dart';
import '../../tasks/presentation/tasks_notifier.dart';
import '../domain/timer_engine.dart';
import '../domain/timer_mode.dart';
import '../domain/timer_state.dart';

final timerProvider =
    NotifierProvider<TimerNotifier, TimerState>(TimerNotifier.new);

class TimerNotifier extends Notifier<TimerState> {
  late TimerEngine _engine;

  int _lastRemainingSeconds = -1;
  String? _lastTaskId;
  int _lastCycleCount = -1;

  @override
  TimerState build() {
    final settings = ref.read(settingsProvider);
    final clock = ref.read(clockProvider);
    final initial = ref.read(timerRepositoryProvider).load(settings, clock);

    _lastRemainingSeconds = -1;
    _lastTaskId = null;
    _lastCycleCount = -1;

    _engine = TimerEngine(
      clock: clock,
      getTimerState: () => state,
      setTimerState: _onEngineStateChanged,
      getSettings: () => ref.read(settingsProvider),
      onSessionComplete: (_) {},
      onPomodoroTick: _handlePomodoroTick,
      onPlayCompletionSound: () {
        ref.read(soundServiceProvider).playCompletionChime();
      },
      onScheduleChanged: (endTimestampMs, mode) {
        final notifications = ref.read(notificationServiceProvider);
        if (endTimestampMs == null) {
          notifications.cancelScheduled();
        } else {
          notifications.scheduleSessionEnd(
            endTimestampMs: endTimestampMs,
            completedMode: mode,
          );
        }
      },
    );

    ref.listen<Settings>(settingsProvider, (prev, next) {
      if (prev == null) return;
      final durationChanged = prev.pomodoroLength != next.pomodoroLength ||
          prev.shortBreakLength != next.shortBreakLength ||
          prev.longBreakLength != next.longBreakLength;
      if (durationChanged) {
        _engine.syncWithSettings();
      }
    });

    ref.onDispose(_engine.dispose);
    return initial;
  }

  void start() {
    ref.read(notificationServiceProvider).requestPermissionsIfNeeded();
    _engine.start();
  }

  void pause() => _engine.pause();

  void toggle() {
    if (state.running) {
      pause();
    } else {
      start();
    }
  }

  void reset() => _engine.reset();

  void skip() => _engine.skip();

  void switchMode(TimerMode mode) => _engine.switchMode(mode);

  void resetCycleCount() => _engine.resetCycleCount();

  void reconcileWithClock() => _engine.reconcileWithClock();

  void pauseForTaskInterruption() {
    if (state.running && state.mode == TimerMode.pomodoro) {
      _engine.pause();
    }
  }

  void _onEngineStateChanged(TimerState nextState) {
    final justStarted = nextState.running && !state.running;
    final shouldPersist = nextState.mode != state.mode ||
        nextState.running != state.running ||
        nextState.cycleCount != state.cycleCount ||
        nextState.endTimestampMs != state.endTimestampMs ||
        !nextState.running;

    if (justStarted) {
      _lastRemainingSeconds = state.remainingSeconds;
      _lastTaskId = ref.read(tasksProvider).activeTask?.id;
      _lastCycleCount = nextState.cycleCount;
    }

    state = nextState;

    if (shouldPersist) {
      ref.read(timerRepositoryProvider).save(nextState);
    }
  }

  void _handlePomodoroTick(int remainingSeconds, int cycleCount) {
    final tasksState = ref.read(tasksProvider);
    final activeTask = tasksState.activeTask;
    if (activeTask == null) {
      _lastTaskId = null;
      return;
    }

    if (_lastRemainingSeconds == -1 ||
        remainingSeconds > _lastRemainingSeconds ||
        activeTask.id != _lastTaskId ||
        cycleCount != _lastCycleCount) {
      _lastRemainingSeconds = remainingSeconds;
      _lastTaskId = activeTask.id;
      _lastCycleCount = cycleCount;
      return;
    }

    final delta = _lastRemainingSeconds - remainingSeconds;
    if (delta > 0) {
      _lastRemainingSeconds = remainingSeconds;
      ref
          .read(tasksProvider.notifier)
          .recordFocusDelta(activeTask.id, delta);
    }
  }
}
