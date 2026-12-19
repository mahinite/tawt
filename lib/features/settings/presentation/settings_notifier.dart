import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../shared/providers/app_providers.dart';
import '../domain/settings.dart';

final settingsProvider =
    NotifierProvider<SettingsNotifier, Settings>(SettingsNotifier.new);

class SettingsNotifier extends Notifier<Settings> {
  @override
  Settings build() {
    return ref.read(settingsRepositoryProvider).load();
  }

  void updateSettings({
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
  }) {
    final nowMs = ref.read(clockProvider).nowMs();
    final next = state.copyWith(
      pomodoroLength: pomodoroLength,
      shortBreakLength: shortBreakLength,
      longBreakLength: longBreakLength,
      longBreakInterval: longBreakInterval,
      autoStartBreak: autoStartBreak,
      autoStartPomodoro: autoStartPomodoro,
      taskTimerMode: taskTimerMode,
      autoAdvanceTask: autoAdvanceTask,
      soundEnabled: soundEnabled,
      themeId: themeId,
      fontId: fontId,
      updatedAtMs: nowMs,
    );
    if (next == state) return;
    state = next;
    ref.read(settingsRepositoryProvider).save(next);
  }
}
