import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../shared/services/clock.dart';
import '../../settings/domain/settings.dart';
import '../domain/timer_engine.dart';
import '../domain/timer_state.dart';

abstract interface class TimerRepository {
  TimerState load(Settings settings, Clock clock);
  Future<void> save(TimerState state);
}

class SharedPrefsTimerRepository implements TimerRepository {
  SharedPrefsTimerRepository(this._prefs);

  static const String storageKey = 'tawt-timer-storage';

  final SharedPreferences _prefs;

  @override
  TimerState load(Settings settings, Clock clock) {
    final raw = _prefs.getString(storageKey);
    if (raw == null || raw.isEmpty) {
      return TimerState.initial(pomodoroMinutes: settings.pomodoroLength);
    }
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final loaded = TimerState.fromJson(decoded);
      final fullDuration =
          TimerEngine.durationMinutesFor(loaded.mode, settings) * 60;

      int remaining = loaded.remainingSeconds;
      if (loaded.running && loaded.endTimestampMs != null) {
        final diffMs = loaded.endTimestampMs! - clock.nowMs();
        remaining = diffMs <= 0 ? 0 : diffMs ~/ 1000;
      }

      if (remaining <= 0) {
        remaining = fullDuration;
      }

      // Always restore paused on cold process start (matches legacy behavior)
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
  Future<void> save(TimerState state) async {
    await _prefs.setString(storageKey, jsonEncode(state.toJson()));
  }
}
