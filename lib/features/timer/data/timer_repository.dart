import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../shared/services/clock.dart';
import '../../settings/domain/settings.dart';
import '../domain/timer_engine.dart';
import '../domain/timer_state.dart';

class TimerSnapshot {
  const TimerSnapshot({
    required this.state,
    this.snapshotRevision = 0,
  });

  final TimerState state;
  final int snapshotRevision;
}

abstract interface class TimerRepository {
  /// Returns the unnormalized persisted [TimerState] before startup recovery,
  /// or `null` if no valid state is stored.
  TimerState? loadRaw();

  /// Returns the unnormalized persisted [TimerState] along with its
  /// [TimerSnapshot.snapshotRevision], or `null` if no valid state is stored.
  TimerSnapshot? loadRawSnapshot();

  TimerState load(Settings settings, Clock clock);
  Future<void> save(TimerState state, {int snapshotRevision = 0});
}

class SharedPrefsTimerRepository implements TimerRepository {
  SharedPrefsTimerRepository(this._prefs);

  static const String storageKey = 'tawt-timer-storage';

  final SharedPreferences _prefs;
  int _writeRevision = 0;
  Future<void> _saveChain = Future<void>.value();

  @override
  TimerState? loadRaw() => loadRawSnapshot()?.state;

  @override
  TimerSnapshot? loadRawSnapshot() {
    final raw = _prefs.getString(storageKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final rawRev = decoded['snapshotRevision'];
      final snapshotRevision = rawRev is int && rawRev >= 0 ? rawRev : 0;
      return TimerSnapshot(
        state: TimerState.fromJson(decoded),
        snapshotRevision: snapshotRevision,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  TimerState load(Settings settings, Clock clock) {
    final loaded = loadRaw();
    if (loaded == null) {
      return TimerState.initial(pomodoroMinutes: settings.pomodoroLength);
    }
    try {
      final fullDuration =
          TimerEngine.durationMinutesFor(loaded.mode, settings) * 60;

      // Conservative recovery: never consume wall-clock time without a valid
      // committed checkpoint. ColdStartRecoveryProvider handles checkpointed
      // recovery.
      final remaining =
          loaded.remainingSeconds > 0 ? loaded.remainingSeconds : fullDuration;

      return loaded.copyWith(
        remainingSeconds: remaining.clamp(0, 90 * 60),
        running: false,
        startTimestampMs: () => null,
        endTimestampMs: () => null,
      );
    } catch (_) {
      return TimerState.initial(pomodoroMinutes: settings.pomodoroLength);
    }
  }

  @override
  Future<void> save(TimerState state, {int snapshotRevision = 0}) {
    final encoded = jsonEncode({
      ...state.toJson(),
      'snapshotRevision': snapshotRevision < 0 ? 0 : snapshotRevision,
    });
    final writeRev = ++_writeRevision;
    _saveChain = _saveChain.catchError((_) {}).then((_) async {
      if (writeRev != _writeRevision) return;
      await _prefs.setString(storageKey, encoded);
    });
    return _saveChain;
  }
}
