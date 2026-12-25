import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart' hide SystemSoundType;
import 'package:flutter_test/flutter_test.dart';
import 'package:tawt/features/timer/domain/timer_mode.dart';
import 'package:tawt/shared/background/background_control_client.dart';
import 'package:tawt/shared/background/native_event_record.dart';
import 'package:tawt/shared/background/transition_plan.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(BackgroundControlClient.channelName);
  late BackgroundControlClient client;
  late List<MethodCall> recordedCalls;

  void setMockHandler(Future<Object?> Function(MethodCall call) handler) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) {
      recordedCalls.add(call);
      return handler(call);
    });
  }

  TransitionPlan makePlan({
    String planId = 'plan-1',
    int planGeneration = 1,
    int startMs = 1767268800000,
  }) {
    return TransitionPlan(
      planId: planId,
      planGeneration: planGeneration,
      createdAtMs: startMs,
      sourceAggregateRevision: 2,
      soundEnabled: true,
      segments: <TransitionSegment>[
        TransitionSegment(
          segmentIndex: 0,
          segmentId: '$planId:0',
          mode: TimerMode.pomodoro,
          cycleCount: 0,
          startMs: startMs,
          endMs: startMs + 1500000,
          durationSeconds: 1500,
          autoStartNext: false,
        ),
      ],
      terminalState: const TerminalPausedState(
        mode: TimerMode.shortBreak,
        cycleCount: 0,
        remainingSeconds: 300,
        stopReason: TransitionPlanStopReason.autoStartDisabled,
      ),
    );
  }

  Map<Object?, Object?> activePlanStatusMap({
    String planId = 'plan-1',
    int planGeneration = 1,
  }) =>
      <Object?, Object?>{
        'schemaVersion': 1,
        'health': 'healthy',
        'active': true,
        'planId': planId,
        'planGeneration': planGeneration,
        'currentSegmentIndex': 0,
        'segmentCount': 1,
        'highestPlanGeneration': planGeneration,
        'activeAlarmArmed': false,
        'fileSizeBytes': 320,
        'errorCode': null,
        'errorMessage': null,
      };

  Map<Object?, Object?> inactivePlanStatusMap({
    int highestPlanGeneration = 1,
  }) =>
      <Object?, Object?>{
        'schemaVersion': 1,
        'health': 'healthy',
        'active': false,
        'planId': null,
        'planGeneration': null,
        'currentSegmentIndex': null,
        'segmentCount': null,
        'highestPlanGeneration': highestPlanGeneration,
        'activeAlarmArmed': false,
        'fileSizeBytes': 120,
        'errorCode': null,
        'errorMessage': null,
      };

  Map<Object?, Object?> journalStatusMap() => <Object?, Object?>{
        'schemaVersion': 1,
        'health': 'healthy',
        'pendingCount': 0,
        'fileSizeBytes': 150,
        'maxEvents': 512,
        'maxBytes': 524288,
        'lastAssignedEventSeq': 0,
        'lastAckedEventSeq': 0,
        'acceptedPlanGeneration': 1,
        'errorCode': null,
        'errorMessage': null,
      };

  setUp(() {
    recordedCalls = <MethodCall>[];
    client = BackgroundControlClient(
      channel: channel,
      timeout: const Duration(milliseconds: 200),
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  group('BackgroundControlClient happy paths', () {
    test('uses exact channel name and installs serialized TransitionPlan', () async {
      expect(
        BackgroundControlClient.channelName,
        'dev.tawt.tawt/background_control/v1',
      );
      final plan = makePlan(planId: 'p-42', planGeneration: 7);
      setMockHandler((call) async {
        expect(call.method, 'installPlan');
        final args = call.arguments as Map<Object?, Object?>;
        final decoded = jsonDecode(args['planJson'] as String);
        expect(TransitionPlan.tryFromJson(decoded), plan);
        return <Object?, Object?>{
          'installed': true,
          'installedPlan': activePlanStatusMap(planId: 'p-42', planGeneration: 7),
        };
      });

      final result = await client.installPlan(plan);
      expect(result.installed, isTrue);
      expect(result.installedPlan.active, isTrue);
      expect(result.installedPlan.planId, 'p-42');
      expect(result.installedPlan.planGeneration, 7);
      expect(result.installedPlan.activeAlarmArmed, isFalse);
    });

    test('cancels plan with exact arguments and parses response', () async {
      setMockHandler((call) async {
        expect(call.method, 'cancelPlan');
        expect(call.arguments, <String, Object>{
          'planGeneration': 7,
          'reason': 'userPaused',
        });
        return <Object?, Object?>{
          'cancelled': true,
          'wasActive': true,
          'reason': 'userPaused',
          'installedPlan': inactivePlanStatusMap(highestPlanGeneration: 7),
        };
      });

      final result = await client.cancelPlan(
        planGeneration: 7,
        reason: 'userPaused',
      );
      expect(result.cancelled, isTrue);
      expect(result.wasActive, isTrue);
      expect(result.installedPlan.active, isFalse);
      expect(result.installedPlan.highestPlanGeneration, 7);
    });

    test('parses getBackgroundStatus including installedPlan and journal', () async {
      setMockHandler((call) async {
        expect(call.method, 'getBackgroundStatus');
        expect(call.arguments, isNull);
        return <Object?, Object?>{
          'schemaVersion': 1,
          'sdkInt': 34,
          'notificationsEnabled': true,
          'postNotificationsGranted': true,
          'canScheduleExactAlarms': false,
          'installedPlan': activePlanStatusMap(),
          'journal': journalStatusMap(),
        };
      });

      final status = await client.getBackgroundStatus();
      expect(status.sdkInt, 34);
      expect(status.notificationsEnabled, isTrue);
      expect(status.postNotificationsGranted, isTrue);
      expect(status.canScheduleExactAlarms, isFalse);
      expect(status.installedPlan.active, isTrue);
      expect(status.journal.health, NativeJournalHealth.healthy);
      expect(status.journal.acceptedPlanGeneration, 1);
    });

    test('parses legacy cleanup and OS capability bridge responses', () async {
      setMockHandler((call) async {
        return switch (call.method) {
          'cancelLegacyNotification1001' => <Object?, Object?>{
              'notificationId': 1001,
              'displayedNotificationCancelled': true,
              'scheduledAlarmFound': false,
              'scheduledAlarmCancelled': false,
              'ok': true,
              'errors': <Object?>[],
            },
          'openExactAlarmSettings' => <Object?, Object?>{
              'opened': true,
              'supported': true,
            },
          'requestNotificationPermission' => <Object?, Object?>{
              'granted': false,
              'requested': true,
              'supported': true,
            },
          _ => fail('Unexpected method: ${call.method}'),
        };
      });

      final legacy = await client.cancelLegacyNotification1001();
      expect(legacy.notificationId, 1001);
      expect(legacy.ok, isTrue);

      final exactSettings = await client.openExactAlarmSettings();
      expect(exactSettings.opened, isTrue);
      expect(exactSettings.supported, isTrue);

      final perm = await client.requestNotificationPermission();
      expect(perm.granted, isFalse);
      expect(perm.requested, isTrue);
      expect(perm.supported, isTrue);
    });
  });

  group('BackgroundControlClient validation and errors', () {
    test('rejects invalid cancelPlan args locally before hitting channel', () async {
      await expectLater(
        () => client.cancelPlan(planGeneration: -1, reason: 'userPaused'),
        throwsA(
          isA<BackgroundControlException>().having(
            (e) => e.errorCode,
            'errorCode',
            BackgroundControlErrorCode.invalidArgument,
          ),
        ),
      );
      await expectLater(
        () => client.cancelPlan(planGeneration: 1, reason: '  '),
        throwsA(
          isA<BackgroundControlException>().having(
            (e) => e.errorCode,
            'errorCode',
            BackgroundControlErrorCode.invalidArgument,
          ),
        ),
      );
      expect(recordedCalls, isEmpty);
    });

    test('maps PlatformException, MissingPluginException, and timeouts', () async {
      setMockHandler((call) async {
        throw PlatformException(
          code: 'PLAN_BLOCKED_BY_PENDING_EVENTS',
          message: 'Blocked',
          details: <String, Object?>{
            'health': 'healthy',
            'pendingCount': 2,
          },
        );
      });

      await expectLater(
        () => client.getBackgroundStatus(),
        throwsA(
          isA<BackgroundControlException>()
              .having(
                (e) => e.errorCode,
                'errorCode',
                BackgroundControlErrorCode.planBlockedByPendingEvents,
              )
              .having((e) => e.pendingCount, 'pendingCount', 2),
        ),
      );

      setMockHandler((call) async => throw MissingPluginException('missing'));
      await expectLater(
        () => client.openExactAlarmSettings(),
        throwsA(
          isA<BackgroundControlException>().having(
            (e) => e.errorCode,
            'errorCode',
            BackgroundControlErrorCode.channelUnavailable,
          ),
        ),
      );

      setMockHandler((call) async {
        await Future<void>.delayed(const Duration(seconds: 2));
        return null;
      });
      await expectLater(
        () => client.requestNotificationPermission(),
        throwsA(
          isA<BackgroundControlException>().having(
            (e) => e.errorCode,
            'errorCode',
            BackgroundControlErrorCode.timeout,
          ),
        ),
      );
    });

    test('rejects malformed response payloads strictly', () async {
      setMockHandler((call) async => <Object?, Object?>{'opened': true});
      await expectLater(
        () => client.openExactAlarmSettings(),
        throwsA(
          isA<BackgroundControlException>().having(
            (e) => e.errorCode,
            'errorCode',
            BackgroundControlErrorCode.malformedResponse,
          ),
        ),
      );

      setMockHandler(
        (call) async => <Object?, Object?>{
          'installed': true,
          'installedPlan': <Object?, Object?>{
            ...inactivePlanStatusMap(),
            'activeAlarmArmed': true,
          },
        },
      );
      await expectLater(
        () => client.installPlan(makePlan()),
        throwsA(
          isA<BackgroundControlException>().having(
            (e) => e.errorCode,
            'errorCode',
            BackgroundControlErrorCode.malformedResponse,
          ),
        ),
      );
    });
  });

  group('BackgroundControlClient pickSystemSound (Stage D6)', () {
    test('returns custom, default null, and silent URIs preserving exact map shape', () async {
      setMockHandler((call) async {
        expect(call.method, 'pickSystemSound');
        final args = call.arguments as Map<Object?, Object?>;
        final type = args['type'] as String;
        return switch (type) {
          'notification' => <Object?, Object?>{
              'type': 'notification',
              'uri': 'content://media/internal/audio/media/42',
            },
          'alarm' => <Object?, Object?>{
              'type': 'alarm',
              'uri': null,
            },
          _ => fail('Unexpected type: $type'),
        };
      });

      final notif = await client.pickSystemSound(SystemSoundType.notification);
      expect(notif.type, SystemSoundType.notification);
      expect(notif.uri, 'content://media/internal/audio/media/42');

      final alarmDefault = await client.pickSystemSound(SystemSoundType.alarm);
      expect(alarmDefault.type, SystemSoundType.alarm);
      expect(alarmDefault.uri, isNull);

      setMockHandler((call) async => <Object?, Object?>{
            'type': 'alarm',
            'uri': BackgroundControlConstants.silentSoundUri,
          });
      final alarmSilent = await client.pickSystemSound(SystemSoundType.alarm);
      expect(alarmSilent.uri, BackgroundControlConstants.silentSoundUri);
    });

    test('maps SOUND_PICKER_CANCELLED, SOUND_PICKER_BUSY, and SOUND_PICKER_UNAVAILABLE', () async {
      for (final entry in <String, BackgroundControlErrorCode>{
        'SOUND_PICKER_CANCELLED': BackgroundControlErrorCode.soundPickerCancelled,
        'SOUND_PICKER_BUSY': BackgroundControlErrorCode.soundPickerBusy,
        'SOUND_PICKER_UNAVAILABLE': BackgroundControlErrorCode.soundPickerUnavailable,
      }.entries) {
        setMockHandler((call) async {
          throw PlatformException(
            code: entry.key,
            message: entry.key,
            details: <String, Object?>{'errorCode': entry.key},
          );
        });

        await expectLater(
          () => client.pickSystemSound(SystemSoundType.notification),
          throwsA(
            isA<BackgroundControlException>().having(
              (e) => e.errorCode,
              'errorCode',
              entry.value,
            ),
          ),
        );
      }
    });

    testWidgets(
      'waits past the default 5-second timeout for interactive sound selection',
      (tester) async {
        final defaultClient = BackgroundControlClient(channel: channel);
        expect(defaultClient.timeout, const Duration(seconds: 5));

        final pickerCompleter = Completer<Object?>();
        setMockHandler((call) {
          expect(call.method, 'pickSystemSound');
          return pickerCompleter.future;
        });

        final future = defaultClient.pickSystemSound(SystemSoundType.alarm);
        await tester.pump(const Duration(seconds: 12));
        expect(pickerCompleter.isCompleted, isFalse);

        pickerCompleter.complete(<Object?, Object?>{
          'type': 'alarm',
          'uri': 'content://media/internal/audio/media/99',
        });
        await tester.pump();
        final result = await future;
        expect(result.type, SystemSoundType.alarm);
        expect(result.uri, 'content://media/internal/audio/media/99');
        expect(recordedCalls, hasLength(1));
      },
    );

    test('rejects concurrent duplicate picker requests and recovers after completion', () async {
      final firstCompleter = Completer<Object?>();
      var invocationCount = 0;
      setMockHandler((call) {
        invocationCount++;
        if (invocationCount == 1) {
          return firstCompleter.future;
        }
        return Future<Object?>.value(<Object?, Object?>{
          'type': 'alarm',
          'uri': null,
        });
      });

      final firstFuture = client.pickSystemSound(SystemSoundType.notification);
      await expectLater(
        () => client.pickSystemSound(SystemSoundType.alarm),
        throwsA(
          isA<BackgroundControlException>().having(
            (e) => e.errorCode,
            'errorCode',
            BackgroundControlErrorCode.soundPickerBusy,
          ),
        ),
      );
      expect(invocationCount, 1);

      firstCompleter.complete(<Object?, Object?>{
        'type': 'notification',
        'uri': 'content://media/internal/audio/media/7',
      });
      final firstResult = await firstFuture;
      expect(firstResult.type, SystemSoundType.notification);
      expect(firstResult.uri, 'content://media/internal/audio/media/7');

      final secondResult = await client.pickSystemSound(SystemSoundType.alarm);
      expect(secondResult.type, SystemSoundType.alarm);
      expect(secondResult.uri, isNull);
      expect(invocationCount, 2);
    });

    testWidgets(
      'ordinary control calls still enforce the default 5-second timeout',
      (tester) async {
        final defaultClient = BackgroundControlClient(channel: channel);
        final statusCompleter = Completer<Object?>();
        setMockHandler((call) {
          expect(call.method, 'getBackgroundStatus');
          return statusCompleter.future;
        });

        final future = defaultClient.getBackgroundStatus();
        final expectation = expectLater(
          future,
          throwsA(
            isA<BackgroundControlException>().having(
              (e) => e.errorCode,
              'errorCode',
              BackgroundControlErrorCode.timeout,
            ),
          ),
        );
        await tester.pump(const Duration(seconds: 5));
        await expectation;
        statusCompleter.complete(null);
      },
    );
  });
}
