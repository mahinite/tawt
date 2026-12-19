import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tawt/features/settings/data/settings_repository.dart';
import 'package:tawt/features/settings/domain/settings.dart';
import 'package:tawt/features/settings/presentation/settings_notifier.dart';
import 'package:tawt/shared/providers/app_providers.dart';
import 'package:tawt/shared/services/clock.dart';

class _FixedClock implements Clock {
  const _FixedClock(this._now);
  final DateTime _now;

  @override
  DateTime now() => _now;

  @override
  int nowMs() => _now.millisecondsSinceEpoch;
}

void main() {
  group('TaskTimerMode & Settings domain invariant', () {
    test('defaults to Timer mode with autoAdvanceTask disabled', () {
      const settings = Settings();
      expect(settings.taskTimerMode, TaskTimerMode.timer);
      expect(settings.autoAdvanceTask, isFalse);
    });

    test('TaskTimerMode.fromId falls back to timer for null or unknown values', () {
      expect(TaskTimerMode.fromId('timer'), TaskTimerMode.timer);
      expect(TaskTimerMode.fromId('stopwatch'), TaskTimerMode.stopwatch);
      expect(TaskTimerMode.fromId(null), TaskTimerMode.timer);
      expect(TaskTimerMode.fromId(''), TaskTimerMode.timer);
      expect(TaskTimerMode.fromId('unknown'), TaskTimerMode.timer);
    });

    test('copyWith allows valid mode and advancement transitions', () {
      const initial = Settings();

      final stopwatchManual = initial.copyWith(
        taskTimerMode: TaskTimerMode.stopwatch,
      );
      expect(stopwatchManual.taskTimerMode, TaskTimerMode.stopwatch);
      expect(stopwatchManual.autoAdvanceTask, isFalse);

      final timerAuto = initial.copyWith(autoAdvanceTask: true);
      expect(timerAuto.taskTimerMode, TaskTimerMode.timer);
      expect(timerAuto.autoAdvanceTask, isTrue);

      final backToTimer = stopwatchManual.copyWith(
        taskTimerMode: TaskTimerMode.timer,
      );
      expect(backToTimer.taskTimerMode, TaskTimerMode.timer);
      expect(backToTimer.autoAdvanceTask, isFalse);
    });

    test('switching to Stopwatch disables autoAdvanceTask', () {
      const timerAuto = Settings(
        taskTimerMode: TaskTimerMode.timer,
        autoAdvanceTask: true,
      );

      final switched = timerAuto.copyWith(
        taskTimerMode: TaskTimerMode.stopwatch,
      );

      expect(switched.taskTimerMode, TaskTimerMode.stopwatch);
      expect(switched.autoAdvanceTask, isFalse);
    });

    test('enabling autoAdvanceTask while in Stopwatch switches to Timer', () {
      const stopwatchManual = Settings(
        taskTimerMode: TaskTimerMode.stopwatch,
        autoAdvanceTask: false,
      );

      final switched = stopwatchManual.copyWith(autoAdvanceTask: true);

      expect(switched.taskTimerMode, TaskTimerMode.timer);
      expect(switched.autoAdvanceTask, isTrue);
    });

    test('copyWith rejects simultaneous Stopwatch + Auto Advance by normalizing to Timer + Auto', () {
      const initial = Settings();

      final normalized = initial.copyWith(
        taskTimerMode: TaskTimerMode.stopwatch,
        autoAdvanceTask: true,
      );

      expect(normalized.taskTimerMode, TaskTimerMode.timer);
      expect(normalized.autoAdvanceTask, isTrue);
    });

    test('direct invalid Settings construction throws assertion error', () {
      expect(
        () => Settings(
          taskTimerMode: TaskTimerMode.stopwatch,
          autoAdvanceTask: true,
        ),
        throwsAssertionError,
      );
    });

    test('equality and hashCode include taskTimerMode', () {
      const timer = Settings(taskTimerMode: TaskTimerMode.timer);
      const stopwatch = Settings(taskTimerMode: TaskTimerMode.stopwatch);

      expect(timer, isNot(stopwatch));
      expect(timer.hashCode, isNot(stopwatch.hashCode));
      expect(
        stopwatch,
        const Settings(taskTimerMode: TaskTimerMode.stopwatch),
      );
    });

    test('toJson and fromJson round-trip taskTimerMode and existing fields', () {
      const original = Settings(
        pomodoroLength: 40,
        shortBreakLength: 8,
        longBreakLength: 20,
        longBreakInterval: 3,
        autoStartBreak: true,
        autoStartPomodoro: true,
        taskTimerMode: TaskTimerMode.stopwatch,
        autoAdvanceTask: false,
        soundEnabled: false,
        themeId: 'light',
        fontId: 'geist',
        updatedAtMs: 123456,
      );

      final json = original.toJson();
      expect(json['taskTimerMode'], 'stopwatch');
      expect(json['autoAdvanceTask'], isFalse);

      final restored = Settings.fromJson(json);
      expect(restored, original);
    });

    test('legacy settings without taskTimerMode load as Timer and preserve values', () {
      final legacyManual = Settings.fromJson({
        'pomodoroLength': 35,
        'autoAdvanceTask': false,
        'themeId': 'light',
        'soundEnabled': false,
      });
      expect(legacyManual.taskTimerMode, TaskTimerMode.timer);
      expect(legacyManual.autoAdvanceTask, isFalse);
      expect(legacyManual.pomodoroLength, 35);
      expect(legacyManual.themeId, 'light');
      expect(legacyManual.soundEnabled, isFalse);

      final legacyAuto = Settings.fromJson({
        'pomodoroLength': 50,
        'autoAdvanceTask': true,
        'longBreakInterval': 2,
      });
      expect(legacyAuto.taskTimerMode, TaskTimerMode.timer);
      expect(legacyAuto.autoAdvanceTask, isTrue);
      expect(legacyAuto.pomodoroLength, 50);
      expect(legacyAuto.longBreakInterval, 2);
    });

    test('unknown or non-string taskTimerMode falls back to Timer without losing other settings', () {
      for (final badValue in <Object?>['countdown', '', null, 42, true]) {
        final loaded = Settings.fromJson({
          'pomodoroLength': 30,
          'taskTimerMode': badValue,
          'autoAdvanceTask': true,
          'themeId': 'light',
        });

        expect(loaded.taskTimerMode, TaskTimerMode.timer, reason: 'bad=$badValue');
        expect(loaded.autoAdvanceTask, isTrue, reason: 'bad=$badValue');
        expect(loaded.pomodoroLength, 30, reason: 'bad=$badValue');
        expect(loaded.themeId, 'light', reason: 'bad=$badValue');
      }
    });

    test('invalid persisted Stopwatch + Auto Advance normalizes safely to Timer + Auto', () {
      final loaded = Settings.fromJson({
        'pomodoroLength': 45,
        'taskTimerMode': 'stopwatch',
        'autoAdvanceTask': true,
        'themeId': 'light',
      });

      expect(loaded.taskTimerMode, TaskTimerMode.timer);
      expect(loaded.autoAdvanceTask, isTrue);
      expect(loaded.pomodoroLength, 45);
      expect(loaded.themeId, 'light');
    });

    test('non-boolean autoAdvanceTask falls back safely without discarding other settings', () {
      final loaded = Settings.fromJson({
        'pomodoroLength': 20,
        'taskTimerMode': 'stopwatch',
        'autoAdvanceTask': 'yes',
      });

      expect(loaded.taskTimerMode, TaskTimerMode.stopwatch);
      expect(loaded.autoAdvanceTask, isFalse);
      expect(loaded.pomodoroLength, 20);
    });
  });

  group('SettingsNotifier & SharedPrefsSettingsRepository persistence', () {
    Future<({ProviderContainer container, SharedPreferences prefs})>
        createContainer(Map<String, Object> initialPrefs) async {
      SharedPreferences.setMockInitialValues(initialPrefs);
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          clockProvider.overrideWithValue(
            _FixedClock(DateTime.utc(2026, 1, 1, 12)),
          ),
        ],
      );
      addTearDown(container.dispose);
      return (container: container, prefs: prefs);
    }

    test('loads legacy stored payload as Timer mode without discarding settings', () async {
      final legacyPayload = jsonEncode({
        'pomodoroLength': 30,
        'autoAdvanceTask': true,
        'themeId': 'light',
      });
      final env = await createContainer({
        SharedPrefsSettingsRepository.storageKey: legacyPayload,
      });

      final loaded = env.container.read(settingsProvider);
      expect(loaded.taskTimerMode, TaskTimerMode.timer);
      expect(loaded.autoAdvanceTask, isTrue);
      expect(loaded.pomodoroLength, 30);
      expect(loaded.themeId, 'light');
    });

    test('normalizes invalid persisted combo on load and persists valid transitions on update', () async {
      final invalidPayload = jsonEncode({
        'pomodoroLength': 40,
        'taskTimerMode': 'stopwatch',
        'autoAdvanceTask': true,
        'themeId': 'dark',
      });
      final env = await createContainer({
        SharedPrefsSettingsRepository.storageKey: invalidPayload,
      });

      final notifier = env.container.read(settingsProvider.notifier);
      final loaded = env.container.read(settingsProvider);
      expect(loaded.taskTimerMode, TaskTimerMode.timer);
      expect(loaded.autoAdvanceTask, isTrue);
      expect(loaded.pomodoroLength, 40);

      // Switching to Stopwatch disables Auto Advance and persists valid state
      notifier.updateSettings(taskTimerMode: TaskTimerMode.stopwatch);
      await Future<void>.delayed(Duration.zero);

      final afterStopwatch = env.container.read(settingsProvider);
      expect(afterStopwatch.taskTimerMode, TaskTimerMode.stopwatch);
      expect(afterStopwatch.autoAdvanceTask, isFalse);

      final savedAfterStopwatch = jsonDecode(
        env.prefs.getString(SharedPrefsSettingsRepository.storageKey)!,
      ) as Map<String, dynamic>;
      expect(savedAfterStopwatch['taskTimerMode'], 'stopwatch');
      expect(savedAfterStopwatch['autoAdvanceTask'], isFalse);

      // Enabling Auto Advance switches back to Timer and persists valid state
      notifier.updateSettings(autoAdvanceTask: true);
      await Future<void>.delayed(Duration.zero);

      final afterAuto = env.container.read(settingsProvider);
      expect(afterAuto.taskTimerMode, TaskTimerMode.timer);
      expect(afterAuto.autoAdvanceTask, isTrue);

      final savedAfterAuto = jsonDecode(
        env.prefs.getString(SharedPrefsSettingsRepository.storageKey)!,
      ) as Map<String, dynamic>;
      expect(savedAfterAuto['taskTimerMode'], 'timer');
      expect(savedAfterAuto['autoAdvanceTask'], isTrue);
    });
  });
}
