import 'package:flutter/foundation.dart';

enum TaskTimerMode {
  timer('timer', 'Timer'),
  stopwatch('stopwatch', 'Stopwatch');

  const TaskTimerMode(this.id, this.label);

  final String id;
  final String label;

  static TaskTimerMode fromId(String? id) {
    return switch (id) {
      'stopwatch' => TaskTimerMode.stopwatch,
      _ => TaskTimerMode.timer,
    };
  }
}

@immutable
class Settings {
  const Settings({
    this.pomodoroLength = 25,
    this.shortBreakLength = 5,
    this.longBreakLength = 15,
    this.longBreakInterval = 4,
    this.autoStartBreak = false,
    this.autoStartPomodoro = false,
    this.taskTimerMode = TaskTimerMode.timer,
    this.autoAdvanceTask = false,
    this.soundEnabled = true,
    this.themeId = 'dark',
    this.fontId = 'geist',
    this.updatedAtMs,
  }) : assert(
          !(taskTimerMode == TaskTimerMode.stopwatch && autoAdvanceTask),
          'TaskTimerMode.stopwatch cannot be combined with autoAdvanceTask == true',
        );

  final int pomodoroLength;
  final int shortBreakLength;
  final int longBreakLength;
  final int longBreakInterval;
  final bool autoStartBreak;
  final bool autoStartPomodoro;
  final TaskTimerMode taskTimerMode;
  final bool autoAdvanceTask;
  final bool soundEnabled;
  final String themeId;
  final String fontId;
  final int? updatedAtMs;

  Settings copyWith({
    int? pomodoroLength,
    int? shortBreakLength,
    int? longBreakLength,
    int? longBreakInterval,
    bool? autoStartBreak,
    bool? autoStartPomodoro,
    TaskTimerMode? taskTimerMode,
    bool? autoAdvanceTask,
    bool? soundEnabled,
    String? themeId,
    String? fontId,
    int? updatedAtMs,
  }) {
    final nextTaskTimerMode = taskTimerMode ?? this.taskTimerMode;
    final nextAutoAdvanceTask = autoAdvanceTask ?? this.autoAdvanceTask;
    final TaskTimerMode resolvedTaskTimerMode;
    final bool resolvedAutoAdvanceTask;

    if (nextTaskTimerMode == TaskTimerMode.stopwatch && nextAutoAdvanceTask) {
      if (taskTimerMode == TaskTimerMode.stopwatch && autoAdvanceTask == null) {
        // Explicit switch to Stopwatch disables Auto Advance.
        resolvedTaskTimerMode = TaskTimerMode.stopwatch;
        resolvedAutoAdvanceTask = false;
      } else {
        // Auto Advance supports Timer only; normalize conflicting combinations
        // to Timer while preserving autoAdvanceTask.
        resolvedTaskTimerMode = TaskTimerMode.timer;
        resolvedAutoAdvanceTask = true;
      }
    } else {
      resolvedTaskTimerMode = nextTaskTimerMode;
      resolvedAutoAdvanceTask = nextAutoAdvanceTask;
    }

    return Settings(
      pomodoroLength: (pomodoroLength ?? this.pomodoroLength).clamp(1, 90),
      shortBreakLength:
          (shortBreakLength ?? this.shortBreakLength).clamp(1, 90),
      longBreakLength: (longBreakLength ?? this.longBreakLength).clamp(1, 90),
      longBreakInterval: (longBreakInterval ?? this.longBreakInterval) < 0
          ? 0
          : (longBreakInterval ?? this.longBreakInterval),
      autoStartBreak: autoStartBreak ?? this.autoStartBreak,
      autoStartPomodoro: autoStartPomodoro ?? this.autoStartPomodoro,
      taskTimerMode: resolvedTaskTimerMode,
      autoAdvanceTask: resolvedAutoAdvanceTask,
      soundEnabled: soundEnabled ?? this.soundEnabled,
      themeId: themeId ?? this.themeId,
      fontId: fontId ?? this.fontId,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    );
  }

  Map<String, dynamic> toJson() => {
        'pomodoroLength': pomodoroLength,
        'shortBreakLength': shortBreakLength,
        'longBreakLength': longBreakLength,
        'longBreakInterval': longBreakInterval,
        'autoStartBreak': autoStartBreak,
        'autoStartPomodoro': autoStartPomodoro,
        'taskTimerMode': taskTimerMode.id,
        'autoAdvanceTask': autoAdvanceTask,
        'soundEnabled': soundEnabled,
        'themeId': themeId,
        'fontId': fontId,
        'updatedAtMs': updatedAtMs,
      };

  factory Settings.fromJson(Map<String, dynamic> json) {
    final rawTaskTimerMode = json['taskTimerMode'];
    final taskTimerMode = rawTaskTimerMode is String
        ? TaskTimerMode.fromId(rawTaskTimerMode)
        : null;
    final rawAutoAdvanceTask = json['autoAdvanceTask'];
    final autoAdvanceTask =
        rawAutoAdvanceTask is bool ? rawAutoAdvanceTask : null;

    return const Settings().copyWith(
      pomodoroLength: (json['pomodoroLength'] as num?)?.toInt(),
      shortBreakLength: (json['shortBreakLength'] as num?)?.toInt(),
      longBreakLength: (json['longBreakLength'] as num?)?.toInt(),
      longBreakInterval: (json['longBreakInterval'] as num?)?.toInt(),
      autoStartBreak: json['autoStartBreak'] as bool?,
      autoStartPomodoro: json['autoStartPomodoro'] as bool?,
      taskTimerMode: taskTimerMode,
      autoAdvanceTask: autoAdvanceTask,
      soundEnabled: json['soundEnabled'] as bool?,
      themeId: json['themeId'] as String?,
      fontId: json['fontId'] as String?,
      updatedAtMs: (json['updatedAtMs'] as num?)?.toInt(),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is Settings &&
            other.pomodoroLength == pomodoroLength &&
            other.shortBreakLength == shortBreakLength &&
            other.longBreakLength == longBreakLength &&
            other.longBreakInterval == longBreakInterval &&
            other.autoStartBreak == autoStartBreak &&
            other.autoStartPomodoro == autoStartPomodoro &&
            other.taskTimerMode == taskTimerMode &&
            other.autoAdvanceTask == autoAdvanceTask &&
            other.soundEnabled == soundEnabled &&
            other.themeId == themeId &&
            other.fontId == fontId &&
            other.updatedAtMs == updatedAtMs;
  }

  @override
  int get hashCode => Object.hash(
        pomodoroLength,
        shortBreakLength,
        longBreakLength,
        longBreakInterval,
        autoStartBreak,
        autoStartPomodoro,
        taskTimerMode,
        autoAdvanceTask,
        soundEnabled,
        themeId,
        fontId,
        updatedAtMs,
      );
}
