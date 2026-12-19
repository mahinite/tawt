import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../features/settings/data/settings_repository.dart';
import '../../features/settings/presentation/settings_notifier.dart';
import '../../features/tasks/data/task_repository_impl.dart';
import '../../features/tasks/domain/task_repository.dart';
import '../../features/timer/data/timer_repository.dart';
import '../recovery/app_state_store.dart';
import '../recovery/recovery_checkpoint.dart';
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

final recoveryCheckpointRepositoryProvider =
    Provider<RecoveryCheckpointRepository>((ref) {
  return SharedPrefsRecoveryCheckpointRepository(
    ref.watch(sharedPreferencesProvider),
  );
});

final keyValueStorageBackendProvider = Provider<KeyValueStorageBackend>((ref) {
  return SharedPrefsKeyValueBackend(ref.watch(sharedPreferencesProvider));
});

final appStateStoreProvider = Provider<AppStateStore>((ref) {
  return SharedPrefsAppStateStore(ref.watch(keyValueStorageBackendProvider));
});

final checkpointCommitterProvider = Provider<CheckpointCommitter>((ref) {
  return CheckpointCommitter(
    taskRepository: ref.watch(taskRepositoryProvider),
    timerRepository: ref.watch(timerRepositoryProvider),
    checkpointRepository: ref.watch(recoveryCheckpointRepositoryProvider),
  );
});

/// Evaluated once per cold start so both TimerNotifier and TasksNotifier
/// recover from the exact same committed checkpoint boundary regardless of
/// provider initialization order.
final coldStartRecoveryProvider = Provider<ColdStartRecoveryResult>((ref) {
  final checkpointRepo = ref.read(recoveryCheckpointRepositoryProvider);
  final taskRepo = ref.read(taskRepositoryProvider);
  final timerRepo = ref.read(timerRepositoryProvider);
  final settings = ref.read(settingsProvider);
  final nowMs = ref.read(clockProvider).nowMs();

  final result = RecoveryCoordinator.resolve(
    checkpoint: checkpointRepo.load(),
    tasksSnapshot: taskRepo.load(),
    timerSnapshot: timerRepo.loadRawSnapshot(),
    settings: settings,
    nowMs: nowMs,
  );

  if (result.needsPersist && result.nextCheckpoint != null) {
    ref.read(checkpointCommitterProvider).commit(
          tasksSnapshot: result.tasksSnapshot,
          timerSnapshot: result.timerSnapshot,
          checkpoint: result.nextCheckpoint!,
        );
  }

  return result;
});
