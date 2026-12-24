import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../shared/providers/app_providers.dart';
import '../data/settings_repository.dart';
import '../domain/settings.dart';

final settingsProvider =
    NotifierProvider<SettingsNotifier, Settings>(SettingsNotifier.new);

class SettingsNotifier extends Notifier<Settings> {
  @override
  Settings build() {
    final repo = ref.read(settingsRepositoryProvider);
    if (repo is SharedPrefsSettingsRepository) {
      final result = repo.loadWithMigration();
      if (result.hasPendingPersistence) {
        unawaited(
          repo.persistPendingMigration(result).catchError((Object _, StackTrace _) {}),
        );
      }
      return result.settings;
    }
    return repo.load();
  }

  void updateSettings({
    int? pomodoroLength,
    int? shortBreakLength,
    int? longBreakLength,
    int? longBreakInterval,
    bool? autoAdvance,
    TaskTimerMode? taskTimerMode,
    bool? autoAdvanceTask,
    bool? soundEnabled,
    String? notificationSoundUri,
    bool clearNotificationSoundUri = false,
    String? alarmSoundUri,
    bool clearAlarmSoundUri = false,
    String? themeId,
    String? fontId,
  }) {
    final nowMs = ref.read(clockProvider).nowMs();
    final next = state.copyWith(
      pomodoroLength: pomodoroLength,
      shortBreakLength: shortBreakLength,
      longBreakLength: longBreakLength,
      longBreakInterval: longBreakInterval,
      autoAdvance: autoAdvance,
      taskTimerMode: taskTimerMode,
      autoAdvanceTask: autoAdvanceTask,
      soundEnabled: soundEnabled,
      notificationSoundUri: clearNotificationSoundUri
          ? null
          : (notificationSoundUri ?? state.notificationSoundUri),
      alarmSoundUri: clearAlarmSoundUri
          ? null
          : (alarmSoundUri ?? state.alarmSoundUri),
      themeId: themeId,
      fontId: fontId,
      updatedAtMs: nowMs,
    );
    if (next == state) return;
    state = next;
    unawaited(
      ref.read(settingsRepositoryProvider).save(next).catchError((Object _, StackTrace _) {}),
    );
  }
}
