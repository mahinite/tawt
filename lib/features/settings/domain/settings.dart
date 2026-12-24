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
    this.autoAdvance = false,
    this.taskTimerMode = TaskTimerMode.timer,
    this.autoAdvanceTask = false,
    this.soundEnabled = true,
    this.notificationSoundUri,
    this.alarmSoundUri,
    this.themeId = 'dark',
    this.fontId = 'geist',
    this.updatedAtMs,
  }) : assert(
          !(taskTimerMode == TaskTimerMode.stopwatch && autoAdvanceTask),
          'TaskTimerMode.stopwatch cannot be combined with autoAdvanceTask == true',
        );

  static const String autoAdvanceKey = 'autoAdvance';
  static const String legacyAutoStartBreakKey = 'autoStartBreak';
  static const String legacyAutoStartPomodoroKey = 'autoStartPomodoro';
  static const String notificationSoundUriKey = 'notificationSoundUri';
  static const String alarmSoundUriKey = 'alarmSoundUri';
  static const Object _unset = Object();

  final int pomodoroLength;
  final int shortBreakLength;
  final int longBreakLength;
  final int longBreakInterval;

  /// Controls automatic timer progression for both Focus → Break and
  /// Break → Focus transitions. Completely independent of [autoAdvanceTask] and
  /// [taskTimerMode].
  final bool autoAdvance;
  final TaskTimerMode taskTimerMode;

  /// Auto Complete Task setting. Independent of [autoAdvance].
  final bool autoAdvanceTask;
  final bool soundEnabled;

  /// Optional system URI for transition notifications. `null` = system default.
  final String? notificationSoundUri;

  /// Optional system URI for completion alarm audio. `null` = system default.
  final String? alarmSoundUri;
  final String themeId;
  final String fontId;
  final int? updatedAtMs;

  static bool hasValidAutoAdvanceKey(Map<String, dynamic> json) =>
      json[autoAdvanceKey] is bool;

  static bool hasLegacyAutoStartKeys(Map<String, dynamic> json) =>
      json.containsKey(legacyAutoStartBreakKey) ||
      json.containsKey(legacyAutoStartPomodoroKey);

  static bool resolveAutoAdvanceFromJson(Map<String, dynamic> json) {
    final rawAutoAdvance = json[autoAdvanceKey];
    if (rawAutoAdvance is bool) {
      return rawAutoAdvance;
    }
    final legacyBreak = json[legacyAutoStartBreakKey] == true;
    final legacyPomodoro = json[legacyAutoStartPomodoroKey] == true;
    return legacyBreak || legacyPomodoro;
  }

  static String? _normalizeSoundUri(Object? raw) {
    if (raw is! String) return null;
    if (raw.trim().isEmpty) return null;
    return raw;
  }

  Settings copyWith({
    int? pomodoroLength,
    int? shortBreakLength,
    int? longBreakLength,
    int? longBreakInterval,
    bool? autoAdvance,
    TaskTimerMode? taskTimerMode,
    bool? autoAdvanceTask,
    bool? soundEnabled,
    Object? notificationSoundUri = _unset,
    Object? alarmSoundUri = _unset,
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
        // Explicit switch to Stopwatch disables Auto Complete Task.
        resolvedTaskTimerMode = TaskTimerMode.stopwatch;
        resolvedAutoAdvanceTask = false;
      } else {
        // Auto Complete Task supports Timer only; normalize conflicting
        // combinations to Timer while preserving autoAdvanceTask.
        resolvedTaskTimerMode = TaskTimerMode.timer;
        resolvedAutoAdvanceTask = true;
      }
    } else {
      resolvedTaskTimerMode = nextTaskTimerMode;
      resolvedAutoAdvanceTask = nextAutoAdvanceTask;
    }

    final String? resolvedNotificationSoundUri =
        identical(notificationSoundUri, _unset)
            ? this.notificationSoundUri
            : _normalizeSoundUri(notificationSoundUri);
    final String? resolvedAlarmSoundUri = identical(alarmSoundUri, _unset)
        ? this.alarmSoundUri
        : _normalizeSoundUri(alarmSoundUri);

    return Settings(
      pomodoroLength: (pomodoroLength ?? this.pomodoroLength).clamp(1, 90),
      shortBreakLength:
          (shortBreakLength ?? this.shortBreakLength).clamp(1, 90),
      longBreakLength: (longBreakLength ?? this.longBreakLength).clamp(1, 90),
      longBreakInterval: (longBreakInterval ?? this.longBreakInterval) < 0
          ? 0
          : (longBreakInterval ?? this.longBreakInterval),
      autoAdvance: autoAdvance ?? this.autoAdvance,
      taskTimerMode: resolvedTaskTimerMode,
      autoAdvanceTask: resolvedAutoAdvanceTask,
      soundEnabled: soundEnabled ?? this.soundEnabled,
      notificationSoundUri: resolvedNotificationSoundUri,
      alarmSoundUri: resolvedAlarmSoundUri,
      themeId: themeId ?? this.themeId,
      fontId: fontId ?? this.fontId,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    );
  }

  /// Emits `autoAdvance` and never emits retired `autoStartBreak` or
  /// `autoStartPomodoro` keys.
  Map<String, dynamic> toJson() => {
        'pomodoroLength': pomodoroLength,
        'shortBreakLength': shortBreakLength,
        'longBreakLength': longBreakLength,
        'longBreakInterval': longBreakInterval,
        autoAdvanceKey: autoAdvance,
        'taskTimerMode': taskTimerMode.id,
        'autoAdvanceTask': autoAdvanceTask,
        'soundEnabled': soundEnabled,
        notificationSoundUriKey: notificationSoundUri,
        alarmSoundUriKey: alarmSoundUri,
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
    final autoAdvance = resolveAutoAdvanceFromJson(json);

    return const Settings().copyWith(
      pomodoroLength: (json['pomodoroLength'] as num?)?.toInt(),
      shortBreakLength: (json['shortBreakLength'] as num?)?.toInt(),
      longBreakLength: (json['longBreakLength'] as num?)?.toInt(),
      longBreakInterval: (json['longBreakInterval'] as num?)?.toInt(),
      autoAdvance: autoAdvance,
      taskTimerMode: taskTimerMode,
      autoAdvanceTask: autoAdvanceTask,
      soundEnabled: json['soundEnabled'] as bool?,
      notificationSoundUri: _normalizeSoundUri(json[notificationSoundUriKey]),
      alarmSoundUri: _normalizeSoundUri(json[alarmSoundUriKey]),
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
            other.autoAdvance == autoAdvance &&
            other.taskTimerMode == taskTimerMode &&
            other.autoAdvanceTask == autoAdvanceTask &&
            other.soundEnabled == soundEnabled &&
            other.notificationSoundUri == notificationSoundUri &&
            other.alarmSoundUri == alarmSoundUri &&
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
        autoAdvance,
        taskTimerMode,
        autoAdvanceTask,
        soundEnabled,
        notificationSoundUri,
        alarmSoundUri,
        themeId,
        fontId,
        updatedAtMs,
      );
}
