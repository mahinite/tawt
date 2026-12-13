import 'package:flutter/foundation.dart';
import 'timer_mode.dart';

@immutable
class TimerState {
  const TimerState({
    required this.mode,
    required this.remainingSeconds,
    required this.running,
    required this.cycleCount,
    this.startTimestampMs,
    this.endTimestampMs,
  });

  factory TimerState.initial({int pomodoroMinutes = 25}) {
    return TimerState(
      mode: TimerMode.pomodoro,
      remainingSeconds: pomodoroMinutes * 60,
      running: false,
      cycleCount: 0,
    );
  }

  final TimerMode mode;
  final int remainingSeconds;
  final bool running;
  final int cycleCount;
  final int? startTimestampMs;
  final int? endTimestampMs;

  TimerState copyWith({
    TimerMode? mode,
    int? remainingSeconds,
    bool? running,
    int? cycleCount,
    int? Function()? startTimestampMs,
    int? Function()? endTimestampMs,
  }) {
    return TimerState(
      mode: mode ?? this.mode,
      remainingSeconds: remainingSeconds ?? this.remainingSeconds,
      running: running ?? this.running,
      cycleCount: cycleCount ?? this.cycleCount,
      startTimestampMs:
          startTimestampMs != null ? startTimestampMs() : this.startTimestampMs,
      endTimestampMs:
          endTimestampMs != null ? endTimestampMs() : this.endTimestampMs,
    );
  }

  Map<String, dynamic> toJson() => {
        'mode': mode.id,
        'remainingSeconds': remainingSeconds,
        'cycleCount': cycleCount,
        'running': running,
        'startTimestampMs': startTimestampMs,
        'endTimestampMs': endTimestampMs,
      };

  factory TimerState.fromJson(Map<String, dynamic> json) {
    return TimerState(
      mode: TimerMode.fromId(json['mode'] as String?),
      remainingSeconds: (json['remainingSeconds'] as num?)?.toInt() ?? 25 * 60,
      cycleCount: (json['cycleCount'] as num?)?.toInt() ?? 0,
      running: (json['running'] as bool?) ?? false,
      startTimestampMs: (json['startTimestampMs'] as num?)?.toInt(),
      endTimestampMs: (json['endTimestampMs'] as num?)?.toInt(),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is TimerState &&
            other.mode == mode &&
            other.remainingSeconds == remainingSeconds &&
            other.running == running &&
            other.cycleCount == cycleCount &&
            other.startTimestampMs == startTimestampMs &&
            other.endTimestampMs == endTimestampMs;
  }

  @override
  int get hashCode => Object.hash(
        mode,
        remainingSeconds,
        running,
        cycleCount,
        startTimestampMs,
        endTimestampMs,
      );
}
