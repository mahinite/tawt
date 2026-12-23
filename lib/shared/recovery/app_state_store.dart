import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'persisted_app_state.dart';

/// Minimal key-value storage boundary backing [AppStateStore] and read-only
/// legacy migration inspection.
///
/// Decoupling this interface keeps concurrency and failure-injection tests
/// independent of platform channels.
abstract interface class KeyValueStorageBackend {
  String? readString(String key);

  /// Persists [value] under [key].
  ///
  /// Returns `false` or throws if the underlying platform store reports a write
  /// failure.
  Future<bool> writeString(String key, String value);
}

/// [SharedPreferences]-backed implementation of [KeyValueStorageBackend].
///
/// Platform atomicity note: storing the aggregate under a single key eliminates
/// multi-key tearing between tasks, timer state, and checkpoint metadata.
/// However, `SharedPreferences` itself does not guarantee identical OS-level
/// crash atomicity across every Flutter platform (for example, Android applies
/// edits asynchronously to an XML file written via temp file + rename, while
/// web `localStorage` and desktop JSON files have different durability
/// semantics).
class SharedPrefsKeyValueBackend implements KeyValueStorageBackend {
  SharedPrefsKeyValueBackend(this._prefs);

  final SharedPreferences _prefs;

  @override
  String? readString(String key) => _prefs.getString(key);

  @override
  Future<bool> writeString(String key, String value) {
    return _prefs.setString(key, value);
  }
}

enum AppStateLoadStatus {
  found,
  missing,
  corrupt,
}

@immutable
final class AppStateLoadResult {
  const AppStateLoadResult({
    required this.status,
    this.state,
    this.rawPayload,
  });

  final AppStateLoadStatus status;
  final PersistedAppState? state;
  final String? rawPayload;

  bool get isFound => status == AppStateLoadStatus.found && state != null;
  bool get isMissing => status == AppStateLoadStatus.missing;
  bool get isCorrupt => status == AppStateLoadStatus.corrupt;
}

/// Single authoritative, serialized store for [PersistedAppState].
///
/// All read-modify-write operations execute exclusively through an internal
/// FIFO async lock so concurrent callers (for example, task and timer updates)
/// cannot read the same revision and overwrite each other's changes.
abstract interface class AppStateStore {
  AppStateLoadResult load();

  /// Executes a serialized read-modify-write transaction against the latest
  /// persisted aggregate.
  ///
  /// [transform] receives the fresh aggregate read inside the lock. Returning
  /// `null` skips persistence and returns the unchanged current state.
  /// Otherwise, the returned state is validated, assigned the next monotonic
  /// revision (`current.revision + 1`), and persisted before the returned
  /// [Future] completes.
  ///
  /// Throws (and does not advance any persisted state) if validation fails or
  /// the underlying write returns `false` / throws.
  Future<PersistedAppState> update(
    PersistedAppState? Function(PersistedAppState current) transform, {
    PersistedAppState Function()? fallbackIfMissing,
  });

  /// Writes an initial, migrated, or recovered aggregate inside the same
  /// exclusive lock as [update].
  ///
  /// Assigns a monotonic revision strictly greater than any valid aggregate
  /// currently stored on disk (or at least `max(state.revision, 1)` if missing
  /// or corrupt).
  Future<PersistedAppState> writeState(PersistedAppState state);

  /// Executes cold-start load, resolution, and optional persistence inside the
  /// same exclusive FIFO lock as [update] and [writeState].
  ///
  /// [resolve] receives the fresh [AppStateLoadResult] read inside the lock.
  /// Returning `null` skips persistence and completes with `null`. Returning a
  /// non-null [PersistedAppState] validates it, assigns a monotonic revision
  /// strictly greater than any valid aggregate currently on disk (or at least
  /// `max(state.revision, 1)` when missing or corrupt), and persists it before
  /// the lock is released.
  Future<PersistedAppState?> recover(
    PersistedAppState? Function(AppStateLoadResult loaded) resolve,
  );
}

class SharedPrefsAppStateStore implements AppStateStore {
  SharedPrefsAppStateStore(
    this._backend, {
    this.storageKey = PersistedAppState.storageKey,
  });

  factory SharedPrefsAppStateStore.fromSharedPreferences(
    SharedPreferences prefs, {
    String storageKey = PersistedAppState.storageKey,
  }) {
    return SharedPrefsAppStateStore(
      SharedPrefsKeyValueBackend(prefs),
      storageKey: storageKey,
    );
  }

  final KeyValueStorageBackend _backend;
  final String storageKey;

  /// Serializes every read-modify-write operation end-to-end so no two callers
  /// can interleave their read and write steps.
  Future<void> _opChain = Future<void>.value();

  @override
  AppStateLoadResult load() {
    final raw = _backend.readString(storageKey);
    if (raw == null || raw.isEmpty) {
      return const AppStateLoadResult(status: AppStateLoadStatus.missing);
    }
    try {
      final decoded = jsonDecode(raw);
      final parsed = PersistedAppState.tryFromJson(decoded);
      if (parsed == null) {
        return AppStateLoadResult(
          status: AppStateLoadStatus.corrupt,
          rawPayload: raw,
        );
      }
      return AppStateLoadResult(
        status: AppStateLoadStatus.found,
        state: parsed,
        rawPayload: raw,
      );
    } catch (_) {
      return AppStateLoadResult(
        status: AppStateLoadStatus.corrupt,
        rawPayload: raw,
      );
    }
  }

  @override
  Future<PersistedAppState> update(
    PersistedAppState? Function(PersistedAppState current) transform, {
    PersistedAppState Function()? fallbackIfMissing,
  }) {
    return _enqueue(() async {
      final loaded = load();
      final PersistedAppState current;
      if (loaded.isFound) {
        current = loaded.state!;
      } else if (loaded.isMissing && fallbackIfMissing != null) {
        current = fallbackIfMissing();
      } else {
        throw StateError(
          'Cannot update PersistedAppState: storage key "$storageKey" is ${loaded.status.name}',
        );
      }

      final nextCandidate = transform(current);
      if (nextCandidate == null) {
        return current;
      }

      final nextState = nextCandidate.copyWith(
        schemaVersion: PersistedAppState.currentSchemaVersion,
        revision: current.revision + 1,
      );
      _assertValid(nextState);
      if (loaded.isFound) {
        _assertMonotonicProgress(current: loaded.state!, next: nextState);
      }
      await _persistOrThrow(nextState);
      return nextState;
    });
  }

  @override
  Future<PersistedAppState> writeState(PersistedAppState state) {
    return _enqueue(() async {
      final loaded = load();
      return _persistWithMonotonicRevision(loaded, state);
    });
  }

  @override
  Future<PersistedAppState?> recover(
    PersistedAppState? Function(AppStateLoadResult loaded) resolve,
  ) {
    return _enqueue(() async {
      final loaded = load();
      final candidate = resolve(loaded);
      if (candidate == null) {
        return null;
      }
      return _persistWithMonotonicRevision(loaded, candidate);
    });
  }

  Future<PersistedAppState> _persistWithMonotonicRevision(
    AppStateLoadResult loaded,
    PersistedAppState state,
  ) async {
    final nextRevision = loaded.isFound
        ? math.max(state.revision, loaded.state!.revision + 1)
        : math.max(state.revision, 1);

    final nextState = state.copyWith(
      schemaVersion: PersistedAppState.currentSchemaVersion,
      revision: nextRevision,
    );
    _assertValid(nextState);
    if (loaded.isFound) {
      _assertMonotonicProgress(current: loaded.state!, next: nextState);
    }
    await _persistOrThrow(nextState);
    return nextState;
  }

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _opChain = _opChain.then((_) async {
      try {
        final result = await action();
        completer.complete(result);
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  void _assertValid(PersistedAppState state) {
    final error = PersistedAppState.validate(state);
    if (error != null) {
      throw StateError('Invalid PersistedAppState: $error');
    }
  }

  void _assertMonotonicProgress({
    required PersistedAppState current,
    required PersistedAppState next,
  }) {
    if (next.lastTaskEventSeq < current.lastTaskEventSeq) {
      throw StateError(
        'Cannot regress lastTaskEventSeq '
        '(${next.lastTaskEventSeq} < ${current.lastTaskEventSeq})',
      );
    }
    if (next.lastTimerEventSeq < current.lastTimerEventSeq) {
      throw StateError(
        'Cannot regress lastTimerEventSeq '
        '(${next.lastTimerEventSeq} < ${current.lastTimerEventSeq})',
      );
    }
    if (next.cancelledThroughPlanGeneration <
        current.cancelledThroughPlanGeneration) {
      throw StateError(
        'Cannot regress cancelledThroughPlanGeneration '
        '(${next.cancelledThroughPlanGeneration} < '
        '${current.cancelledThroughPlanGeneration})',
      );
    }
    if (next.highestKnownPlanGeneration < current.highestKnownPlanGeneration) {
      throw StateError(
        'Cannot regress highestKnownPlanGeneration '
        '(${next.highestKnownPlanGeneration} < '
        '${current.highestKnownPlanGeneration})',
      );
    }
  }

  Future<void> _persistOrThrow(PersistedAppState state) async {
    final encoded = jsonEncode(state.toJson());
    final ok = await _backend.writeString(storageKey, encoded);
    if (!ok) {
      throw StateError('Failed to persist PersistedAppState to "$storageKey"');
    }
  }
}
