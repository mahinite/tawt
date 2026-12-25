import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tawt/features/timer/domain/timer_mode.dart';
import 'package:tawt/shared/services/notification_service.dart';

void main() {
  final fixedNow = DateTime.utc(2026, 12, 24, 10, 0, 0);
  final futureEndA = fixedNow.add(const Duration(minutes: 25)).millisecondsSinceEpoch;
  final futureEndB = fixedNow.add(const Duration(minutes: 5)).millisecondsSinceEpoch;

  group('LocalNotificationService Stage D2 serialization & cancellation', () {
    test('concurrent init calls share one in-flight Future', () async {
      var initCalls = 0;
      final gate = Completer<void>();
      final service = LocalNotificationService(
        isWebOverride: false,
        nowUtc: () => fixedNow,
        initAction: () {
          initCalls++;
          return gate.future;
        },
        nativeCancelBridge: () async => true,
      );

      final f1 = service.init();
      final f2 = service.init();
      expect(identical(f1, f2), isTrue);
      expect(initCalls, 1);

      gate.complete();
      await Future.wait([f1, f2]);
      expect(initCalls, 1);

      // Already initialized: subsequent call does not re-run init.
      await service.init();
      expect(initCalls, 1);
    });

    test('init failure clears in-flight Future so subsequent attempts retry',
        () async {
      var initCalls = 0;
      final firstAttempt = Completer<void>();
      final service = LocalNotificationService(
        isWebOverride: false,
        nowUtc: () => fixedNow,
        initAction: () {
          initCalls++;
          if (initCalls == 1) {
            return firstAttempt.future;
          }
          return Future<void>.value();
        },
        nativeCancelBridge: () async => true,
      );

      final f1 = service.init();
      final f2 = service.init();
      expect(identical(f1, f2), isTrue);
      firstAttempt.completeError(StateError('transient init failure'));
      await Future.wait([f1, f2]);
      expect(initCalls, 1);

      await service.init();
      expect(initCalls, 2);
    });

    test('schedule -> cancel while init is pending suppresses zonedSchedule',
        () async {
      final initGate = Completer<void>();
      final events = <String>[];
      final service = LocalNotificationService(
        isWebOverride: false,
        nowUtc: () => fixedNow,
        initAction: () {
          events.add('init:start');
          return initGate.future.then((_) => events.add('init:done'));
        },
        zonedScheduleAction: ({
          required id,
          required title,
          required body,
          required scheduledDate,
          required notificationDetails,
          required androidScheduleMode,
        }) async {
          events.add('schedule:$id');
        },
        pluginCancelAction: (id) async {
          events.add('pluginCancel:$id');
        },
        nativeCancelBridge: () async {
          events.add('nativeCancel');
          return true;
        },
      );

      final scheduleFuture = service.scheduleSessionEnd(
        endTimestampMs: futureEndA,
        completedMode: TimerMode.pomodoro,
      );
      await Future<void>.delayed(Duration.zero);

      final cancelFuture = service.cancelScheduled();
      initGate.complete();
      await Future.wait([scheduleFuture, cancelFuture]);

      expect(events, [
        'init:start',
        'init:done',
        'pluginCancel:1001',
        'nativeCancel',
      ]);
    });

    test(
        'schedule -> cancel while platform schedule is pending runs compensating cancel before queued ops proceed',
        () async {
      final scheduleStarted = Completer<void>();
      final scheduleGate = Completer<void>();
      final events = <String>[];

      final service = LocalNotificationService(
        isWebOverride: false,
        nowUtc: () => fixedNow,
        initAction: () async {},
        zonedScheduleAction: ({
          required id,
          required title,
          required body,
          required scheduledDate,
          required notificationDetails,
          required androidScheduleMode,
        }) async {
          events.add('schedule:start:$id');
          scheduleStarted.complete();
          await scheduleGate.future;
          events.add('schedule:done:$id');
        },
        pluginCancelAction: (id) async {
          events.add('pluginCancel:$id');
        },
        nativeCancelBridge: () async {
          events.add('nativeCancel');
          return true;
        },
      );

      await service.init();

      final scheduleFuture = service.scheduleSessionEnd(
        endTimestampMs: futureEndA,
        completedMode: TimerMode.pomodoro,
      );
      await scheduleStarted.future;

      final cancelFuture = service.cancelScheduled();
      scheduleGate.complete();
      await Future.wait([scheduleFuture, cancelFuture]);

      // First pluginCancel/nativeCancel is compensating cancellation inside the
      // invalidated schedule operation; second pair is the explicit cancel op.
      expect(events, [
        'schedule:start:1001',
        'schedule:done:1001',
        'pluginCancel:1001',
        'nativeCancel',
        'pluginCancel:1001',
        'nativeCancel',
      ]);
    });

    test(
        'schedule(A) -> cancel -> schedule(B) while A is pending ensures only B survives',
        () async {
      final firstStarted = Completer<void>();
      final firstGate = Completer<void>();
      final events = <String>[];
      int? activeScheduledEndMs;

      final service = LocalNotificationService(
        isWebOverride: false,
        nowUtc: () => fixedNow,
        initAction: () async {},
        zonedScheduleAction: ({
          required id,
          required title,
          required body,
          required scheduledDate,
          required notificationDetails,
          required androidScheduleMode,
        }) async {
          final endMs = scheduledDate.millisecondsSinceEpoch;
          if (endMs == futureEndA) {
            events.add('scheduleA:start');
            firstStarted.complete();
            await firstGate.future;
            activeScheduledEndMs = endMs;
            events.add('scheduleA:done');
          } else {
            activeScheduledEndMs = endMs;
            events.add('scheduleB:done');
          }
        },
        pluginCancelAction: (id) async {
          expect(id, LocalNotificationService.timerNotificationId);
          activeScheduledEndMs = null;
          events.add('pluginCancel:$id');
        },
        nativeCancelBridge: () async {
          activeScheduledEndMs = null;
          events.add('nativeCancel');
          return true;
        },
      );

      await service.init();

      final sA = service.scheduleSessionEnd(
        endTimestampMs: futureEndA,
        completedMode: TimerMode.pomodoro,
      );
      await firstStarted.future;

      final c = service.cancelScheduled();
      final sB = service.scheduleSessionEnd(
        endTimestampMs: futureEndB,
        completedMode: TimerMode.shortBreak,
      );

      firstGate.complete();
      await Future.wait([sA, c, sB]);

      expect(activeScheduledEndMs, futureEndB);
      expect(events, [
        'scheduleA:start',
        'scheduleA:done',
        'pluginCancel:1001',
        'nativeCancel',
        'pluginCancel:1001',
        'nativeCancel',
        'scheduleB:done',
      ]);
    });

    test(
        'cancel during PlatformException suppresses inexact fallback and runs compensating cancel',
        () async {
      final scheduleStarted = Completer<void>();
      final failGate = Completer<void>();
      final modes = <AndroidScheduleMode>[];
      var nativeCancels = 0;

      final service = LocalNotificationService(
        isWebOverride: false,
        nowUtc: () => fixedNow,
        initAction: () async {},
        zonedScheduleAction: ({
          required id,
          required title,
          required body,
          required scheduledDate,
          required notificationDetails,
          required androidScheduleMode,
        }) async {
          modes.add(androidScheduleMode);
          if (modes.length == 1) {
            scheduleStarted.complete();
            await failGate.future;
            throw PlatformException(code: 'exact_alarms_not_permitted');
          }
        },
        pluginCancelAction: (id) async {
          expect(id, LocalNotificationService.timerNotificationId);
        },
        nativeCancelBridge: () async {
          nativeCancels++;
          return true;
        },
      );

      await service.init();

      final scheduleFuture = service.scheduleSessionEnd(
        endTimestampMs: futureEndA,
        completedMode: TimerMode.pomodoro,
      );
      await scheduleStarted.future;

      final cancelFuture = service.cancelScheduled();
      failGate.complete();
      await Future.wait([scheduleFuture, cancelFuture]);

      expect(modes, [AndroidScheduleMode.exactAllowWhileIdle]);
      expect(nativeCancels, 2);
    });

    test('cancel before initialization invokes native bridge without plugin cancel',
        () async {
      var pluginCancels = 0;
      var nativeCancels = 0;

      final service = LocalNotificationService(
        isWebOverride: false,
        nowUtc: () => fixedNow,
        initAction: () async {
          fail('cancelScheduled before init must not trigger init');
        },
        pluginCancelAction: (_) async {
          pluginCancels++;
        },
        nativeCancelBridge: () async {
          nativeCancels++;
          return true;
        },
      );

      await service.cancelScheduled();

      expect(pluginCancels, 0);
      expect(nativeCancels, 1);
    });

    test('cancel after initialization failure invokes native bridge safely',
        () async {
      var initAttempts = 0;
      var pluginCancels = 0;
      var nativeCancels = 0;

      final service = LocalNotificationService(
        isWebOverride: false,
        nowUtc: () => fixedNow,
        initAction: () async {
          initAttempts++;
          throw StateError('plugin init broken');
        },
        pluginCancelAction: (_) async {
          pluginCancels++;
        },
        nativeCancelBridge: () async {
          nativeCancels++;
          return true;
        },
      );

      await service.init();
      await service.cancelScheduled();

      expect(initAttempts, 1);
      expect(pluginCancels, 0);
      expect(nativeCancels, 1);
    });

    test('only legacy notification ID 1001 is ever targeted', () async {
      final scheduledIds = <int>[];
      final cancelledIds = <int>[];
      var nativeCancels = 0;

      final service = LocalNotificationService(
        isWebOverride: false,
        nowUtc: () => fixedNow,
        initAction: () async {},
        zonedScheduleAction: ({
          required id,
          required title,
          required body,
          required scheduledDate,
          required notificationDetails,
          required androidScheduleMode,
        }) async {
          scheduledIds.add(id);
        },
        pluginCancelAction: (id) async {
          cancelledIds.add(id);
        },
        nativeCancelBridge: () async {
          nativeCancels++;
          return true;
        },
      );

      await service.scheduleSessionEnd(
        endTimestampMs: futureEndA,
        completedMode: TimerMode.pomodoro,
      );
      await service.cancelScheduled();

      expect(scheduledIds, [1001]);
      expect(cancelledIds, [1001]);
      expect(nativeCancels, 1);
    });
  });
}
