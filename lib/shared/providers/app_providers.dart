import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../features/settings/data/settings_repository.dart';
import '../../features/settings/domain/settings.dart';
import '../../features/settings/presentation/settings_notifier.dart';
import '../../features/tasks/data/task_repository_impl.dart';
import '../../features/tasks/domain/task_repository.dart';
import '../../features/timer/data/timer_repository.dart';
import '../background/native_event_journal_client.dart';
import '../recovery/app_state_coordinator.dart';
import '../recovery/app_state_recovery.dart';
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

/// Legacy task repository kept only for migration compatibility and legacy
/// tests. New runtime mutations persist solely through [appStateCoordinatorProvider].
final taskRepositoryProvider = Provider<TaskRepository>((ref) {
  return SharedPrefsTaskRepository(ref.watch(sharedPreferencesProvider));
});

/// Legacy timer repository kept only for migration compatibility and legacy
/// tests. New runtime mutations persist solely through [appStateCoordinatorProvider].
final timerRepositoryProvider = Provider<TimerRepository>((ref) {
  return SharedPrefsTimerRepository(ref.watch(sharedPreferencesProvider));
});

/// Legacy checkpoint repository kept only for migration compatibility and
/// legacy tests. New runtime mutations persist solely through [appStateCoordinatorProvider].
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

final nativeEventJournalClientProvider =
    Provider<NativeEventJournalClient>((ref) {
  return NativeEventJournalClient();
});

final appStateCoordinatorProvider = Provider<AppStateCoordinator>((ref) {
  final coordinator = AppStateCoordinator(
    store: ref.watch(appStateStoreProvider),
    legacyBackend: ref.watch(keyValueStorageBackendProvider),
    nativeEventJournalClient: ref.watch(nativeEventJournalClientProvider),
    onPersistError: (error, stackTrace) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'tawt/persistence',
          context: ErrorDescription('while persisting PersistedAppState'),
        ),
      );
    },
  );
  ref.onDispose(coordinator.dispose);
  return coordinator;
});

/// Single-shot cold-start hydration/recovery evaluated once per container so
/// both [TimerNotifier] and [TasksNotifier] build from the exact same
/// authoritative aggregate regardless of initialization order.
final hydratedAppStateProvider = Provider<AppStateRecoveryResolution>((ref) {
  final coordinator = ref.read(appStateCoordinatorProvider);
  final Settings settings = ref.read<Settings>(settingsProvider);
  return coordinator.hydrateSync(settings: settings);
});

/// Legacy Phase 1 checkpoint committer kept only for compatibility tests.
final checkpointCommitterProvider = Provider<CheckpointCommitter>((ref) {
  return CheckpointCommitter(
    taskRepository: ref.watch(taskRepositoryProvider),
    timerRepository: ref.watch(timerRepositoryProvider),
    checkpointRepository: ref.watch(recoveryCheckpointRepositoryProvider),
  );
});

/// Legacy Phase 1 recovery provider kept only for compatibility tests.
/// Runtime notifiers hydrate exclusively from [hydratedAppStateProvider].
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
