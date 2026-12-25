import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tawt/app.dart';
import 'package:tawt/features/timer/domain/timer_mode.dart';
import 'package:tawt/features/timer/presentation/timer_notifier.dart';
import 'package:tawt/shared/providers/app_providers.dart';
import 'package:tawt/shared/recovery/app_state_recovery.dart';
import 'package:tawt/shared/recovery/persisted_app_state.dart';
import 'package:tawt/shared/services/clock.dart';
import 'package:tawt/shared/services/notification_service.dart';
import 'package:tawt/shared/services/sound_service.dart';

class _RecordingNotifications implements NotificationService {
  int cancelCount = 0;
  int scheduleCount = 0;

  @override
  Future<void> init() async {}

  @override
  Future<void> requestPermissionsIfNeeded() async {}

  @override
  Future<void> scheduleSessionEnd({
    required int endTimestampMs,
    required TimerMode completedMode,
  }) async {
    scheduleCount++;
  }

  @override
  Future<void> cancelScheduled() async {
    cancelCount++;
  }
}

class _FixedClock implements Clock {
  _FixedClock(this._now);

  final DateTime _now;

  @override
  DateTime now() => _now;

  @override
  int nowMs() => _now.millisecondsSinceEpoch;
}

AppStateRecoveryResolution _resolution({
  required RecoveryOutcome outcome,
  required PersistedTimerRecord timer,
  int? effectiveCutoffMs,
}) {
  return AppStateRecoveryResolution(
    outcome: outcome,
    state: PersistedAppState(
      revision: 1,
      checkpointMs: timer.isRunning ? timer.sessionStartMs : null,
      tasks: const [],
      timer: timer,
    ),
    effectiveCutoffMs: effectiveCutoffMs,
    newlyExpiredTaskIds: const [],
    needsPersist: false,
  );
}

void main() {
  group('Stage D2 cold-start cleanup in TimerNotifier.build', () {
    test('queues cancellation when hydrated aggregate is already paused',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final notifications = _RecordingNotifications();

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          notificationServiceProvider.overrideWithValue(notifications),
          soundServiceProvider.overrideWithValue(const NoopSoundService()),
          hydratedAppStateProvider.overrideWithValue(
            _resolution(
              outcome: RecoveryOutcome.cleanPaused,
              timer: const PersistedTimerRecord(
                mode: TimerMode.pomodoro,
                isRunning: false,
                cycleCount: 0,
                remainingSeconds: 1500,
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      expect(container.read(timerProvider).running, isFalse);
      expect(notifications.cancelCount, 1);
    });

    test(
        'queues cancellation when running aggregate is conservatively recovered as paused',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final notifications = _RecordingNotifications();

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          notificationServiceProvider.overrideWithValue(notifications),
          soundServiceProvider.overrideWithValue(const NoopSoundService()),
          hydratedAppStateProvider.overrideWithValue(
            _resolution(
              outcome: RecoveryOutcome.recoveredFromRunningAggregate,
              effectiveCutoffMs: 1600000,
              timer: const PersistedTimerRecord(
                mode: TimerMode.pomodoro,
                isRunning: false,
                cycleCount: 0,
                remainingSeconds: 0,
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      expect(container.read(timerProvider).running, isFalse);
      expect(notifications.cancelCount, 1);
    });

    test('does not cancel when hydrated aggregate remains running', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final notifications = _RecordingNotifications();

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          notificationServiceProvider.overrideWithValue(notifications),
          soundServiceProvider.overrideWithValue(const NoopSoundService()),
          hydratedAppStateProvider.overrideWithValue(
            _resolution(
              outcome: RecoveryOutcome.recoveredFromRunningAggregate,
              effectiveCutoffMs: 200000,
              timer: const PersistedTimerRecord(
                mode: TimerMode.pomodoro,
                isRunning: true,
                cycleCount: 0,
                remainingSeconds: 1400,
                sessionStartMs: 100000,
                sessionEndMs: 1600000,
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      expect(container.read(timerProvider).running, isTrue);
      expect(notifications.cancelCount, 0);
    });
  });

  group('Stage D2 lifecycle resume cleanup in TawtApp', () {
    Future<ProviderContainer> pumpWithNotifications(
      WidgetTester tester, {
      required _RecordingNotifications notifications,
      required Clock clock,
    }) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            clockProvider.overrideWithValue(clock),
            notificationServiceProvider.overrideWithValue(notifications),
            soundServiceProvider.overrideWithValue(const NoopSoundService()),
          ],
          child: const TawtApp(),
        ),
      );
      await tester.pumpAndSettle();
      return ProviderScope.containerOf(
        tester.element(find.byType(TawtApp)),
        listen: false,
      );
    }

    void cycleThroughBackgroundAndResume(WidgetTester tester) {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }

    testWidgets('cancels legacy notification on resume/show when timer is paused',
        (tester) async {
      final notifications = _RecordingNotifications();
      final clock = _FixedClock(DateTime.utc(2026, 12, 24, 12, 0, 0));
      await pumpWithNotifications(
        tester,
        notifications: notifications,
        clock: clock,
      );

      final cancelsBeforeResume = notifications.cancelCount;
      cycleThroughBackgroundAndResume(tester);
      await tester.pump();

      expect(notifications.cancelCount, greaterThan(cancelsBeforeResume));
    });

    testWidgets('does not cancel legacy notification on resume/show when timer is running',
        (tester) async {
      final notifications = _RecordingNotifications();
      final clock = _FixedClock(DateTime.utc(2026, 12, 24, 12, 0, 0));
      final container = await pumpWithNotifications(
        tester,
        notifications: notifications,
        clock: clock,
      );

      container.read(timerProvider.notifier).start();
      await tester.pump();
      expect(container.read(timerProvider).running, isTrue);

      final cancelsBeforeResume = notifications.cancelCount;
      cycleThroughBackgroundAndResume(tester);
      await tester.pump();

      expect(container.read(timerProvider).running, isTrue);
      expect(notifications.cancelCount, cancelsBeforeResume);

      // Pause cleanly before widget teardown to cancel engine ticker.
      container.read(timerProvider.notifier).pause();
      await tester.pump();
    });
  });

  group('Stage D2 AndroidManifest receiver policy', () {
    test(
        'removes ScheduledNotificationBootReceiver and retains ScheduledNotificationReceiver until D7',
        () {
      final manifest =
          File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
      expect(
        manifest.contains('ScheduledNotificationBootReceiver'),
        isFalse,
      );
      expect(
        manifest.contains(
          'com.dexterous.flutterlocalnotifications.ScheduledNotificationReceiver',
        ),
        isTrue,
      );
      expect(manifest.contains('Remove in D7'), isTrue);
    });
  });
}
