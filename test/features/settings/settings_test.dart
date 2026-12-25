import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' hide SystemSoundType;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tawt/core/theme/tawt_theme.dart';
import 'package:tawt/features/settings/data/settings_repository.dart';
import 'package:tawt/features/settings/domain/settings.dart';
import 'package:tawt/features/settings/presentation/settings_notifier.dart';
import 'package:tawt/features/settings/presentation/settings_page.dart';
import 'package:tawt/shared/background/background_control_client.dart';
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

    test('toJson and fromJson round-trip taskTimerMode, autoAdvance, sound URIs, and existing fields', () {
      const original = Settings(
        pomodoroLength: 40,
        shortBreakLength: 8,
        longBreakLength: 20,
        longBreakInterval: 3,
        autoAdvance: true,
        taskTimerMode: TaskTimerMode.stopwatch,
        autoAdvanceTask: false,
        soundEnabled: false,
        notificationSoundUri: 'content://media/internal/audio/media/10',
        alarmSoundUri: 'content://media/internal/audio/media/20',
        themeId: 'light',
        fontId: 'geist',
        updatedAtMs: 123456,
      );

      final json = original.toJson();
      expect(json['taskTimerMode'], 'stopwatch');
      expect(json['autoAdvance'], isTrue);
      expect(json.containsKey('autoStartBreak'), isFalse);
      expect(json.containsKey('autoStartPomodoro'), isFalse);
      expect(
        json['notificationSoundUri'],
        'content://media/internal/audio/media/10',
      );
      expect(json['alarmSoundUri'], 'content://media/internal/audio/media/20');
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

    test('SettingsNotifier updates and clears nullable sound URIs without affecting defaults', () async {
      final env = await createContainer({});
      final notifier = env.container.read(settingsProvider.notifier);

      expect(env.container.read(settingsProvider).notificationSoundUri, isNull);
      expect(env.container.read(settingsProvider).alarmSoundUri, isNull);

      notifier.updateSettings(
        notificationSoundUri: 'content://settings/system/notification_sound',
        alarmSoundUri: 'content://settings/system/alarm_alert',
      );
      await (env.container.read(settingsRepositoryProvider)
              as SharedPrefsSettingsRepository)
          .pendingWrites;

      var current = env.container.read(settingsProvider);
      expect(
        current.notificationSoundUri,
        'content://settings/system/notification_sound',
      );
      expect(current.alarmSoundUri, 'content://settings/system/alarm_alert');

      notifier.updateSettings(clearNotificationSoundUri: true);
      await (env.container.read(settingsRepositoryProvider)
              as SharedPrefsSettingsRepository)
          .pendingWrites;
      current = env.container.read(settingsProvider);
      expect(current.notificationSoundUri, isNull);
      expect(current.alarmSoundUri, 'content://settings/system/alarm_alert');

      notifier.updateSettings(clearAlarmSoundUri: true);
      await (env.container.read(settingsRepositoryProvider)
              as SharedPrefsSettingsRepository)
          .pendingWrites;
      current = env.container.read(settingsProvider);
      expect(current.alarmSoundUri, isNull);
    });
  });

  group('Stage D1 autoAdvance migration, crash safety & independence', () {
    test('migrates all four legacy autoStartBreak/autoStartPomodoro combinations', () {
      const cases = <({bool brk, bool pomo, bool expected})>[
        (brk: false, pomo: false, expected: false),
        (brk: false, pomo: true, expected: true),
        (brk: true, pomo: false, expected: true),
        (brk: true, pomo: true, expected: true),
      ];

      for (final c in cases) {
        final loaded = Settings.fromJson({
          'autoStartBreak': c.brk,
          'autoStartPomodoro': c.pomo,
        });
        expect(
          loaded.autoAdvance,
          c.expected,
          reason: 'break=${c.brk}, pomodoro=${c.pomo}',
        );
        final serialized = loaded.toJson();
        expect(serialized['autoAdvance'], c.expected);
        expect(serialized.containsKey('autoStartBreak'), isFalse);
        expect(serialized.containsKey('autoStartPomodoro'), isFalse);
      }
    });

    test('preserves already-valid autoAdvance verbatim even when legacy keys disagree', () {
      final keepFalse = Settings.fromJson({
        'autoAdvance': false,
        'autoStartBreak': true,
        'autoStartPomodoro': true,
      });
      expect(keepFalse.autoAdvance, isFalse);

      final keepTrue = Settings.fromJson({
        'autoAdvance': true,
        'autoStartBreak': false,
        'autoStartPomodoro': false,
      });
      expect(keepTrue.autoAdvance, isTrue);
    });

    test('sound URIs default to null, ignore blank/non-string values, and clear cleanly', () {
      const defaults = Settings();
      expect(defaults.notificationSoundUri, isNull);
      expect(defaults.alarmSoundUri, isNull);

      final blank = Settings.fromJson({
        'notificationSoundUri': '   ',
        'alarmSoundUri': 123,
      });
      expect(blank.notificationSoundUri, isNull);
      expect(blank.alarmSoundUri, isNull);

      final withUris = defaults.copyWith(
        notificationSoundUri: 'content://notif/1',
        alarmSoundUri: 'content://alarm/2',
      );
      expect(withUris.notificationSoundUri, 'content://notif/1');
      expect(withUris.alarmSoundUri, 'content://alarm/2');

      final cleared = withUris.copyWith(notificationSoundUri: null);
      expect(cleared.notificationSoundUri, isNull);
      expect(cleared.alarmSoundUri, 'content://alarm/2');
    });

    test('autoAdvance is independent of autoAdvanceTask and TaskTimerMode.stopwatch', () {
      const stopwatchAutoAdvance = Settings(
        taskTimerMode: TaskTimerMode.stopwatch,
        autoAdvanceTask: false,
        autoAdvance: true,
      );
      expect(stopwatchAutoAdvance.autoAdvance, isTrue);
      expect(stopwatchAutoAdvance.taskTimerMode, TaskTimerMode.stopwatch);
      expect(stopwatchAutoAdvance.autoAdvanceTask, isFalse);

      const timerBoth = Settings(
        taskTimerMode: TaskTimerMode.timer,
        autoAdvanceTask: true,
        autoAdvance: true,
      );
      final toStopwatch = timerBoth.copyWith(
        taskTimerMode: TaskTimerMode.stopwatch,
      );
      expect(toStopwatch.taskTimerMode, TaskTimerMode.stopwatch);
      expect(toStopwatch.autoAdvanceTask, isFalse);
      // Uncoupled: switching to Stopwatch must NOT turn off autoAdvance.
      expect(toStopwatch.autoAdvance, isTrue);
    });

    test('two-phase migration durably writes autoAdvance before retiring legacy keys', () async {
      SharedPreferences.setMockInitialValues({
        SharedPrefsSettingsRepository.storageKey: jsonEncode({
          'pomodoroLength': 30,
          'autoStartBreak': true,
          'autoStartPomodoro': false,
        }),
      });
      final prefs = await SharedPreferences.getInstance();
      final writes = <Map<String, dynamic>>[];

      final repo = SharedPrefsSettingsRepository(
        prefs,
        setStringOverride: (key, value) async {
          writes.add(jsonDecode(value) as Map<String, dynamic>);
          return prefs.setString(key, value);
        },
      );

      final result = repo.loadWithMigration();
      expect(result.settings.autoAdvance, isTrue);
      expect(result.needsMigrationWrite, isTrue);
      expect(result.needsLegacyKeyCleanup, isTrue);

      await repo.persistPendingMigration(result);

      expect(writes, hasLength(2));
      // Phase A: autoAdvance written WITH legacy keys still present.
      expect(writes[0]['autoAdvance'], isTrue);
      expect(writes[0]['autoStartBreak'], isTrue);
      expect(writes[0]['autoStartPomodoro'], isFalse);

      // Phase B: legacy keys retired after Phase A succeeded.
      expect(writes[1]['autoAdvance'], isTrue);
      expect(writes[1].containsKey('autoStartBreak'), isFalse);
      expect(writes[1].containsKey('autoStartPomodoro'), isFalse);

      // Subsequent load is a strict idempotent no-op.
      final second = repo.loadWithMigration();
      expect(second.settings.autoAdvance, isTrue);
      expect(second.hasPendingPersistence, isFalse);
      await repo.persistPendingMigration(second);
      expect(writes, hasLength(2));
    });

    test('Phase A write failure aborts Phase B and leaves legacy keys intact', () async {
      SharedPreferences.setMockInitialValues({
        SharedPrefsSettingsRepository.storageKey: jsonEncode({
          'autoStartBreak': false,
          'autoStartPomodoro': true,
        }),
      });
      final prefs = await SharedPreferences.getInstance();
      var attempts = 0;

      final repo = SharedPrefsSettingsRepository(
        prefs,
        setStringOverride: (key, value) async {
          attempts++;
          return false; // Simulate durable write failure on Phase A.
        },
      );

      final result = repo.loadWithMigration();
      await repo.persistPendingMigration(result);

      expect(attempts, 1);
      final onDisk = jsonDecode(
        prefs.getString(SharedPrefsSettingsRepository.storageKey)!,
      ) as Map<String, dynamic>;
      expect(onDisk.containsKey('autoAdvance'), isFalse);
      expect(onDisk['autoStartBreak'], isFalse);
      expect(onDisk['autoStartPomodoro'], isTrue);
    });

    test('recovery after crash between Phase A and Phase B preserves autoAdvance and cleans legacy keys', () async {
      // Simulate Phase A having committed autoAdvance: false while legacy keys lingered.
      SharedPreferences.setMockInitialValues({
        SharedPrefsSettingsRepository.storageKey: jsonEncode({
          'autoAdvance': false,
          'autoStartBreak': true,
          'autoStartPomodoro': true,
        }),
      });
      final prefs = await SharedPreferences.getInstance();
      final writes = <Map<String, dynamic>>[];

      final repo = SharedPrefsSettingsRepository(
        prefs,
        setStringOverride: (key, value) async {
          writes.add(jsonDecode(value) as Map<String, dynamic>);
          return prefs.setString(key, value);
        },
      );

      final result = repo.loadWithMigration();
      expect(result.settings.autoAdvance, isFalse);
      expect(result.needsMigrationWrite, isFalse);
      expect(result.needsLegacyKeyCleanup, isTrue);

      await repo.persistPendingMigration(result);

      expect(writes, hasLength(1));
      expect(writes.single['autoAdvance'], isFalse);
      expect(writes.single.containsKey('autoStartBreak'), isFalse);
      expect(writes.single.containsKey('autoStartPomodoro'), isFalse);
    });

    test('concurrent user update during Phase A prevents stale migration overwrite', () async {
      SharedPreferences.setMockInitialValues({
        SharedPrefsSettingsRepository.storageKey: jsonEncode({
          'autoStartBreak': true,
          'autoStartPomodoro': false,
        }),
      });
      final prefs = await SharedPreferences.getInstance();
      final phaseAStarted = Completer<void>();
      final releasePhaseA = Completer<void>();
      final writes = <Map<String, dynamic>>[];

      final repo = SharedPrefsSettingsRepository(
        prefs,
        setStringOverride: (key, value) async {
          final parsed = jsonDecode(value) as Map<String, dynamic>;
          writes.add(parsed);
          if (writes.length == 1) {
            phaseAStarted.complete();
            await releasePhaseA.future;
          }
          return prefs.setString(key, value);
        },
      );

      final loadResult = repo.loadWithMigration();
      expect(loadResult.settings.autoAdvance, isTrue);

      final migrationFuture = repo.persistPendingMigration(loadResult);
      await phaseAStarted.future;

      // User explicitly disables autoAdvance while migration Phase A is in flight.
      final saveFuture = repo.save(
        loadResult.settings.copyWith(autoAdvance: false, updatedAtMs: 999),
      );
      releasePhaseA.complete();

      await Future.wait([migrationFuture, saveFuture]);

      final finalOnDisk = jsonDecode(
        prefs.getString(SharedPrefsSettingsRepository.storageKey)!,
      ) as Map<String, dynamic>;
      expect(finalOnDisk['autoAdvance'], isFalse);
      expect(finalOnDisk['updatedAtMs'], 999);
      expect(finalOnDisk.containsKey('autoStartBreak'), isFalse);
      expect(finalOnDisk.containsKey('autoStartPomodoro'), isFalse);
    });
  });

  group('SettingsPage Android sound selection persistence (Stage D6)', () {
    const channel = MethodChannel(BackgroundControlClient.channelName);

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    testWidgets(
      'persists custom (>5s), silent, and default selections, preserves on cancel, and ignores duplicate taps',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        try {
          SharedPreferences.setMockInitialValues({});
          final prefs = await SharedPreferences.getInstance();
          final pendingCalls = <Completer<Object?>>[];
          final callTypes = <String>[];
          var nextResponse = <String, Object?>{};

          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, (call) async {
            expect(call.method, 'pickSystemSound');
            final args = call.arguments as Map<Object?, Object?>;
            callTypes.add(args['type'] as String);
            if (nextResponse['mode'] == 'delayed') {
              final c = Completer<Object?>();
              pendingCalls.add(c);
              return c.future;
            }
            if (nextResponse['mode'] == 'cancel') {
              throw PlatformException(
                code: 'SOUND_PICKER_CANCELLED',
                message: 'Cancelled',
                details: const <String, Object?>{
                  'errorCode': 'SOUND_PICKER_CANCELLED',
                },
              );
            }
            return nextResponse['payload'];
          });

          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                sharedPreferencesProvider.overrideWithValue(prefs),
                clockProvider.overrideWithValue(
                  _FixedClock(DateTime.utc(2026, 1, 1, 12)),
                ),
              ],
              child: MaterialApp(
                theme: TawtTheme.dark(),
                home: const SettingsPage(),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final container = ProviderScope.containerOf(
            tester.element(find.byType(SettingsPage)),
            listen: false,
          );

          // 1. User spends >5s picking a custom notification sound; double tap sends only 1 call.
          nextResponse = <String, Object?>{'mode': 'delayed'};
          final notifRow = find.text('Notification sound');
          await tester.ensureVisible(notifRow);
          await tester.tap(notifRow);
          await tester.pump();
          await tester.tap(notifRow);
          await tester.pump(const Duration(seconds: 7));
          expect(callTypes, <String>['notification']);

          pendingCalls.single.complete(<Object?, Object?>{
            'type': 'notification',
            'uri': 'content://media/internal/audio/media/42',
          });
          await tester.pumpAndSettle();
          await (container.read(settingsRepositoryProvider)
                  as SharedPrefsSettingsRepository)
              .pendingWrites;

          expect(
            container.read(settingsProvider).notificationSoundUri,
            'content://media/internal/audio/media/42',
          );
          expect(find.text('Custom'), findsOneWidget);
          expect(find.text('Sound picker unavailable'), findsNothing);

          // 2. Cancelling preserves the previously saved custom notification sound.
          nextResponse = <String, Object?>{'mode': 'cancel'};
          await tester.tap(notifRow);
          await tester.pumpAndSettle();
          expect(
            container.read(settingsProvider).notificationSoundUri,
            'content://media/internal/audio/media/42',
          );
          expect(find.text('Sound picker unavailable'), findsNothing);

          // 3. Selecting Silent persists 'silent' for alarm sound.
          nextResponse = <String, Object?>{
            'mode': 'immediate',
            'payload': <Object?, Object?>{
              'type': 'alarm',
              'uri': BackgroundControlConstants.silentSoundUri,
            },
          };
          final alarmRow = find.text('Alarm sound');
          await tester.ensureVisible(alarmRow);
          await tester.tap(alarmRow);
          await tester.pumpAndSettle();
          await (container.read(settingsRepositoryProvider)
                  as SharedPrefsSettingsRepository)
              .pendingWrites;

          expect(
            container.read(settingsProvider).alarmSoundUri,
            BackgroundControlConstants.silentSoundUri,
          );
          expect(find.text('Silent'), findsOneWidget);

          // 4. Selecting Default clears notification sound back to null and persists.
          nextResponse = <String, Object?>{
            'mode': 'immediate',
            'payload': <Object?, Object?>{
              'type': 'notification',
              'uri': null,
            },
          };
          await tester.ensureVisible(notifRow);
          await tester.tap(notifRow);
          await tester.pumpAndSettle();
          await (container.read(settingsRepositoryProvider)
                  as SharedPrefsSettingsRepository)
              .pendingWrites;

          expect(container.read(settingsProvider).notificationSoundUri, isNull);
          final saved = jsonDecode(
            prefs.getString(SharedPrefsSettingsRepository.storageKey)!,
          ) as Map<String, dynamic>;
          expect(saved['notificationSoundUri'], isNull);
          expect(
            saved['alarmSoundUri'],
            BackgroundControlConstants.silentSoundUri,
          );
          expect(find.text('Default'), findsOneWidget);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  });
}
