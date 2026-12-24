import 'dart:async';
import 'dart:math' as math;

import '../../features/settings/domain/settings.dart';
import '../../features/tasks/domain/task.dart';
import '../../features/timer/domain/timer_mode.dart';
import '../../features/timer/domain/timer_state.dart';
import '../background/native_event_journal_client.dart';
import '../background/native_event_record.dart';
import 'app_state_recovery.dart';
import 'app_state_store.dart';
import 'native_event_replayer.dart';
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
    NativeEventJournalClient? nativeEventJournalClient,
    this.journalCallTimeout = defaultJournalCallTimeout,
    this.maxConsistencyAttempts = defaultMaxConsistencyAttempts,
    this.onPersistError,
    // ignore: prefer_initializing_formals
  })  : _store = store,
        // ignore: prefer_initializing_formals
        _legacyBackend = legacyBackend,
        // ignore: prefer_initializing_formals
        _nativeEventJournalClient = nativeEventJournalClient;

  static const Duration defaultJournalCallTimeout = Duration(seconds: 2);
  static const int defaultMaxConsistencyAttempts = 3;
  static const int maxReconcilePassesPerBurst = 2;

  final AppStateStore _store;
  final KeyValueStorageBackend _legacyBackend;
  final NativeEventJournalClient? _nativeEventJournalClient;
  final Duration journalCallTimeout;
  final int maxConsistencyAttempts;
  final AppStatePersistErrorCallback? onPersistError;
  final List<AppStateSyncListener> _stateListeners = <AppStateSyncListener>[];
  final List<void Function()> _activeJournalCallCancellers =
      <void Function()>[];

  bool _disposed = false;
  bool _hydrated = false;
  AppStateRecoveryResolution? _recoveryResolution;
  PersistedAppState? _initialEmptyState;
  PersistedAppState? _lastCommittedState;
  PersistedAppState? _prePauseRunningContext;
  Completer<void>? _startupBarrier;
  int? _lastCheckpointMs;
  Future<AppStateRecoveryResolution>? _hydrationFuture;
  bool _recoveryPersistFailed = false;
  Object? _hydrationError;
  Object? _lastWriteError;
  int _writeFailureCount = 0;
  int _nextOperationSeq = 0;
  int _lastCommittedSeq = 0;

  Future<void>? _inFlightReconciliation;
  bool _reconcileSnapshotStarted = false;
  bool _reconcileAgainRequested = false;

  bool _nativeJournalDegraded = false;
  Object? _lastJournalError;
  Object? _lastAckError;
  NativeEventReplayResult? _lastReplayResult;
  List<NativeEventRecord> _lastDiagnosticEvents = const <NativeEventRecord>[];

  bool get isHydrated => _hydrated;

  AppStateRecoveryResolution? get recoveryResolution => _recoveryResolution;

  /// Latest aggregate confirmed persisted on disk, or `null` if no aggregate
  /// has been loaded/committed yet (for example, fresh install before the
  /// first mutation).
  PersistedAppState? get lastCommittedState => _lastCommittedState;

  /// Original validated running aggregate captured synchronously during
  /// [hydrateSync] while startup replay is still in flight; cleared once the
  /// startup barrier releases.
  PersistedAppState? get prePauseRunningContext => _prePauseRunningContext;

  /// Last committed (or queued for the current running session) checkpoint
  /// timestamp used to avoid redundant duplicate checkpoint writes at the same
  /// instant.
  int? get lastCheckpointMs => _lastCheckpointMs;

  bool get recoveryPersistFailed => _recoveryPersistFailed;

  Object? get hydrationError => _hydrationError;

  Object? get lastWriteError => _lastWriteError;

  int get writeFailureCount => _writeFailureCount;

  /// `true` when the native journal could not be read consistently during
  /// startup replay (unavailable channel, corrupt/IO error, timeout, or
  /// repeated snapshot mismatch). Local app mutations remain enabled.
  bool get nativeJournalDegraded => _nativeJournalDegraded;

  Object? get lastJournalError => _lastJournalError;

  Object? get lastAckError => _lastAckError;

  NativeEventReplayResult? get lastReplayResult => _lastReplayResult;

  /// Diagnostic-only `transitionExecuted` records observed during startup
  /// replay. Never mutates timer, task, or plan-generation state.
  List<NativeEventRecord> get lastDiagnosticEvents => _lastDiagnosticEvents;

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

  /// Cancels any in-flight native-journal timeout timers and prevents pending
  /// startup replay callbacks from issuing further work after teardown.
  ///
  /// Idempotent: calling this multiple times is a safe no-op.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final cancellers = List<void Function()>.of(_activeJournalCallCancellers);
    _activeJournalCallCancellers.clear();
    for (final cancel in cancellers) {
      cancel();
    }
  }

  /// Resolves cold-start hydration synchronously for Riverpod `Notifier.build`
  /// and starts serialized recovery + optional native-journal replay behind
  /// the coordinator startup barrier.
  ///
  /// When a valid running v3 aggregate is present on disk, this returns a
  /// conservatively paused projection synchronously so the UI never exposes an
  /// unverified running timer, while deferring any overwrite of the disk
  /// snapshot until async replay resolves (or degrades conservatively).
  ///
  /// Idempotent: subsequent calls return the cached resolution without running
  /// recovery or replay again.
  AppStateRecoveryResolution hydrateSync({required Settings settings}) {
    if (_hydrated && _recoveryResolution != null) {
      return _recoveryResolution!;
    }

    final aggregateLoad = _store.load();
    final initialResolution = AppStateRecoveryResolver.resolve(
      aggregateLoad: aggregateLoad,
      legacyData: LegacyPersistedData.fromBackend(_legacyBackend),
      settings: settings,
    );

    _hydrated = true;
    _recoveryResolution = initialResolution;
    _lastCheckpointMs = null;
    _prePauseRunningContext =
        aggregateLoad.isFound && aggregateLoad.state!.timer.isRunning
            ? aggregateLoad.state
            : null;

    if (initialResolution.outcome == RecoveryOutcome.initializedEmpty) {
      _initialEmptyState = initialResolution.state;
    } else {
      _initialEmptyState = null;
    }

    final barrier = Completer<void>();
    _startupBarrier = barrier;

    final future = _runSerializedStartupRecoveryAndReplay(
      settings: settings,
      fallbackResolution: initialResolution,
      barrier: barrier,
    );
    _hydrationFuture = future;
    unawaited(future.then((_) {}, onError: (Object _, StackTrace _) {}));

    return initialResolution;
  }

  /// Ensures cold-start hydration, native-journal replay (when configured), and
  /// any required recovery persistence have completed before returning the
  /// resolved aggregate.
  ///
  /// Throws if initial recovery persistence fails. Native journal failures
  /// degrade conservatively without disabling local app mutations.
  Future<AppStateRecoveryResolution> hydrate({required Settings settings}) {
    if (!_hydrated) {
      hydrateSync(settings: settings);
    }
    return _hydrationFuture!;
  }

  /// Reconciles pending native journal events when the app returns to the
  /// foreground, without blocking ordinary local task or timer interactions.
  ///
  /// Single-flight ownership is established synchronously before any `await`,
  /// including startup-barrier waiting, so overlapping lifecycle callbacks share
  /// the same [Future]. Callbacks arriving during an active snapshot pass
  /// schedule at most one trailing rerun ([maxReconcilePassesPerBurst] total).
  Future<void> reconcileNativeEvents({
    required Settings Function() getSettings,
  }) {
    if (_disposed ||
        !_hydrated ||
        _recoveryPersistFailed ||
        _nativeEventJournalClient == null) {
      return Future<void>.value();
    }

    final active = _inFlightReconciliation;
    if (active != null) {
      if (_reconcileSnapshotStarted) {
        _reconcileAgainRequested = true;
      }
      return active;
    }

    final completer = Completer<void>();
    final future = completer.future;
    _inFlightReconciliation = future;
    unawaited(
      _runReconcileLoop(
        getSettings: getSettings,
        completer: completer,
      ),
    );
    return future;
  }

  Future<void> _runReconcileLoop({
    required Settings Function() getSettings,
    required Completer<void> completer,
  }) async {
    try {
      final barrier = _startupBarrier;
      if (barrier != null && !barrier.isCompleted) {
        try {
          await barrier.future;
        } catch (_) {
          // Startup persistence failure is already recorded on the coordinator.
          return;
        }
      }

      if (_disposed || _recoveryPersistFailed) {
        return;
      }

      for (var pass = 0; pass < maxReconcilePassesPerBurst; pass++) {
        _reconcileAgainRequested = false;
        _reconcileSnapshotStarted = true;
        await _runSingleReconcilePass(settings: getSettings());
        if (_disposed || _recoveryPersistFailed || !_reconcileAgainRequested) {
          break;
        }
      }
    } finally {
      _reconcileSnapshotStarted = false;
      _reconcileAgainRequested = false;
      _inFlightReconciliation = null;
      if (!completer.isCompleted) {
        completer.complete();
      }
    }
  }

  Future<void> _runSingleReconcilePass({required Settings settings}) async {
    final client = _nativeEventJournalClient;
    if (client == null || _disposed || _recoveryPersistFailed) {
      return;
    }

    final snapshot = await _fetchConsistentJournalSnapshot(client);
    if (snapshot == null || _disposed || _recoveryPersistFailed) {
      return;
    }

    // Zero-write fast path when no events are pending in the journal.
    if (snapshot.batch.events.isEmpty &&
        snapshot.batch.lastAssignedEventSeq ==
            snapshot.batch.lastAckedEventSeq) {
      return;
    }

    final opSeq = ++_nextOperationSeq;
    bool didSkip = false;
    NativeEventReplayResult? replayResult;
    final PersistedAppState committedState;

    try {
      committedState = await _store.update(
        (current) {
          if (_disposed) {
            didSkip = true;
            return null;
          }
          if (_recoveryPersistFailed) {
            throw StateError(
              'Cannot reconcile native events: initial recovery persistence failed ($_hydrationError)',
            );
          }
          final replay = NativeEventReplayer.replayBatch(
            baseState: current,
            batch: snapshot.batch,
            settings: settings,
            nativeAcceptedPlanGeneration: snapshot.acceptedPlanGeneration,
            reconcilePlanGenerationFloor: false,
            requireFinalPausedIfRunning: false,
            requireInterruptionOwnership: true,
          );
          replayResult = replay;
          if (!replay.changed) {
            didSkip = true;
            return null;
          }
          return replay.state;
        },
        fallbackIfMissing: _fallbackForUpdate,
      );
    } catch (error, stackTrace) {
      if (!_disposed) {
        _recordWriteFailure(error, stackTrace);
      }
      // Never acknowledge events when storage read/validation/persistence fails,
      // and never emit a rollback that would clobber live optimistic UI state.
      return;
    }

    if (_disposed) {
      return;
    }

    if (opSeq >= _lastCommittedSeq) {
      _lastCommittedSeq = opSeq;
    }

    final resolvedReplay = replayResult;
    if (resolvedReplay != null) {
      _lastReplayResult = resolvedReplay;
      _lastDiagnosticEvents = resolvedReplay.diagnosticEvents;
    }

    if (didSkip) {
      if (_initialEmptyState == null || committedState.revision > 0) {
        _lastCommittedState = committedState;
      }
    } else {
      _initialEmptyState = null;
      _lastCommittedState = committedState;
      if (opSeq == _nextOperationSeq) {
        _lastCheckpointMs = committedState.checkpointMs;
        _notifyStateListeners(committedState, isRollback: false);
      }
    }

    if (_disposed || _nativeJournalDegraded) {
      return;
    }

    final ackSeq = math.min(
      committedState.ackableEventSeq,
      snapshot.batch.lastAssignedEventSeq,
    );
    if (ackSeq > snapshot.batch.lastAckedEventSeq) {
      try {
        await _callWithTimeout(
          () => client.acknowledgeEvents(throughEventSeq: ackSeq),
          'acknowledgeEvents',
        );
        if (!_disposed) {
          _lastAckError = null;
        }
      } catch (error) {
        // Keep committed v3 state; persisted watermarks keep retry idempotent.
        if (!_disposed) {
          _lastAckError = error;
        }
      }
    }
  }

  Future<AppStateRecoveryResolution> _runSerializedStartupRecoveryAndReplay({
    required Settings settings,
    required AppStateRecoveryResolution fallbackResolution,
    required Completer<void> barrier,
  }) async {
    AppStateRecoveryResolution? resolvedInsideLock;
    bool loadedExisting = false;
    _ConsistentJournalSnapshot? journalSnapshot;
    NativeEventReplayResult? replayResult;

    try {
      final client = _nativeEventJournalClient;
      if (client != null) {
        journalSnapshot = await _fetchConsistentJournalSnapshot(client);
      }

      if (_disposed) {
        return fallbackResolution;
      }

      final snapshot = journalSnapshot;
      final persisted = await _store.recover((loaded) {
        loadedExisting = loaded.isFound;
        final legacyData = LegacyPersistedData.fromBackend(_legacyBackend);

        if (snapshot != null) {
          final isFreshMigratedOrCorrupt = !loaded.isFound;
          final PersistedAppState replayBase;
          final bool baseNeedsPersist;
          final RecoveryOutcome baseOutcome;
          final String? baseDiagnostics;

          if (loaded.isFound) {
            final diskState = loaded.state!;
            replayBase = diskState;
            baseNeedsPersist = false;
            baseOutcome = diskState.timer.isRunning
                ? RecoveryOutcome.recoveredFromRunningAggregate
                : RecoveryOutcome.cleanPaused;
            baseDiagnostics = null;
          } else {
            final baseResolution = AppStateRecoveryResolver.resolve(
              aggregateLoad: loaded,
              legacyData: legacyData,
              settings: settings,
            );
            replayBase = baseResolution.state;
            baseNeedsPersist = baseResolution.needsPersist;
            baseOutcome = baseResolution.outcome;
            baseDiagnostics = baseResolution.diagnostics;
          }

          final replay = NativeEventReplayer.replayBatch(
            baseState: replayBase,
            batch: snapshot.batch,
            settings: settings,
            nativeAcceptedPlanGeneration: snapshot.acceptedPlanGeneration,
            reconcilePlanGenerationFloor: isFreshMigratedOrCorrupt,
            requireFinalPausedIfRunning: true,
            requireInterruptionOwnership: false,
          );
          replayResult = replay;

          final needsPersist = baseNeedsPersist || replay.changed;
          resolvedInsideLock = AppStateRecoveryResolution(
            outcome: baseOutcome,
            state: replay.state,
            effectiveCutoffMs: replay.effectiveCutoffMs,
            newlyExpiredTaskIds: replay.newlyExpiredTaskIds,
            needsPersist: needsPersist,
            diagnostics: baseDiagnostics,
          );
          return needsPersist ? replay.state : null;
        }

        final resolution = AppStateRecoveryResolver.resolve(
          aggregateLoad: loaded,
          legacyData: legacyData,
          settings: settings,
        );
        resolvedInsideLock = resolution;
        return resolution.needsPersist ? resolution.state : null;
      });

      final finalResolution = resolvedInsideLock ?? fallbackResolution;
      _recoveryPersistFailed = false;
      _hydrationError = null;
      final resolvedReplay = replayResult;
      _lastReplayResult = resolvedReplay;
      _lastDiagnosticEvents = resolvedReplay != null
          ? resolvedReplay.diagnosticEvents
          : const <NativeEventRecord>[];

      final AppStateRecoveryResolution committedResolution;
      final PersistedAppState? committedState;
      if (persisted != null) {
        committedResolution = finalResolution.copyWith(
          state: persisted,
          needsPersist: false,
        );
        _recoveryResolution = committedResolution;
        _initialEmptyState = null;
        _lastCommittedState = persisted;
        committedState = persisted;
      } else {
        committedResolution = finalResolution;
        _recoveryResolution = finalResolution;
        if (loadedExisting) {
          _initialEmptyState = null;
          _lastCommittedState = finalResolution.state;
          committedState = finalResolution.state;
        } else if (finalResolution.outcome == RecoveryOutcome.initializedEmpty) {
          _initialEmptyState = finalResolution.state;
          committedState = null;
        } else {
          committedState = finalResolution.state;
        }
      }

      if (_disposed) {
        return committedResolution;
      }

      // Acknowledge strictly AFTER durable v3 persistence succeeds, outside
      // store._opChain, and never when native journal access degraded.
      if (client != null &&
          journalSnapshot != null &&
          !_nativeJournalDegraded &&
          committedState != null) {
        final ackSeq = math.min(
          committedState.ackableEventSeq,
          journalSnapshot.batch.lastAssignedEventSeq,
        );
        if (ackSeq > journalSnapshot.batch.lastAckedEventSeq) {
          try {
            await _callWithTimeout(
              () => client.acknowledgeEvents(throughEventSeq: ackSeq),
              'acknowledgeEvents',
            );
            if (!_disposed) {
              _lastAckError = null;
            }
          } catch (error) {
            // Do not roll back the already-committed v3 aggregate; persisted
            // watermarks keep retry on the next startup idempotent.
            if (!_disposed) {
              _lastAckError = error;
            }
          }
        }
      }

      if (!_disposed && persisted != null && _nextOperationSeq == 0) {
        _lastCheckpointMs = persisted.checkpointMs;
        _notifyStateListeners(persisted, isRollback: false);
      }
      return committedResolution;
    } catch (error, stackTrace) {
      _recoveryPersistFailed = true;
      _hydrationError = error;
      _recordWriteFailure(error, stackTrace);
      rethrow;
    } finally {
      _prePauseRunningContext = null;
      if (!barrier.isCompleted) {
        barrier.complete();
      }
    }
  }

  /// Brackets `getPendingEvents()` between two `getJournalStatus()` calls so
  /// `acceptedPlanGeneration` is proven to belong to the exact same logical
  /// journal snapshot as the returned batch. Retries on concurrent native
  /// mutations and degrades cleanly on timeout, error, or repeated mismatch.
  Future<_ConsistentJournalSnapshot?> _fetchConsistentJournalSnapshot(
    NativeEventJournalClient client,
  ) async {
    final attempts = maxConsistencyAttempts < 1 ? 1 : maxConsistencyAttempts;
    Object? lastMismatchError;

    try {
      for (var attempt = 0; attempt < attempts; attempt++) {
        if (_disposed) {
          return null;
        }

        final statusBefore = await _callWithTimeout(
          client.getJournalStatus,
          'getJournalStatus',
        );
        if (_disposed) {
          return null;
        }
        if (!statusBefore.health.isReadable) {
          _markJournalDegraded(
            statusBefore.errorMessage ??
                'Native journal is not readable (${statusBefore.health.id})',
          );
          return null;
        }

        final batch = await _callWithTimeout(
          client.getPendingEvents,
          'getPendingEvents',
        );
        if (_disposed) {
          return null;
        }
        if (!batch.health.isReadable) {
          _markJournalDegraded(
            'Native pending-events batch is not readable (${batch.health.id})',
          );
          return null;
        }

        final statusAfter = await _callWithTimeout(
          client.getJournalStatus,
          'getJournalStatus',
        );
        if (_disposed) {
          return null;
        }
        if (!statusAfter.health.isReadable) {
          _markJournalDegraded(
            statusAfter.errorMessage ??
                'Native journal became unreadable (${statusAfter.health.id})',
          );
          return null;
        }

        final isConsistent = statusBefore.health == batch.health &&
            batch.health == statusAfter.health &&
            statusBefore.lastAssignedEventSeq == batch.lastAssignedEventSeq &&
            batch.lastAssignedEventSeq == statusAfter.lastAssignedEventSeq &&
            statusBefore.lastAckedEventSeq == batch.lastAckedEventSeq &&
            batch.lastAckedEventSeq == statusAfter.lastAckedEventSeq &&
            statusBefore.acceptedPlanGeneration ==
                statusAfter.acceptedPlanGeneration &&
            statusAfter.acceptedPlanGeneration != null;

        if (isConsistent) {
          _nativeJournalDegraded = false;
          _lastJournalError = null;
          return _ConsistentJournalSnapshot(
            batch: batch,
            acceptedPlanGeneration: statusAfter.acceptedPlanGeneration!,
          );
        }

        lastMismatchError = StateError(
          'Native journal snapshot changed during startup read '
          '(attempt ${attempt + 1}/$attempts)',
        );
      }

      if (_disposed) {
        return null;
      }

      _markJournalDegraded(
        lastMismatchError ??
            StateError(
              'Native journal snapshot changed repeatedly during startup read',
            ),
      );
      return null;
    } catch (error) {
      if (!_disposed) {
        _markJournalDegraded(error);
      }
      return null;
    }
  }

  Future<T> _callWithTimeout<T>(
    Future<T> Function() action,
    String operationName,
  ) {
    if (_disposed) {
      return Future<T>.error(
        StateError('AppStateCoordinator disposed before $operationName'),
      );
    }

    final completer = Completer<T>();
    Timer? timer;
    late final void Function() cancel;

    void cleanup() {
      timer?.cancel();
      timer = null;
      _activeJournalCallCancellers.remove(cancel);
    }

    cancel = () {
      cleanup();
      if (!completer.isCompleted) {
        completer.completeError(
          StateError('AppStateCoordinator disposed during $operationName'),
        );
      }
    };

    _activeJournalCallCancellers.add(cancel);
    timer = Timer(journalCallTimeout, () {
      cleanup();
      if (!completer.isCompleted) {
        completer.completeError(
          TimeoutException(
            'Native journal $operationName timed out after '
            '${journalCallTimeout.inMilliseconds}ms',
            journalCallTimeout,
          ),
        );
      }
    });

    final Future<T> future;
    try {
      future = action();
    } catch (error, stackTrace) {
      cleanup();
      if (!completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
      return completer.future;
    }

    // Attach handlers directly so late completions or errors after timeout or
    // dispose are swallowed cleanly and never escape as unhandled zone errors.
    future.then(
      (value) {
        cleanup();
        if (!completer.isCompleted) {
          completer.complete(value);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        cleanup();
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      },
    );

    return completer.future;
  }

  void _markJournalDegraded(Object error) {
    _nativeJournalDegraded = true;
    _lastJournalError = error;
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
      final barrier = _startupBarrier;
      if (barrier != null && !barrier.isCompleted) {
        await barrier.future;
      }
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
        fallbackIfMissing: _fallbackForUpdate,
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

final class _ConsistentJournalSnapshot {
  const _ConsistentJournalSnapshot({
    required this.batch,
    required this.acceptedPlanGeneration,
  });

  final NativePendingEventsBatch batch;
  final int acceptedPlanGeneration;
}
