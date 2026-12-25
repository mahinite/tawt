import 'dart:async';

import '../../../shared/services/clock.dart';
import '../../settings/domain/settings.dart';
import 'timer_mode.dart';
import 'timer_state.dart';

class SessionCompletedPayload {
  const SessionCompletedPayload({
    required this.mode,
    required this.durationSeconds,
    required this.completedAtMs,
  });

  final TimerMode mode;
  final int durationSeconds;
  final int completedAtMs;
}

typedef TimerFactory = Timer Function(
  Duration interval,
  void Function() onTick,
);

typedef AutoStartScheduler = void Function(void Function() callback);

/// Pure Dart, framework-agnostic Pomodoro timer engine.
/// Wall-clock driven using [Clock] so elapsed time never drifts on tick frequency
/// or background/foreground transitions.
class TimerEngine {
  TimerEngine({
    required this._clock,
    required this._getTimerState,
    required this._setTimerState,
    required this._getSettings,
    required this._onSessionComplete,
    required this._onPomodoroTick,
    this._onPlayCompletionSound,
    this._onScheduleChanged,
    this._onFlushTaskTime,
    TimerFactory? timerFactory,
    AutoStartScheduler? autoStartScheduler,
  })  : _timerFactory = timerFactory ??
            ((interval, onTick) => Timer.periodic(interval, (_) => onTick())),
        _autoStartScheduler = autoStartScheduler ?? Future.microtask;

  static const Duration tickInterval = Duration(milliseconds: 250);

  final Clock _clock;
  final TimerState Function() _getTimerState;
  final void Function(TimerState nextState) _setTimerState;
  final Settings Function() _getSettings;
  final void Function(SessionCompletedPayload payload) _onSessionComplete;
  final void Function(int remainingSeconds, int cycleCount) _onPomodoroTick;
  final void Function()? _onPlayCompletionSound;
  final void Function(int? endTimestampMs, TimerMode mode)? _onScheduleChanged;

  /// Invoked BEFORE clearing or mutating Pomodoro timestamps so task time can
  /// be flushed against the original [endTimestampMs].
  final void Function(int? endTimestampMs, bool clearInterval)? _onFlushTaskTime;
  final TimerFactory _timerFactory;
  final AutoStartScheduler _autoStartScheduler;

  Timer? _tickTimer;
  bool _isProcessingComplete = false;
  bool _disposed = false;

  void start() {
    if (_disposed) return;
    final state = _getTimerState();
    if (state.running) return;
    if (state.remainingSeconds <= 0) {
      skip();
      return;
    }

    final nowMs = _clock.nowMs();
    final endMs = nowMs + state.remainingSeconds * 1000;

    _setTimerState(
      state.copyWith(
        running: true,
        startTimestampMs: () => nowMs,
        endTimestampMs: () => endMs,
      ),
    );

    _onScheduleChanged?.call(endMs, state.mode);
    _ensureTicker();
  }

  void pause() {
    if (_disposed) return;
    final state = _getTimerState();
    if (state.running && state.mode == TimerMode.pomodoro) {
      _onFlushTaskTime?.call(state.endTimestampMs, true);
    }
    if (state.running && state.endTimestampMs != null) {
      final remaining = _computeRemaining(state.endTimestampMs!);
      final updated = state.copyWith(
        running: false,
        remainingSeconds: remaining,
        startTimestampMs: () => null,
        endTimestampMs: () => null,
      );
      _setTimerState(updated);
      if (updated.mode == TimerMode.pomodoro) {
        _onPomodoroTick(remaining, updated.cycleCount);
      }
    } else if (state.running) {
      _setTimerState(
        state.copyWith(
          running: false,
          startTimestampMs: () => null,
          endTimestampMs: () => null,
        ),
      );
    }

    _clearTicker();
    _onScheduleChanged?.call(null, state.mode);
  }

  void reset() {
    if (_disposed) return;
    _clearTicker();
    final state = _getTimerState();
    if (state.running && state.mode == TimerMode.pomodoro) {
      _onFlushTaskTime?.call(state.endTimestampMs, true);
    }
    _onScheduleChanged?.call(null, state.mode);
    _applyMode(state.mode);
  }

  void switchMode(TimerMode mode) {
    if (_disposed) return;
    _clearTicker();
    final state = _getTimerState();
    if (state.running && state.mode == TimerMode.pomodoro) {
      _onFlushTaskTime?.call(state.endTimestampMs, true);
    }
    _onScheduleChanged?.call(null, mode);
    _applyMode(mode);
  }

  void skip() {
    if (_disposed) return;
    _completeCurrentSession(playSound: false);
  }

  void resetCycleCount() {
    if (_disposed) return;
    final state = _getTimerState();
    _setTimerState(state.copyWith(cycleCount: 0));
  }

  /// Syncs remainingSeconds to settings if not currently running.
  void syncWithSettings() {
    if (_disposed) return;
    final state = _getTimerState();
    if (!state.running) {
      _applyMode(state.mode);
    }
  }

  /// Called when the app returns to foreground (Android lifecycle or Web visibility).
  void reconcileWithClock() {
    if (_disposed) return;
    final state = _getTimerState();
    if (!state.running || state.endTimestampMs == null) return;

    final nowMs = _clock.nowMs();
    final diffMs = state.endTimestampMs! - nowMs;
    final remaining = remainingSecondsFromDiffMs(diffMs);
    _setTimerState(state.copyWith(remainingSeconds: remaining));

    if (state.mode == TimerMode.pomodoro) {
      _onPomodoroTick(remaining, state.cycleCount);
    }

    if (diffMs <= 0) {
      // Notification already fired while backgrounded; suppress duplicate chime.
      _completeCurrentSession(playSound: false);
    } else {
      if (state.mode == TimerMode.pomodoro) {
        _onFlushTaskTime?.call(state.endTimestampMs, false);
      }
      _ensureTicker();
    }
  }

  /// Exposed for deterministic testing and periodic callbacks.
  void tick() {
    if (_disposed || _isProcessingComplete) return;
    final state = _getTimerState();
    if (!state.running || state.endTimestampMs == null) return;

    final nowMs = _clock.nowMs();
    final diffMs = state.endTimestampMs! - nowMs;
    final remaining = remainingSecondsFromDiffMs(diffMs);
    _setTimerState(state.copyWith(remainingSeconds: remaining));

    if (state.mode == TimerMode.pomodoro) {
      _onPomodoroTick(remaining, state.cycleCount);
    }

    if (diffMs <= 0) {
      _completeCurrentSession(playSound: true);
    }
  }

  /// Stops the periodic foreground tick timer without mutating state or
  /// firing schedule callbacks. Idempotent and safe when already stopped.
  void stopTicker() {
    _clearTicker();
  }

  void dispose() {
    _disposed = true;
    _clearTicker();
  }

  static TimerMode nextModeFor(TimerState state, Settings settings) {
    if (state.mode == TimerMode.pomodoro) {
      final nextBreakIndex = state.cycleCount + 1;
      if (settings.longBreakInterval > 0 &&
          nextBreakIndex % settings.longBreakInterval == 0) {
        return TimerMode.longBreak;
      }
      return TimerMode.shortBreak;
    }
    return TimerMode.pomodoro;
  }

  static int durationMinutesFor(TimerMode mode, Settings settings) {
    return switch (mode) {
      TimerMode.pomodoro => settings.pomodoroLength,
      TimerMode.shortBreak => settings.shortBreakLength,
      TimerMode.longBreak => settings.longBreakLength,
    };
  }

  /// Converts remaining milliseconds to whole display seconds using ceiling
  /// rounding for positive values so `1..999 ms` displays as `1` second and
  /// only `diffMs <= 0` yields `0` seconds.
  static int remainingSecondsFromDiffMs(int diffMs) {
    if (diffMs <= 0) return 0;
    return (diffMs + 999) ~/ 1000;
  }

  int _computeRemaining(int endTimestampMs) {
    final diffMs = endTimestampMs - _clock.nowMs();
    return remainingSecondsFromDiffMs(diffMs);
  }

  void _completeCurrentSession({required bool playSound}) {
    if (_isProcessingComplete || _disposed) return;
    _isProcessingComplete = true;

    try {
      _clearTicker();
      final state = _getTimerState();
      final settings = _getSettings();

      if (state.running && state.mode == TimerMode.pomodoro) {
        _onFlushTaskTime?.call(state.endTimestampMs, true);
      }

      _onScheduleChanged?.call(null, state.mode);

      _setTimerState(
        state.copyWith(
          running: false,
          remainingSeconds: 0,
          startTimestampMs: () => null,
          endTimestampMs: () => null,
        ),
      );

      if (playSound && settings.soundEnabled) {
        _onPlayCompletionSound?.call();
      }

      final durationSeconds = durationMinutesFor(state.mode, settings) * 60;
      _onSessionComplete(
        SessionCompletedPayload(
          mode: state.mode,
          durationSeconds: durationSeconds,
          completedAtMs: _clock.nowMs(),
        ),
      );

      final nextMode = nextModeFor(state, settings);
      final bool autoStart = settings.autoAdvance;
      int nextCycleCount = state.cycleCount;

      if (state.mode != TimerMode.pomodoro) {
        nextCycleCount = state.cycleCount + 1;
      }

      _applyMode(nextMode, cycleCountOverride: nextCycleCount);

      if (autoStart) {
        _autoStartScheduler(() {
          if (!_disposed) {
            start();
          }
        });
      }
    } finally {
      _isProcessingComplete = false;
    }
  }

  void _applyMode(TimerMode mode, {int? cycleCountOverride}) {
    final current = _getTimerState();
    final settings = _getSettings();
    final durationSeconds = durationMinutesFor(mode, settings) * 60;

    _setTimerState(
      current.copyWith(
        mode: mode,
        remainingSeconds: durationSeconds,
        running: false,
        cycleCount: cycleCountOverride ?? current.cycleCount,
        startTimestampMs: () => null,
        endTimestampMs: () => null,
      ),
    );
  }

  void _ensureTicker() {
    _tickTimer ??= _timerFactory(tickInterval, tick);
  }

  void _clearTicker() {
    _tickTimer?.cancel();
    _tickTimer = null;
  }
}
