import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tawt/features/timer/domain/timer_mode.dart';
import 'package:tawt/shared/background/native_event_journal_client.dart';
import 'package:tawt/shared/background/native_event_record.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(NativeEventJournalClient.channelName);
  late NativeEventJournalClient client;
  late List<MethodCall> recordedCalls;

  void setMockHandler(Future<Object?> Function(MethodCall call) handler) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) {
      recordedCalls.add(call);
      return handler(call);
    });
  }

  Map<Object?, Object?> planEventMap({
    int eventSeq = 1,
    String eventId = 'plan-A:7:0:boundaryReached',
    String type = 'boundaryReached',
    String mode = 'pomodoro',
    int segmentIndex = 0,
  }) =>
      <Object?, Object?>{
        'schemaVersion': 1,
        'eventSeq': eventSeq,
        'eventId': eventId,
        'type': type,
        'planId': 'plan-A',
        'planGeneration': 7,
        'segmentId': 'plan-A:$segmentIndex',
        'segmentIndex': segmentIndex,
        'expectedMode': mode,
        'expectedCycleCount': 0,
        'scheduledAtMs': 1767268800000,
        'occurredAtMs': 1767268800010,
      };

  Map<Object?, Object?> interruptionEventMap({
    int eventSeq = 2,
    String eventId = 'reboot-1',
    String type = 'interruptedByReboot',
    Object? planId,
    Object? planGeneration,
  }) =>
      <Object?, Object?>{
        'schemaVersion': 1,
        'eventSeq': eventSeq,
        'eventId': eventId,
        'type': type,
        'planId': planId,
        'planGeneration': planGeneration,
        'segmentId': null,
        'segmentIndex': null,
        'expectedMode': null,
        'expectedCycleCount': null,
        'scheduledAtMs': null,
        'occurredAtMs': 1767268805000,
      };

  setUp(() {
    recordedCalls = <MethodCall>[];
    client = NativeEventJournalClient(channel: channel);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  group('NativeEventJournalClient happy paths', () {
    test('uses exact channel name and parses mixed pending event batch', () async {
      expect(
        NativeEventJournalClient.channelName,
        'dev.tawt.tawt/background_events/v1',
      );
      setMockHandler((call) async {
        expect(call.method, 'getPendingEvents');
        expect(call.arguments, isNull);
        return <Object?, Object?>{
          'schemaVersion': 1,
          'lastAssignedEventSeq': 2,
          'lastAckedEventSeq': 0,
          'health': 'healthy',
          'events': <Object?>[
            planEventMap(eventSeq: 1, mode: 'shortBreak'),
            interruptionEventMap(
              eventSeq: 2,
              planId: 'plan-A',
              planGeneration: 7,
            ),
          ],
        };
      });

      final batch = await client.getPendingEvents();
      expect(batch.schemaVersion, 1);
      expect(batch.lastAssignedEventSeq, 2);
      expect(batch.lastAckedEventSeq, 0);
      expect(batch.health, NativeJournalHealth.healthy);
      expect(batch.events, hasLength(2));
      expect(batch.events[0].type, NativeEventType.boundaryReached);
      expect(batch.events[0].expectedMode, TimerMode.shortBreak);
      expect(batch.events[1].type, NativeEventType.interruptedByReboot);
      expect(batch.events[1].planId, 'plan-A');
      expect(batch.events[1].planGeneration, 7);
    });

    test('parses empty batch, hasPendingEvents, and healthy/corrupt status', () async {
      setMockHandler((call) async {
        return switch (call.method) {
          'getPendingEvents' => <Object?, Object?>{
              'schemaVersion': 1,
              'lastAssignedEventSeq': 10,
              'lastAckedEventSeq': 10,
              'health': 'healthy',
              'events': <Object?>[],
            },
          'hasPendingEvents' => false,
          'getJournalStatus' => <Object?, Object?>{
              'schemaVersion': 1,
              'health': 'corrupt',
              'pendingCount': 0,
              'fileSizeBytes': 128,
              'maxEvents': 512,
              'maxBytes': 524288,
              'lastAssignedEventSeq': null,
              'lastAckedEventSeq': null,
              'acceptedPlanGeneration': null,
              'errorCode': 'JOURNAL_CORRUPT',
              'errorMessage': 'Sequence gap detected',
            },
          _ => fail('Unexpected method: ${call.method}'),
        };
      });

      final batch = await client.getPendingEvents();
      expect(batch.events, isEmpty);
      expect(await client.hasPendingEvents(), isFalse);

      final status = await client.getJournalStatus();
      expect(status.health, NativeJournalHealth.corrupt);
      expect(status.errorCode, NativeJournalErrorCode.journalCorrupt);
      expect(status.lastAssignedEventSeq, isNull);
      expect(status.acceptedPlanGeneration, isNull);
      expect(status.fileSizeBytes, 128);
    });

    test('handles cumulative and stale idempotent acknowledgeEvents', () async {
      setMockHandler((call) async {
        expect(call.method, 'acknowledgeEvents');
        expect(call.arguments, <String, Object>{'throughEventSeq': 4});
        return <Object?, Object?>{
          'schemaVersion': 1,
          'ackedThroughEventSeq': 4,
          'removedCount': 0,
          'remainingCount': 0,
          'health': 'healthy',
        };
      });

      final res = await client.acknowledgeEvents(throughEventSeq: 4);
      expect(res.ackedThroughEventSeq, 4);
      expect(res.removedCount, 0);
      expect(res.remainingCount, 0);
      expect(res.health, NativeJournalHealth.healthy);
    });
  });

  group('NativeEventJournalClient strict validation & error mapping', () {
    test('rejects negative throughEventSeq locally without invoking channel', () async {
      setMockHandler((_) async => fail('Channel must not be called'));

      await expectLater(
        client.acknowledgeEvents(throughEventSeq: -1),
        throwsA(
          isA<NativeEventBridgeException>().having(
            (e) => e.errorCode,
            'errorCode',
            NativeJournalErrorCode.invalidArgument,
          ),
        ),
      );
      expect(recordedCalls, isEmpty);
    });

    test('rejects sequence gap in getPendingEvents response', () async {
      setMockHandler((_) async => <Object?, Object?>{
            'schemaVersion': 1,
            'lastAssignedEventSeq': 13,
            'lastAckedEventSeq': 10,
            'health': 'healthy',
            'events': <Object?>[
              interruptionEventMap(eventSeq: 11, eventId: 'e11'),
              interruptionEventMap(eventSeq: 13, eventId: 'e13'),
            ],
          });

      await expectLater(
        client.getPendingEvents(),
        throwsA(
          isA<NativeEventBridgeException>().having(
            (e) => e.errorCode,
            'errorCode',
            NativeJournalErrorCode.malformedResponse,
          ),
        ),
      );
      expect(recordedCalls.map((c) => c.method), ['getPendingEvents']);
    });

    test('rejects malformed payloads, unknown mode/type, duplicates, and double-for-int', () async {
      final malformedBatches = <Object?>[
        null,
        'not-a-map',
        <Object?, Object?>{
          'schemaVersion': 2,
          'lastAssignedEventSeq': 0,
          'lastAckedEventSeq': 0,
          'health': 'healthy',
          'events': <Object?>[],
        },
        <Object?, Object?>{
          'schemaVersion': 1,
          'lastAssignedEventSeq': 1,
          'lastAckedEventSeq': 0,
          'health': 'corrupt',
          'events': <Object?>[interruptionEventMap(eventSeq: 1)],
        },
        <Object?, Object?>{
          'schemaVersion': 1,
          'lastAssignedEventSeq': 1.0,
          'lastAckedEventSeq': 0,
          'health': 'healthy',
          'events': <Object?>[interruptionEventMap(eventSeq: 1)],
        },
        <Object?, Object?>{
          'schemaVersion': 1,
          'lastAssignedEventSeq': 1,
          'lastAckedEventSeq': 0,
          'health': 'healthy',
          'events': <Object?>[planEventMap(eventSeq: 1, mode: 'unknownMode')],
        },
        <Object?, Object?>{
          'schemaVersion': 1,
          'lastAssignedEventSeq': 1,
          'lastAckedEventSeq': 0,
          'health': 'healthy',
          'events': <Object?>[planEventMap(eventSeq: 1, type: 'unknownEvent')],
        },
        <Object?, Object?>{
          'schemaVersion': 1,
          'lastAssignedEventSeq': 1,
          'lastAckedEventSeq': 0,
          'health': 'healthy',
          'events': <Object?>[
            interruptionEventMap(eventSeq: 1, planId: 'plan-A', planGeneration: null),
          ],
        },
        <Object?, Object?>{
          'schemaVersion': 1,
          'lastAssignedEventSeq': 2,
          'lastAckedEventSeq': 0,
          'health': 'healthy',
          'events': <Object?>[
            interruptionEventMap(eventSeq: 1, eventId: 'dup'),
            interruptionEventMap(eventSeq: 2, eventId: 'dup'),
          ],
        },
      ];

      for (final payload in malformedBatches) {
        setMockHandler((_) async => payload);
        await expectLater(
          client.getPendingEvents(),
          throwsA(
            isA<NativeEventBridgeException>().having(
              (e) => e.errorCode,
              'errorCode',
              NativeJournalErrorCode.malformedResponse,
            ),
          ),
        );
      }

      // Non-bool hasPendingEvents rejected.
      setMockHandler((_) async => 'true');
      await expectLater(
        client.hasPendingEvents(),
        throwsA(
          isA<NativeEventBridgeException>().having(
            (e) => e.errorCode,
            'errorCode',
            NativeJournalErrorCode.malformedResponse,
          ),
        ),
      );

      // Readable status with pendingCount > maxEvents rejected.
      setMockHandler((_) async => <Object?, Object?>{
            'schemaVersion': 1,
            'health': 'full',
            'pendingCount': 513,
            'fileSizeBytes': 1024,
            'maxEvents': 512,
            'maxBytes': 524288,
            'lastAssignedEventSeq': 513,
            'lastAckedEventSeq': 0,
            'acceptedPlanGeneration': 7,
            'errorCode': null,
            'errorMessage': null,
          });
      await expectLater(
        client.getJournalStatus(),
        throwsA(
          isA<NativeEventBridgeException>().having(
            (e) => e.errorCode,
            'errorCode',
            NativeJournalErrorCode.malformedResponse,
          ),
        ),
      );
    });

    test('parses readable healthy and full getJournalStatus with acceptedPlanGeneration', () async {
      setMockHandler((_) async => <Object?, Object?>{
            'schemaVersion': 1,
            'health': 'healthy',
            'pendingCount': 0,
            'fileSizeBytes': 0,
            'maxEvents': 512,
            'maxBytes': 524288,
            'lastAssignedEventSeq': 0,
            'lastAckedEventSeq': 0,
            'acceptedPlanGeneration': -1,
            'errorCode': null,
            'errorMessage': null,
          });
      final emptyStatus = await client.getJournalStatus();
      expect(emptyStatus.health, NativeJournalHealth.healthy);
      expect(emptyStatus.acceptedPlanGeneration, -1);
      expect(emptyStatus.errorCode, isNull);

      setMockHandler((_) async => <Object?, Object?>{
            'schemaVersion': 1,
            'health': 'full',
            'pendingCount': 512,
            'fileSizeBytes': 90000,
            'maxEvents': 512,
            'maxBytes': 524288,
            'lastAssignedEventSeq': 512,
            'lastAckedEventSeq': 0,
            'acceptedPlanGeneration': 9,
            'errorCode': null,
            'errorMessage': null,
          });
      final fullStatus = await client.getJournalStatus();
      expect(fullStatus.health, NativeJournalHealth.full);
      expect(fullStatus.pendingCount, 512);
      expect(fullStatus.acceptedPlanGeneration, 9);
    });

    test('maps all approved PlatformException codes and MissingPluginException', () async {
      final codes = <String, NativeJournalErrorCode>{
        'INVALID_ARGUMENT': NativeJournalErrorCode.invalidArgument,
        'INVALID_ACK_SEQUENCE': NativeJournalErrorCode.invalidAckSequence,
        'JOURNAL_CORRUPT': NativeJournalErrorCode.journalCorrupt,
        'JOURNAL_FULL': NativeJournalErrorCode.journalFull,
        'JOURNAL_IO_ERROR': NativeJournalErrorCode.journalIoError,
        'DUPLICATE_EVENT_ID': NativeJournalErrorCode.duplicateEventId,
        'DUPLICATE_EVENT': NativeJournalErrorCode.duplicateEvent,
        'STALE_PLAN_EVENT': NativeJournalErrorCode.stalePlanEvent,
        'PLAN_ID_CONFLICT': NativeJournalErrorCode.planIdConflict,
        'PLAN_ALREADY_EXHAUSTED': NativeJournalErrorCode.planAlreadyExhausted,
        'INVALID_EVENT_ORDER': NativeJournalErrorCode.invalidEventOrder,
        'PLAN_BOUNDS_NOT_REGISTERED':
            NativeJournalErrorCode.planBoundsNotRegistered,
        'INVALID_SEGMENT_INDEX': NativeJournalErrorCode.invalidSegmentIndex,
        'PLAN_BLOCKED_BY_PENDING_EVENTS':
            NativeJournalErrorCode.planBlockedByPendingEvents,
      };

      for (final entry in codes.entries) {
        setMockHandler((_) async {
          throw PlatformException(
            code: entry.key,
            message: 'Simulated ${entry.key}',
            details: <String, Object?>{
              'errorCode': entry.key,
              'health': 'full',
              'pendingCount': 512,
            },
          );
        });

        await expectLater(
          client.getPendingEvents(),
          throwsA(
            isA<NativeEventBridgeException>()
                .having((e) => e.errorCode, 'errorCode', entry.value)
                .having((e) => e.rawCode, 'rawCode', entry.key)
                .having((e) => e.health, 'health', NativeJournalHealth.full)
                .having((e) => e.pendingCount, 'pendingCount', 512),
          ),
        );
      }

      // Unknown native code preserved in rawCode.
      setMockHandler((_) async {
        throw PlatformException(code: 'FUTURE_ERROR', message: 'Future code');
      });
      await expectLater(
        client.getJournalStatus(),
        throwsA(
          isA<NativeEventBridgeException>()
              .having((e) => e.errorCode, 'errorCode', NativeJournalErrorCode.unknown)
              .having((e) => e.rawCode, 'rawCode', 'FUTURE_ERROR'),
        ),
      );

      // MissingPluginException maps to channelUnavailable.
      setMockHandler((_) async => throw MissingPluginException('No handler'));
      await expectLater(
        client.hasPendingEvents(),
        throwsA(
          isA<NativeEventBridgeException>().having(
            (e) => e.errorCode,
            'errorCode',
            NativeJournalErrorCode.channelUnavailable,
          ),
        ),
      );
    });
  });
}
