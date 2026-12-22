import 'package:flutter/foundation.dart';

import '../../features/timer/domain/timer_mode.dart';

/// Shared constants mirroring Kotlin's `JournalConstants`.
abstract final class NativeJournalConstants {
  static const int schemaVersion = 1;
  static const int maxPendingEvents = 512;
  static const int maxSerializedBytes = 524288;
  static const int maxIdLength = 128;
  static const int maxSegmentIndex = 127;
  static const String channelName = 'dev.tawt.tawt/background_events/v1';
}

/// Approved Stage B journal and MethodChannel error codes, plus client-side
/// bridge failure categories.
enum NativeJournalErrorCode {
  invalidArgument('INVALID_ARGUMENT'),
  invalidAckSequence('INVALID_ACK_SEQUENCE'),
  journalCorrupt('JOURNAL_CORRUPT'),
  journalFull('JOURNAL_FULL'),
  journalIoError('JOURNAL_IO_ERROR'),
  duplicateEventId('DUPLICATE_EVENT_ID'),
  duplicateEvent('DUPLICATE_EVENT'),
  stalePlanEvent('STALE_PLAN_EVENT'),
  planIdConflict('PLAN_ID_CONFLICT'),
  planAlreadyExhausted('PLAN_ALREADY_EXHAUSTED'),
  invalidEventOrder('INVALID_EVENT_ORDER'),
  planBoundsNotRegistered('PLAN_BOUNDS_NOT_REGISTERED'),
  invalidSegmentIndex('INVALID_SEGMENT_INDEX'),
  planBlockedByPendingEvents('PLAN_BLOCKED_BY_PENDING_EVENTS'),
  channelUnavailable('CHANNEL_UNAVAILABLE'),
  malformedResponse('MALFORMED_RESPONSE'),
  unknown('UNKNOWN');

  const NativeJournalErrorCode(this.code);

  final String code;

  /// Parses an approved native wire code strictly, returning `null` if unknown.
  static NativeJournalErrorCode? tryFromNativeCode(Object? raw) {
    if (raw is! String) return null;
    return switch (raw) {
      'INVALID_ARGUMENT' => NativeJournalErrorCode.invalidArgument,
      'INVALID_ACK_SEQUENCE' => NativeJournalErrorCode.invalidAckSequence,
      'JOURNAL_CORRUPT' => NativeJournalErrorCode.journalCorrupt,
      'JOURNAL_FULL' => NativeJournalErrorCode.journalFull,
      'JOURNAL_IO_ERROR' => NativeJournalErrorCode.journalIoError,
      'DUPLICATE_EVENT_ID' => NativeJournalErrorCode.duplicateEventId,
      'DUPLICATE_EVENT' => NativeJournalErrorCode.duplicateEvent,
      'STALE_PLAN_EVENT' => NativeJournalErrorCode.stalePlanEvent,
      'PLAN_ID_CONFLICT' => NativeJournalErrorCode.planIdConflict,
      'PLAN_ALREADY_EXHAUSTED' => NativeJournalErrorCode.planAlreadyExhausted,
      'INVALID_EVENT_ORDER' => NativeJournalErrorCode.invalidEventOrder,
      'PLAN_BOUNDS_NOT_REGISTERED' =>
        NativeJournalErrorCode.planBoundsNotRegistered,
      'INVALID_SEGMENT_INDEX' => NativeJournalErrorCode.invalidSegmentIndex,
      'PLAN_BLOCKED_BY_PENDING_EVENTS' =>
        NativeJournalErrorCode.planBlockedByPendingEvents,
      _ => null,
    };
  }
}

/// Health status reported by the native background event journal.
enum NativeJournalHealth {
  healthy('healthy'),
  full('full'),
  corrupt('corrupt'),
  ioError('ioError');

  const NativeJournalHealth(this.id);

  final String id;

  bool get isReadable =>
      this == NativeJournalHealth.healthy || this == NativeJournalHealth.full;

  static NativeJournalHealth? tryFromId(Object? raw) {
    if (raw is! String) return null;
    return switch (raw) {
      'healthy' => NativeJournalHealth.healthy,
      'full' => NativeJournalHealth.full,
      'corrupt' => NativeJournalHealth.corrupt,
      'ioError' => NativeJournalHealth.ioError,
      _ => null,
    };
  }
}

/// Event types emitted by the native Stage B event journal.
enum NativeEventType {
  boundaryReached('boundaryReached', true),
  planExhausted('planExhausted', true),
  transitionExecuted('transitionExecuted', true),
  interruptedByTaskRemoved('interruptedByTaskRemoved', false),
  interruptedByReboot('interruptedByReboot', false),
  alarmPermissionLost('alarmPermissionLost', false);

  const NativeEventType(this.id, this.isDeterministicPlanEvent);

  final String id;
  final bool isDeterministicPlanEvent;

  static NativeEventType? tryFromId(Object? raw) {
    if (raw is! String) return null;
    return switch (raw) {
      'boundaryReached' => NativeEventType.boundaryReached,
      'planExhausted' => NativeEventType.planExhausted,
      'transitionExecuted' => NativeEventType.transitionExecuted,
      'interruptedByTaskRemoved' => NativeEventType.interruptedByTaskRemoved,
      'interruptedByReboot' => NativeEventType.interruptedByReboot,
      'alarmPermissionLost' => NativeEventType.alarmPermissionLost,
      _ => null,
    };
  }
}

/// Typed exception thrown by `NativeEventJournalClient` for platform,
/// contract, validation, or channel-availability failures.
@immutable
final class NativeEventBridgeException implements Exception {
  const NativeEventBridgeException({
    required this.errorCode,
    required this.message,
    String? rawCode,
    this.health,
    this.pendingCount,
    this.cause,
  }) : rawCode = rawCode ?? '';

  final NativeJournalErrorCode errorCode;
  final String rawCode;
  final String message;
  final NativeJournalHealth? health;
  final int? pendingCount;
  final Object? cause;

  @override
  String toString() {
    final codeLabel = rawCode.isNotEmpty ? rawCode : errorCode.code;
    return 'NativeEventBridgeException($codeLabel: $message)';
  }
}

/// Immutable Dart mirror of Kotlin's `NativeEventRecord`.
@immutable
final class NativeEventRecord {
  const NativeEventRecord({
    this.schemaVersion = NativeJournalConstants.schemaVersion,
    required this.eventSeq,
    required this.eventId,
    required this.type,
    this.planId,
    this.planGeneration,
    this.segmentId,
    this.segmentIndex,
    this.expectedMode,
    this.expectedCycleCount,
    this.scheduledAtMs,
    required this.occurredAtMs,
  });

  static const Set<String> _requiredKeys = {
    'schemaVersion',
    'eventSeq',
    'eventId',
    'type',
    'planId',
    'planGeneration',
    'segmentId',
    'segmentIndex',
    'expectedMode',
    'expectedCycleCount',
    'scheduledAtMs',
    'occurredAtMs',
  };

  final int schemaVersion;
  final int eventSeq;
  final String eventId;
  final NativeEventType type;
  final String? planId;
  final int? planGeneration;
  final String? segmentId;
  final int? segmentIndex;
  final TimerMode? expectedMode;
  final int? expectedCycleCount;
  final int? scheduledAtMs;
  final int occurredAtMs;

  static NativeEventRecord parseChannelMap(Object? raw, {String context = 'event'}) {
    final map = _requireExactStringKeyMap(raw, _requiredKeys, context);

    final schemaVersion = _requireInt(map, 'schemaVersion', context);
    if (schemaVersion != NativeJournalConstants.schemaVersion) {
      throw _malformed('Unsupported $context.schemaVersion: $schemaVersion');
    }

    final eventSeq = _requireInt(map, 'eventSeq', context);
    if (eventSeq < 1) {
      throw _malformed('$context.eventSeq must be >= 1, got $eventSeq');
    }

    final eventId = _requireValidId(map, 'eventId', context);

    final rawType = _requireString(map, 'type', context);
    final type = NativeEventType.tryFromId(rawType);
    if (type == null) {
      throw _malformed('Unknown $context.type: $rawType');
    }

    final planId = _requireNullableValidId(map, 'planId', context);
    final planGeneration = _requireNullableInt(map, 'planGeneration', context);
    if (planGeneration != null && planGeneration < 0) {
      throw _malformed('$context.planGeneration must be non-negative');
    }

    final segmentId = _requireNullableValidId(map, 'segmentId', context);
    final segmentIndex = _requireNullableInt(map, 'segmentIndex', context);
    if (segmentIndex != null &&
        (segmentIndex < 0 ||
            segmentIndex > NativeJournalConstants.maxSegmentIndex)) {
      throw _malformed('$context.segmentIndex out of range: $segmentIndex');
    }

    final rawMode = _requireNullableString(map, 'expectedMode', context);
    TimerMode? expectedMode;
    if (rawMode != null) {
      expectedMode = _tryParseStrictTimerMode(rawMode);
      if (expectedMode == null) {
        throw _malformed('Unknown $context.expectedMode: $rawMode');
      }
    }

    final expectedCycleCount =
        _requireNullableInt(map, 'expectedCycleCount', context);
    if (expectedCycleCount != null && expectedCycleCount < 0) {
      throw _malformed('$context.expectedCycleCount must be non-negative');
    }

    final scheduledAtMs = _requireNullableInt(map, 'scheduledAtMs', context);
    if (scheduledAtMs != null && scheduledAtMs < 0) {
      throw _malformed('$context.scheduledAtMs must be non-negative');
    }

    final occurredAtMs = _requireInt(map, 'occurredAtMs', context);
    if (occurredAtMs < 0) {
      throw _malformed('$context.occurredAtMs must be non-negative');
    }

    if (type.isDeterministicPlanEvent) {
      if (planId == null || planGeneration == null) {
        throw _malformed(
          '${type.id} requires both planId and planGeneration',
        );
      }
      if (segmentId == null || segmentIndex == null) {
        throw _malformed(
          '${type.id} requires both segmentId and segmentIndex',
        );
      }
      if (expectedMode == null || expectedCycleCount == null) {
        throw _malformed(
          '${type.id} requires both expectedMode and expectedCycleCount',
        );
      }
      if (scheduledAtMs == null) {
        throw _malformed('${type.id} requires scheduledAtMs');
      }
    } else {
      if ((planId == null) != (planGeneration == null)) {
        throw _malformed(
          '${type.id} requires planId and planGeneration together',
        );
      }
      if ((segmentId == null) != (segmentIndex == null)) {
        throw _malformed(
          '${type.id} requires segmentId and segmentIndex together',
        );
      }
      if ((expectedMode == null) != (expectedCycleCount == null)) {
        throw _malformed(
          '${type.id} requires expectedMode and expectedCycleCount together',
        );
      }
    }

    return NativeEventRecord(
      schemaVersion: schemaVersion,
      eventSeq: eventSeq,
      eventId: eventId,
      type: type,
      planId: planId,
      planGeneration: planGeneration,
      segmentId: segmentId,
      segmentIndex: segmentIndex,
      expectedMode: expectedMode,
      expectedCycleCount: expectedCycleCount,
      scheduledAtMs: scheduledAtMs,
      occurredAtMs: occurredAtMs,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is NativeEventRecord &&
            other.schemaVersion == schemaVersion &&
            other.eventSeq == eventSeq &&
            other.eventId == eventId &&
            other.type == type &&
            other.planId == planId &&
            other.planGeneration == planGeneration &&
            other.segmentId == segmentId &&
            other.segmentIndex == segmentIndex &&
            other.expectedMode == expectedMode &&
            other.expectedCycleCount == expectedCycleCount &&
            other.scheduledAtMs == scheduledAtMs &&
            other.occurredAtMs == occurredAtMs;
  }

  @override
  int get hashCode => Object.hash(
        schemaVersion,
        eventSeq,
        eventId,
        type,
        planId,
        planGeneration,
        segmentId,
        segmentIndex,
        expectedMode,
        expectedCycleCount,
        scheduledAtMs,
        occurredAtMs,
      );
}

/// Immutable batch returned by `getPendingEvents`.
@immutable
final class NativePendingEventsBatch {
  NativePendingEventsBatch({
    this.schemaVersion = NativeJournalConstants.schemaVersion,
    required this.lastAssignedEventSeq,
    required this.lastAckedEventSeq,
    required this.health,
    required List<NativeEventRecord> events,
  }) : events = List<NativeEventRecord>.unmodifiable(events);

  static const Set<String> _requiredKeys = {
    'schemaVersion',
    'lastAssignedEventSeq',
    'lastAckedEventSeq',
    'health',
    'events',
  };

  final int schemaVersion;
  final int lastAssignedEventSeq;
  final int lastAckedEventSeq;
  final NativeJournalHealth health;
  final List<NativeEventRecord> events;

  static NativePendingEventsBatch parseChannelMap(Object? raw) {
    const context = 'pendingEventsBatch';
    final map = _requireExactStringKeyMap(raw, _requiredKeys, context);

    final schemaVersion = _requireInt(map, 'schemaVersion', context);
    if (schemaVersion != NativeJournalConstants.schemaVersion) {
      throw _malformed('Unsupported $context.schemaVersion: $schemaVersion');
    }

    final lastAssigned = _requireInt(map, 'lastAssignedEventSeq', context);
    final lastAcked = _requireInt(map, 'lastAckedEventSeq', context);
    if (lastAssigned < 0 || lastAcked < 0 || lastAcked > lastAssigned) {
      throw _malformed(
        'Invalid sequence bounds: lastAcked=$lastAcked, lastAssigned=$lastAssigned',
      );
    }

    final expectedCount = lastAssigned - lastAcked;
    if (expectedCount > NativeJournalConstants.maxPendingEvents) {
      throw _malformed(
        'Pending event count ($expectedCount) exceeds maximum (${NativeJournalConstants.maxPendingEvents})',
      );
    }

    final health = _requireHealth(map, 'health', context);
    if (!health.isReadable) {
      throw _malformed('Unexpected non-readable batch health: ${health.id}');
    }

    final rawEvents = map['events'];
    if (rawEvents is! List) {
      throw _malformed('$context.events must be a list');
    }
    if (rawEvents.length != expectedCount) {
      throw _malformed(
        'Contiguous sequence count mismatch: expected $expectedCount events, got ${rawEvents.length}',
      );
    }

    final events = <NativeEventRecord>[];
    final seenIds = <String>{};
    for (var i = 0; i < rawEvents.length; i++) {
      final record =
          NativeEventRecord.parseChannelMap(rawEvents[i], context: 'events[$i]');
      final expectedSeq = lastAcked + 1 + i;
      if (record.eventSeq != expectedSeq) {
        throw _malformed(
          'Non-contiguous eventSeq at events[$i]: expected $expectedSeq, got ${record.eventSeq}',
        );
      }
      if (!seenIds.add(record.eventId)) {
        throw _malformed('Duplicate pending eventId: ${record.eventId}');
      }
      events.add(record);
    }

    return NativePendingEventsBatch(
      schemaVersion: schemaVersion,
      lastAssignedEventSeq: lastAssigned,
      lastAckedEventSeq: lastAcked,
      health: health,
      events: events,
    );
  }
}

/// Immutable result returned by `acknowledgeEvents`.
@immutable
final class NativeAcknowledgeEventsResult {
  const NativeAcknowledgeEventsResult({
    this.schemaVersion = NativeJournalConstants.schemaVersion,
    required this.ackedThroughEventSeq,
    required this.removedCount,
    required this.remainingCount,
    required this.health,
  });

  static const Set<String> _requiredKeys = {
    'schemaVersion',
    'ackedThroughEventSeq',
    'removedCount',
    'remainingCount',
    'health',
  };

  final int schemaVersion;
  final int ackedThroughEventSeq;
  final int removedCount;
  final int remainingCount;
  final NativeJournalHealth health;

  static NativeAcknowledgeEventsResult parseChannelMap(Object? raw) {
    const context = 'acknowledgeEventsResult';
    final map = _requireExactStringKeyMap(raw, _requiredKeys, context);

    final schemaVersion = _requireInt(map, 'schemaVersion', context);
    if (schemaVersion != NativeJournalConstants.schemaVersion) {
      throw _malformed('Unsupported $context.schemaVersion: $schemaVersion');
    }

    final ackedThrough = _requireInt(map, 'ackedThroughEventSeq', context);
    final removedCount = _requireInt(map, 'removedCount', context);
    final remainingCount = _requireInt(map, 'remainingCount', context);
    if (ackedThrough < 0 || removedCount < 0 || remainingCount < 0) {
      throw _malformed('$context counts must be non-negative');
    }
    if (remainingCount > NativeJournalConstants.maxPendingEvents) {
      throw _malformed(
        '$context.remainingCount ($remainingCount) exceeds max (${NativeJournalConstants.maxPendingEvents})',
      );
    }

    final health = _requireHealth(map, 'health', context);
    if (!health.isReadable) {
      throw _malformed('Unexpected non-readable ack health: ${health.id}');
    }

    return NativeAcknowledgeEventsResult(
      schemaVersion: schemaVersion,
      ackedThroughEventSeq: ackedThrough,
      removedCount: removedCount,
      remainingCount: remainingCount,
      health: health,
    );
  }
}

/// Immutable diagnostic snapshot returned by `getJournalStatus`.
@immutable
final class NativeJournalStatus {
  const NativeJournalStatus({
    this.schemaVersion = NativeJournalConstants.schemaVersion,
    required this.health,
    required this.pendingCount,
    required this.fileSizeBytes,
    required this.maxEvents,
    required this.maxBytes,
    required this.lastAssignedEventSeq,
    required this.lastAckedEventSeq,
    required this.acceptedPlanGeneration,
    this.errorCode,
    this.rawErrorCode,
    this.errorMessage,
  });

  static const Set<String> _requiredKeys = {
    'schemaVersion',
    'health',
    'pendingCount',
    'fileSizeBytes',
    'maxEvents',
    'maxBytes',
    'lastAssignedEventSeq',
    'lastAckedEventSeq',
    'acceptedPlanGeneration',
    'errorCode',
    'errorMessage',
  };

  final int schemaVersion;
  final NativeJournalHealth health;
  final int pendingCount;
  final int fileSizeBytes;
  final int maxEvents;
  final int maxBytes;
  final int? lastAssignedEventSeq;
  final int? lastAckedEventSeq;
  final int? acceptedPlanGeneration;
  final NativeJournalErrorCode? errorCode;
  final String? rawErrorCode;
  final String? errorMessage;

  static NativeJournalStatus parseChannelMap(Object? raw) {
    const context = 'journalStatus';
    final map = _requireExactStringKeyMap(raw, _requiredKeys, context);

    final schemaVersion = _requireInt(map, 'schemaVersion', context);
    if (schemaVersion != NativeJournalConstants.schemaVersion) {
      throw _malformed('Unsupported $context.schemaVersion: $schemaVersion');
    }

    final health = _requireHealth(map, 'health', context);
    final pendingCount = _requireInt(map, 'pendingCount', context);
    final fileSizeBytes = _requireInt(map, 'fileSizeBytes', context);
    final maxEvents = _requireInt(map, 'maxEvents', context);
    final maxBytes = _requireInt(map, 'maxBytes', context);
    if (pendingCount < 0 || fileSizeBytes < 0 || maxEvents <= 0 || maxBytes <= 0) {
      throw _malformed('$context numeric limits must be valid non-negative integers');
    }

    final lastAssigned = _requireNullableInt(map, 'lastAssignedEventSeq', context);
    final lastAcked = _requireNullableInt(map, 'lastAckedEventSeq', context);
    final acceptedGen = _requireNullableInt(map, 'acceptedPlanGeneration', context);
    final rawErrorCode = _requireNullableString(map, 'errorCode', context);
    final errorMessage = _requireNullableString(map, 'errorMessage', context);

    if (health.isReadable) {
      if (lastAssigned == null || lastAcked == null || acceptedGen == null) {
        throw _malformed(
          'Readable $context requires non-null sequence and plan generation headers',
        );
      }
      if (lastAssigned < 0 || lastAcked < 0 || lastAcked > lastAssigned) {
        throw _malformed(
          'Invalid $context sequence bounds: lastAcked=$lastAcked, lastAssigned=$lastAssigned',
        );
      }
      if (pendingCount != lastAssigned - lastAcked) {
        throw _malformed(
          '$context.pendingCount ($pendingCount) does not match lastAssigned - lastAcked (${lastAssigned - lastAcked})',
        );
      }
      if (pendingCount > maxEvents ||
          pendingCount > NativeJournalConstants.maxPendingEvents) {
        throw _malformed(
          '$context.pendingCount ($pendingCount) exceeds maximum ($maxEvents)',
        );
      }
      if (acceptedGen < -1) {
        throw _malformed(
          '$context.acceptedPlanGeneration must be >= -1, got $acceptedGen',
        );
      }
    } else if (acceptedGen != null && acceptedGen < -1) {
      throw _malformed(
        '$context.acceptedPlanGeneration must be >= -1, got $acceptedGen',
      );
    }

    final parsedErrorCode = rawErrorCode == null
        ? null
        : (NativeJournalErrorCode.tryFromNativeCode(rawErrorCode) ??
            NativeJournalErrorCode.unknown);

    return NativeJournalStatus(
      schemaVersion: schemaVersion,
      health: health,
      pendingCount: pendingCount,
      fileSizeBytes: fileSizeBytes,
      maxEvents: maxEvents,
      maxBytes: maxBytes,
      lastAssignedEventSeq: lastAssigned,
      lastAckedEventSeq: lastAcked,
      acceptedPlanGeneration: acceptedGen,
      errorCode: parsedErrorCode,
      rawErrorCode: rawErrorCode,
      errorMessage: errorMessage,
    );
  }
}

Map<String, Object?> _requireExactStringKeyMap(
  Object? raw,
  Set<String> expectedKeys,
  String context,
) {
  if (raw is! Map) {
    throw _malformed('$context must be a map');
  }
  final normalized = <String, Object?>{};
  for (final entry in raw.entries) {
    final key = entry.key;
    if (key is! String) {
      throw _malformed('$context contains a non-string key');
    }
    if (!expectedKeys.contains(key)) {
      throw _malformed("Unexpected key '$key' in $context");
    }
    normalized[key] = entry.value;
  }
  for (final expected in expectedKeys) {
    if (!normalized.containsKey(expected)) {
      throw _malformed("Missing required key '$expected' in $context");
    }
  }
  return normalized;
}

int _requireInt(Map<String, Object?> map, String key, String context) {
  final value = map[key];
  if (value is! int) {
    throw _malformed("$context.$key must be an exact int");
  }
  return value;
}

int? _requireNullableInt(Map<String, Object?> map, String key, String context) {
  final value = map[key];
  if (value == null) return null;
  if (value is! int) {
    throw _malformed("$context.$key must be an exact int or null");
  }
  return value;
}

String _requireString(Map<String, Object?> map, String key, String context) {
  final value = map[key];
  if (value is! String) {
    throw _malformed("$context.$key must be a string");
  }
  return value;
}

String? _requireNullableString(
  Map<String, Object?> map,
  String key,
  String context,
) {
  final value = map[key];
  if (value == null) return null;
  if (value is! String) {
    throw _malformed("$context.$key must be a string or null");
  }
  return value;
}

String _requireValidId(Map<String, Object?> map, String key, String context) {
  final value = _requireString(map, key, context);
  _validateId(value, '$context.$key');
  return value;
}

String? _requireNullableValidId(
  Map<String, Object?> map,
  String key,
  String context,
) {
  final value = _requireNullableString(map, key, context);
  if (value != null) {
    _validateId(value, '$context.$key');
  }
  return value;
}

void _validateId(String value, String fieldName) {
  if (value.trim().isEmpty) {
    throw _malformed('$fieldName must be non-blank');
  }
  if (value != value.trim()) {
    throw _malformed('$fieldName must not have leading or trailing whitespace');
  }
  if (value.length > NativeJournalConstants.maxIdLength) {
    throw _malformed(
      '$fieldName length (${value.length}) exceeds max (${NativeJournalConstants.maxIdLength})',
    );
  }
}

NativeJournalHealth _requireHealth(
  Map<String, Object?> map,
  String key,
  String context,
) {
  final raw = _requireString(map, key, context);
  final health = NativeJournalHealth.tryFromId(raw);
  if (health == null) {
    throw _malformed('Unknown $context.$key: $raw');
  }
  return health;
}

TimerMode? _tryParseStrictTimerMode(String raw) {
  return switch (raw) {
    'pomodoro' => TimerMode.pomodoro,
    'shortBreak' => TimerMode.shortBreak,
    'longBreak' => TimerMode.longBreak,
    _ => null,
  };
}

NativeEventBridgeException _malformed(String message) =>
    NativeEventBridgeException(
      errorCode: NativeJournalErrorCode.malformedResponse,
      rawCode: NativeJournalErrorCode.malformedResponse.code,
      message: message,
    );
