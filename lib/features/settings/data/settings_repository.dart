import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../domain/settings.dart';

typedef SettingsStringWriter = Future<bool> Function(String key, String value);

/// Result of inspecting persisted settings JSON for Stage D1 `autoAdvance`
/// migration and legacy-key cleanup.
@immutable
class SettingsLoadResult {
  const SettingsLoadResult({
    required this.settings,
    required this.needsMigrationWrite,
    required this.needsLegacyKeyCleanup,
  });

  final Settings settings;
  final bool needsMigrationWrite;
  final bool needsLegacyKeyCleanup;

  bool get hasPendingPersistence =>
      needsMigrationWrite || needsLegacyKeyCleanup;
}

abstract interface class SettingsRepository {
  Settings load();
  Future<void> save(Settings settings);
}

class SharedPrefsSettingsRepository implements SettingsRepository {
  SharedPrefsSettingsRepository(
    this._prefs, {
    SettingsStringWriter? setStringOverride,
    // ignore: prefer_initializing_formals
  }) : _setStringOverride = setStringOverride;

  static const String storageKey = 'tawt-settings-storage';

  final SharedPreferences _prefs;
  final SettingsStringWriter? _setStringOverride;

  Future<void> _writeChain = Future<void>.value();
  int _saveEpoch = 0;

  @visibleForTesting
  Future<void> get pendingWrites => _writeChain;

  @override
  Settings load() => loadWithMigration().settings;

  /// Parses persisted settings and classifies whether a two-phase
  /// `autoAdvance` migration write or legacy-key cleanup is needed.
  ///
  /// Never writes synchronously inside [loadWithMigration] so callers (such as
  /// `SettingsNotifier.build`) can schedule [persistPendingMigration] safely.
  SettingsLoadResult loadWithMigration() {
    final raw = _prefs.getString(storageKey);
    if (raw == null || raw.isEmpty) {
      return const SettingsLoadResult(
        settings: Settings(),
        needsMigrationWrite: false,
        needsLegacyKeyCleanup: false,
      );
    }

    final decoded = _tryDecodeObject(raw);
    if (decoded == null) {
      return const SettingsLoadResult(
        settings: Settings(),
        needsMigrationWrite: false,
        needsLegacyKeyCleanup: false,
      );
    }

    final hasValidAutoAdvance = Settings.hasValidAutoAdvanceKey(decoded);
    final hasLegacyKeys = Settings.hasLegacyAutoStartKeys(decoded);
    final settings = Settings.fromJson(decoded);

    if (hasValidAutoAdvance) {
      return SettingsLoadResult(
        settings: settings,
        needsMigrationWrite: false,
        needsLegacyKeyCleanup: hasLegacyKeys,
      );
    }

    return SettingsLoadResult(
      settings: settings,
      needsMigrationWrite: hasLegacyKeys || decoded.containsKey(Settings.autoAdvanceKey),
      needsLegacyKeyCleanup: hasLegacyKeys,
    );
  }

  /// Runs pending two-phase `autoAdvance` migration or legacy-key cleanup on
  /// the serialized write queue.
  ///
  /// - Phase A durably writes `'autoAdvance'` while retaining legacy keys so
  ///   any crash or write failure before commit preserves legacy inputs.
  /// - Phase B retires `'autoStartBreak'` and `'autoStartPomodoro'` only after
  ///   Phase A commits (`setString` returns `true`).
  /// - Aborts before mutating if a newer explicit [save] was queued after load,
  ///   preventing stale startup snapshots from overwriting user changes.
  Future<void> persistPendingMigration(SettingsLoadResult loadResult) {
    if (!loadResult.hasPendingPersistence) {
      return Future<void>.value();
    }
    final capturedEpoch = _saveEpoch;
    return _enqueue(() async {
      // A newer explicit user save supersedes startup migration; that save
      // itself enforces Phase A/B if legacy keys are still present on disk.
      if (_saveEpoch != capturedEpoch) {
        return;
      }

      final currentRaw = _prefs.getString(storageKey);
      if (currentRaw == null || currentRaw.isEmpty) {
        return;
      }
      final currentMap = _tryDecodeObject(currentRaw);
      if (currentMap == null) {
        return;
      }

      final hasValidAutoAdvance = Settings.hasValidAutoAdvanceKey(currentMap);
      final hasLegacyKeys = Settings.hasLegacyAutoStartKeys(currentMap);

      if (hasValidAutoAdvance) {
        if (!hasLegacyKeys) {
          // Already migrated and cleaned up; strict no-op.
          return;
        }
        // Preserve stored 'autoAdvance' verbatim and only retire lingering
        // legacy keys (Phase B recovery after an earlier crash post-Phase-A).
        final cleaned = Settings.fromJson(currentMap).toJson();
        cleaned[Settings.autoAdvanceKey] = currentMap[Settings.autoAdvanceKey];
        if (_saveEpoch != capturedEpoch) {
          return;
        }
        await _writeJson(cleaned);
        return;
      }

      final migrated = Settings.fromJson(currentMap);

      // Phase A: durably persist 'autoAdvance' while keeping legacy keys intact.
      final staged = Map<String, dynamic>.from(migrated.toJson());
      if (currentMap.containsKey(Settings.legacyAutoStartBreakKey)) {
        staged[Settings.legacyAutoStartBreakKey] =
            currentMap[Settings.legacyAutoStartBreakKey];
      }
      if (currentMap.containsKey(Settings.legacyAutoStartPomodoroKey)) {
        staged[Settings.legacyAutoStartPomodoroKey] =
            currentMap[Settings.legacyAutoStartPomodoroKey];
      }

      final phaseACommitted = await _writeJson(staged);
      if (!phaseACommitted) {
        // Leave legacy keys untouched on failure so next launch retries safely.
        return;
      }

      // Guard Phase B against a user save that arrived during Phase A's await.
      if (_saveEpoch != capturedEpoch) {
        return;
      }

      // Phase B: retire legacy keys now that 'autoAdvance' is durably stored.
      await _writeJson(migrated.toJson());
    });
  }

  @override
  Future<void> save(Settings settings) {
    final writeEpoch = ++_saveEpoch;
    return _enqueue(() async {
      // Coalesce superseded queued writes so an older edit never overwrites a
      // newer one.
      if (writeEpoch != _saveEpoch) {
        return;
      }

      final currentRaw = _prefs.getString(storageKey);
      final currentMap =
          currentRaw != null && currentRaw.isNotEmpty ? _tryDecodeObject(currentRaw) : null;

      final needsStagedPhaseA = currentMap != null &&
          !Settings.hasValidAutoAdvanceKey(currentMap) &&
          Settings.hasLegacyAutoStartKeys(currentMap);

      if (needsStagedPhaseA) {
        // Preserve crash-safe durable-write-before-retire even when the user
        // toggles a setting before startup migration finishes.
        final staged = Map<String, dynamic>.from(settings.toJson());
        if (currentMap.containsKey(Settings.legacyAutoStartBreakKey)) {
          staged[Settings.legacyAutoStartBreakKey] =
              currentMap[Settings.legacyAutoStartBreakKey];
        }
        if (currentMap.containsKey(Settings.legacyAutoStartPomodoroKey)) {
          staged[Settings.legacyAutoStartPomodoroKey] =
              currentMap[Settings.legacyAutoStartPomodoroKey];
        }
        final phaseACommitted = await _writeJson(staged);
        if (!phaseACommitted) {
          return;
        }
        if (writeEpoch != _saveEpoch) {
          return;
        }
      }

      await _writeJson(settings.toJson());
    });
  }

  Future<void> _enqueue(Future<void> Function() task) {
    final completer = Completer<void>();
    _writeChain = _writeChain.then((_) async {
      try {
        await task();
        completer.complete();
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  Future<bool> _writeJson(Map<String, dynamic> map) {
    final encoded = jsonEncode(map);
    final override = _setStringOverride;
    if (override != null) {
      return override(storageKey, encoded);
    }
    return _prefs.setString(storageKey, encoded);
  }

  static Map<String, dynamic>? _tryDecodeObject(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
      return null;
    } catch (_) {
      return null;
    }
  }
}
