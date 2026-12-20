import 'dart:async';

import '../../features/settings/domain/settings.dart';
import '../../features/tasks/domain/task.dart';
import '../../features/timer/domain/timer_mode.dart';
import '../../features/timer/domain/timer_state.dart';
import 'app_state_recovery.dart';
import 'app_state_store.dart';
import 'persisted_app_state.dart';

/// Optional callback invoked when a background persistence write fails.
typedef AppStatePersistErrorCallback = void Function(
  Object error,
  StackTrace stackTrace,
);

/// Callback invoked when the coordinator confirms or rolls back the
/// authoritative aggregate for subscribed notifiers.
typedef AppStateSyncListener = void Function(
  PersistedAppState authoritativeState, {
  required bool isRollback,
});

/// Single application-level coordinator mediating cold-start hydration/recovery
/// and all aggregate mutations against [AppStateStore].
///
/// Concurrency & authority guarantees:
/// - Reuses [AppStateStore]'s internal FIFO async lock; never introduces a
///   second lock or nests store transactions.
/// - Runs cold-start recovery/migration **once** via [AppStateStore.recover]
///   queued strictly ahead of any subsequent mutation.
/// - Rejects any mutation attempted before hydration begins, and rejects
///   subsequent mutations if initial recovery persistence failed so an
///   unrecovered aggregate on disk is never silently overwritten.
/// - Updates [lastCommittedState] **only after** the underlying store write
///   succeeds. Failed writes reject the returned [Future] and record
///   [lastWriteError] / [writeFailureCount].
/// - Never writes to or falls back to legacy storage keys.
class AppStateCoordinator {
  AppStateCoordinator({
    required AppStateStore store,
    required KeyValueStorageBackend legacyBackend,
    this.onPersistError,
    // ignore: prefer_initializing_formals
  })  : _store = store,
        // ignore: prefer_initializing_formals
        _legacyBackend = legacyBackend;

  final AppStateStore _store;
  final KeyValueStorageBackend _legacyBackend;
  final AppStatePersistErrorCallback? onPersistError;
  final List<AppStateSyncListener> _stateListeners = <AppStateSyncListener>[];

  bool _hydrated = false;
  AppStateRecoveryResolution? _recoveryResolution;
  PersistedAppState? _initialEmptyState;
  PersistedAppState? _lastCommittedState;
  int? _lastCheckpointMs;
  Future<AppStateRecoveryResolution>? _hydrationFuture;
  bool _recoveryPersistFailed = false;
  Object? _hydrationError;
  Object? _lastWriteError;
  int _writeFailureCount = 0;
  int _nextOperationSeq = 0;
  int _lastCommittedSeq = 0;

  bool get isHydrated => _hydrated;

  AppStateRecoveryResolution? get recoveryResolution => _recoveryResolution;

  /// Latest aggregate confirmed persisted on disk, or `null` if no aggregate
  /// has been loaded/committed yet (for example, fresh install before the
  /// first mutation).
  PersistedAppState? get lastCommittedState => _lastCommittedState;

  /// Last committed (or queued for the current running session) checkpoint
  /// timestamp used to avoid redundant duplicate checkpoint writes at the same
  /// instant.
  int? get lastCheckpointMs => _lastCheckpointMs;

  bool get recoveryPersistFailed => _recoveryPersistFailed;

  Object? get hydrationError => _hydrationError;

  Object? get lastWriteError => _lastWriteError;

  int get writeFailureCount => _writeFailureCount;

  /// Updates the tracked checkpoint timestamp after a running boundary commit
  /// is scheduled so repeated ticks/resumes at the same timestamp stay
  /// idempotent.
  void noteScheduledCheckpointMs(int? checkpointMs) {
    _lastCheckpointMs = checkpointMs;
  }

  /// Registers a notifier listener to receive committed or rolled-back
  /// authoritative aggregate states.
  void addStateListener(AppStateSyncListener listener) {
    if (!_stateListeners.contains(listener)) {
      _stateListeners.add(listener);
    }
  }

  /// Unregisters a previously added [AppStateSyncListener].
  void removeStateListener(AppStateSyncListener listener) {
    _stateListeners.remove(listener);
  }

  /// Resolves cold-start hydration synchronously for Riverpod `Notifier.build`
  /// and immediately enqueues serialized recovery persistence FIRST on
  /// [AppStateStore]'s FIFO lock.
  ///
  /// Idempotent: subsequent calls return the cached resolution without running
  /// recovery or persisting again.
  AppStateRecoveryResolution hydrateSync({required Settings settings}) {
    if (_hydrated && _recoveryResolution != null) {
      return _recoveryResolution!;
    }

    final initialResolution = AppStateRecoveryResolver.resolve(
      aggregateLoad: _store.load(),
      legacyData: LegacyPersistedData.fromBackend(_legacyBackend),
      settings: settings,
    );

    _hydrated = true;
    _recoveryResolution = initialResolution;
    _lastCheckpointMs = null;

    if (initialResolution.outcome == RecoveryOutcome.initializedEmpty) {
      _initialEmptyState = initialResolution.state;
    } else {
      _initialEmptyState = null;
    }

    // Enqueue serialized load + resolve + optional persist strictly BEFORE any
    // caller can enqueue a mutation on the same store lock.
    final future = _runSerializedHydration(
      settings: settings,
      fallbackResolution: initialResolution,
    );
    _hydrationFuture = future;
    unawaited(future.then((_) {}, onError: (Object _, StackTrace _) {}));

    return initialResolution;
  }

  /// Ensures cold-start hydration and any required recovery persistence have
  /// completed before returning the resolved aggregate.
  ///
  /// Throws if initial recovery persistence fails.
  Future<AppStateRecoveryResolution> hydrate({required Settings settings}) {
    if (!_hydrated) {
      hydrateSync(settings: settings);
    }
    return _hydrationFuture!;
  }

  Future<AppStateRecoveryResolution> _runSerializedHydration({
    required Settings settings,
    required AppStateRecoveryResolution fallbackResolution,
  }) async {
    AppStateRecoveryResolution? resolvedInsideLock;
    bool loadedExisting = false;

    try {
      final persisted = await _store.recover((loaded) {
        loadedExisting = loaded.isFound;
        final resolution = AppStateRecoveryResolver.resolve(
          aggregateLoad: loaded,
          legacyData: LegacyPersistedData.fromBackend(_legacyBackend),
          settings: settings,
        );
        resolvedInsideLock = resolution;
        return resolution.needsPersist ? resolution.state : null;
      });

      final finalResolution = resolvedInsideLock ?? fallbackResolution;
      _recoveryPersistFailed = false;
      _hydrationError = null;

      if (persisted != null) {
        final updated = finalResolution.copyWith(
          state: persisted,
          needsPersist: false,
        );
        _recoveryResolution = updated;
        _initialEmptyState = null;
        _lastCommittedState = persisted;
        return updated;
      }

      _recoveryResolution = finalResolution;
      if (loadedExisting) {
        _initialEmptyState = null;
        _lastCommittedState = finalResolution.state;
      } else if (finalResolution.outcome == RecoveryOutcome.initializedEmpty) {
        _initialEmptyState = finalResolution.state;
      }
      return finalResolution;
    } catch (error, stackTrace) {
      _recoveryPersistFailed = true;
      _hydrationError = error;
      _recordWriteFailure(error, stackTrace);
      rethrow;
    }
  }

  /// Commits a mutually consistent boundary transition (tasks, activeInterval,
  /// timer, and checkpointMs) in a single serialized aggregate transaction.
  ///
  /// Returning `null` from [transform] skips persistence and leaves the
  /// aggregate unchanged.
  Future<PersistedAppState> commitBoundary({
    required PersistedAppState? Function(PersistedAppState current) transform,
  }) {
    _assertHydrated();
    return _executeUpdate(transform);
  }

  /// Updates only `tasks` inside the serialized store lock while strictly
  /// preserving the latest `timer`, `activeInterval`, and `checkpointMs`.
  ///
  /// Returning `null` from [updateTasks] skips persistence.
  Future<PersistedAppState> commitTasksOnly(
    List<Task>? Function(PersistedAppState current) updateTasks,
  ) {
    _assertHydrated();
    return _executeUpdate((current) {
      final nextTasks = updateTasks(current);
      if (nextTasks == null) return null;
      return current.copyWith(tasks: nextTasks);
    });
  }

  /// Updates only `timer` inside the serialized store lock while strictly
  /// preserving the latest `tasks`, `activeInterval`, and `checkpointMs`.
  ///
  /// Returning `null` from [updateTimer] skips persistence.
  Future<PersistedAppState> commitTimerOnly(
    PersistedTimerRecord? Function(PersistedAppState current) updateTimer,
  ) {
    _assertHydrated();
    return _executeUpdate((current) {
      final nextTimer = updateTimer(current);
      if (nextTimer == null) return null;
      return current.copyWith(timer: nextTimer);
    });
  }

  /// Dispatches a coordinator commit from synchronous Riverpod notifier
  /// methods without leaving an uncaught zone error, while keeping
  /// [lastCommittedState] untouched and recording the failure on error.
  void dispatch(Future<PersistedAppState> commitFuture) {
    unawaited(
      commitFuture.then(
        (_) {},
        onError: (Object _, StackTrace _) {},
      ),
    );
  }

  Future<PersistedAppState> _executeUpdate(
    PersistedAppState? Function(PersistedAppState current) transform,
  ) async {
    final opSeq = ++_nextOperationSeq;
    try {
      bool didSkip = false;
      final persisted = await _store.update(
        (current) {
          if (_recoveryPersistFailed) {
            throw StateError(
              'Cannot commit aggregate mutation: initial recovery persistence failed ($_hydrationError)',
            );
          }
          final next = transform(current);
          if (next == null) {
            didSkip = true;
            return null;
          }
          return next;
        },
        fallbackIfUnavailable: _fallbackForUpdate,
      );

      if (opSeq >= _lastCommittedSeq) {
        _lastCommittedSeq = opSeq;
      }

      if (didSkip) {
        if (_initialEmptyState == null || persisted.revision > 0) {
          _lastCommittedState = persisted;
        }
      } else {
        _initialEmptyState = null;
        _lastCommittedState = persisted;
      }

      // Publish only when no newer operation has already been enqueued so a
      // settling older write never reverts a newer in-flight/committed update.
      if (opSeq == _nextOperationSeq) {
        _lastCheckpointMs = persisted.checkpointMs;
        _notifyStateListeners(persisted, isRollback: false);
      }
      return persisted;
    } catch (error, stackTrace) {
      _recordWriteFailure(error, stackTrace);

      // Stale failed operations must never roll back a newer successful or
      // still-pending queued operation.
      if (opSeq > _lastCommittedSeq && opSeq == _nextOperationSeq) {
        final rollbackState = _lastCommittedState ??
            _initialEmptyState ??
            _recoveryResolution?.state;
        if (rollbackState != null) {
          _lastCheckpointMs = rollbackState.checkpointMs;
          _notifyStateListeners(rollbackState, isRollback: true);
        }
      }
      rethrow;
    }
  }

  void _notifyStateListeners(
    PersistedAppState state, {
    required bool isRollback,
  }) {
    final listeners = List<AppStateSyncListener>.of(_stateListeners);
    for (final listener in listeners) {
      listener(state, isRollback: isRollback);
    }
  }

  PersistedAppState _fallbackForUpdate() {
    if (_recoveryPersistFailed) {
      throw StateError(
        'Cannot commit aggregate mutation: initial recovery persistence failed ($_hydrationError)',
      );
    }
    final initial = _initialEmptyState;
    if (initial != null) {
      return initial;
    }
    throw StateError(
      'Cannot update PersistedAppState: aggregate storage is unavailable after hydration',
    );
  }

  void _assertHydrated() {
    if (!_hydrated) {
      throw StateError(
        'AppStateCoordinator must be hydrated before performing mutations',
      );
    }
  }

  void _recordWriteFailure(Object error, StackTrace stackTrace) {
    _lastWriteError = error;
    _writeFailureCount++;
    onPersistError?.call(error, stackTrace);
  }

  /// Converts an in-memory [TimerState] into a valid [PersistedTimerRecord],
  /// normalizing running timestamps and clamping remainingSeconds cleanly.
  static PersistedTimerRecord timerRecordFromState(
    TimerState timerState, {
    required int fallbackStartMs,
  }) {
    final safeCycleCount = timerState.cycleCount < 0 ? 0 : timerState.cycleCount;
    final safeRemaining =
        timerState.remainingSeconds.clamp(0, maxPersistedRemainingSeconds);

    if (timerState.running) {
      final startMs = timerState.startTimestampMs ?? fallbackStartMs;
      final safeStartMs = startMs < 0 ? 0 : startMs;
      final rawEndMs =
          timerState.endTimestampMs ?? (safeStartMs + safeRemaining * 1000);
      final safeEndMs = rawEndMs < safeStartMs ? safeStartMs : rawEndMs;

      return PersistedTimerRecord(
        mode: timerState.mode,
        isRunning: true,
        cycleCount: safeCycleCount,
        remainingSeconds: safeRemaining,
        sessionStartMs: safeStartMs,
        sessionEndMs: safeEndMs,
      );
    }

    return PersistedTimerRecord(
      mode: timerState.mode,
      isRunning: false,
      cycleCount: safeCycleCount,
      remainingSeconds: safeRemaining,
    );
  }

  /// Converts a [PersistedTimerRecord] into an in-memory [TimerState] for
  /// cold-start hydration.
  static TimerState timerStateFromRecord(PersistedTimerRecord record) {
    return TimerState(
      mode: record.mode,
      remainingSeconds: record.remainingSeconds,
      running: record.isRunning,
      cycleCount: record.cycleCount,
      startTimestampMs: record.sessionStartMs,
      endTimestampMs: record.sessionEndMs,
    );
  }

  /// Helper that returns a valid [ActiveIntervalRecord] only when the timer
  /// record represents a running Pomodoro and [headActiveTask] matches
  /// [taskId], clamping [anchorMs] into `[sessionStartMs, checkpointMs]`.
  static ActiveIntervalRecord? buildValidatedInterval({
    required PersistedTimerRecord timer,
    required int? checkpointMs,
    required List<Task> tasks,
    required String? taskId,
    required int? anchorMs,
  }) {
    if (!timer.isRunning ||
        timer.mode != TimerMode.pomodoro ||
        checkpointMs == null ||
        timer.sessionStartMs == null ||
        taskId == null ||
        taskId.trim().isEmpty ||
        anchorMs == null) {
      return null;
    }

    final pending = [...tasks]
      ..sort((a, b) => a.priority.compareTo(b.priority));
    Task? head;
    for (final task in pending) {
      if (task.status == TaskStatus.active) {
        head = task;
        break;
      }
    }
    if (head == null || head.id != taskId) {
      return null;
    }

    final clampedAnchor = anchorMs < timer.sessionStartMs!
        ? timer.sessionStartMs!
        : (anchorMs > checkpointMs ? checkpointMs : anchorMs);
    return ActiveIntervalRecord(
      taskId: taskId,
      anchorMs: clampedAnchor,
    );
  }
}
