import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../domain/settings.dart';

abstract interface class SettingsRepository {
  Settings load();
  Future<void> save(Settings settings);
}

class SharedPrefsSettingsRepository implements SettingsRepository {
  SharedPrefsSettingsRepository(this._prefs);

  static const String storageKey = 'tawt-settings-storage';

  final SharedPreferences _prefs;

  @override
  Settings load() {
    final raw = _prefs.getString(storageKey);
    if (raw == null || raw.isEmpty) {
      return const Settings();
    }
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return Settings.fromJson(decoded);
    } catch (_) {
      return const Settings();
    }
  }

  @override
  Future<void> save(Settings settings) async {
    await _prefs.setString(storageKey, jsonEncode(settings.toJson()));
  }
}
