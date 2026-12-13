import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../features/settings/data/settings_repository.dart';
import '../../features/tasks/data/task_repository_impl.dart';
import '../../features/tasks/domain/task_repository.dart';
import '../../features/timer/data/timer_repository.dart';
import '../services/clock.dart';
import '../services/notification_service.dart';
import '../services/sound_service.dart';

final sharedPreferencesProvider = Provider<SharedPreferences>((ref) {
  throw UnimplementedError(
    'sharedPreferencesProvider must be overridden in ProviderScope',
  );
});

final clockProvider = Provider<Clock>((ref) => const SystemClock());

final soundServiceProvider = Provider<SoundService>((ref) {
  final service = AudioPlayersSoundService();
  ref.onDispose(service.dispose);
  return service;
});

final notificationServiceProvider = Provider<NotificationService>((ref) {
  return LocalNotificationService();
});

final settingsRepositoryProvider = Provider<SettingsRepository>((ref) {
  return SharedPrefsSettingsRepository(ref.watch(sharedPreferencesProvider));
});

final taskRepositoryProvider = Provider<TaskRepository>((ref) {
  return SharedPrefsTaskRepository(ref.watch(sharedPreferencesProvider));
});

final timerRepositoryProvider = Provider<TimerRepository>((ref) {
  return SharedPrefsTimerRepository(ref.watch(sharedPreferencesProvider));
});
