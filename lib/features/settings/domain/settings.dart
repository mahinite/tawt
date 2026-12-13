import 'package:flutter/foundation.dart';

@immutable
class Settings {
  const Settings({
    this.pomodoroLength = 25,
    this.shortBreakLength = 5,
    this.longBreakLength = 15,
    this.longBreakInterval = 4,
    this.autoStartBreak = false,
    this.autoStartPomodoro = false,
    this.autoAdvanceTask = false,
    this.soundEnabled = true,
    this.themeId = 'dark',
    this.fontId = 'geist',
    this.updatedAtMs,
  });

  final int pomodoroLength;
  final int shortBreakLength;
  final int longBreakLength;
  final int longBreakInterval;
  final bool autoStartBreak;
  final bool autoStartPomodoro;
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
    bool? autoAdvanceTask,
    bool? soundEnabled,
    String? themeId,
    String? fontId,
    int? updatedAtMs,
  }) {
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
      autoAdvanceTask: autoAdvanceTask ?? this.autoAdvanceTask,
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
        'autoAdvanceTask': autoAdvanceTask,
        'soundEnabled': soundEnabled,
        'themeId': themeId,
        'fontId': fontId,
        'updatedAtMs': updatedAtMs,
      };

  factory Settings.fromJson(Map<String, dynamic> json) {
    return const Settings().copyWith(
      pomodoroLength: (json['pomodoroLength'] as num?)?.toInt(),
      shortBreakLength: (json['shortBreakLength'] as num?)?.toInt(),
      longBreakLength: (json['longBreakLength'] as num?)?.toInt(),
      longBreakInterval: (json['longBreakInterval'] as num?)?.toInt(),
      autoStartBreak: json['autoStartBreak'] as bool?,
      autoStartPomodoro: json['autoStartPomodoro'] as bool?,
      autoAdvanceTask: json['autoAdvanceTask'] as bool?,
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
        autoAdvanceTask,
        soundEnabled,
        themeId,
        fontId,
        updatedAtMs,
      );
}
