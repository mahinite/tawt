import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'native_event_record.dart';
import 'transition_plan.dart';

/// Shared constants mirroring Kotlin's `InstalledPlanConstants` and
/// `BackgroundControlConstants`.
abstract final class BackgroundControlConstants {
  static const int schemaVersion = 1;
  static const int maxReasonLength = 128;
  static const int noPlanGeneration = -1;
  static const String channelName = 'dev.tawt.tawt/background_control/v1';
  static const String silentSoundUri = 'silent';
}

/// Health status reported for native `installed_plan.v1.json`.
enum InstalledPlanHealth {
  healthy('healthy'),
  corrupt('corrupt'),
  ioError('ioError');

  const InstalledPlanHealth(this.id);

  final String id;

  static InstalledPlanHealth? tryFromId(Object? raw) {
    if (raw is! String) return null;
    return switch (raw) {
      'healthy' => InstalledPlanHealth.healthy,
      'corrupt' => InstalledPlanHealth.corrupt,
      'ioError' => InstalledPlanHealth.ioError,
      _ => null,
    };
  }
}

/// Sound picker category accepted by `pickSystemSound(type)`.
enum SystemSoundType {
  notification('notification'),
  alarm('alarm');

  const SystemSoundType(this.id);

  final String id;

  static SystemSoundType? tryFromId(Object? raw) {
    if (raw is! String) return null;
    return switch (raw) {
      'notification' => SystemSoundType.notification,
      'alarm' => SystemSoundType.alarm,
      _ => null,
    };
  }
}

/// Approved Stage D3 control-channel error codes plus client-side categories.
enum BackgroundControlErrorCode {
  invalidArgument('INVALID_ARGUMENT'),
  invalidPlan('INVALID_PLAN'),
  planStorageCorrupt('PLAN_STORAGE_CORRUPT'),
  planStorageIoError('PLAN_STORAGE_IO_ERROR'),
  planStaleGeneration('PLAN_STALE_GENERATION'),
  planGenerationConflict('PLAN_GENERATION_CONFLICT'),
  planTooLarge('PLAN_TOO_LARGE'),
  planBlockedByPendingEvents('PLAN_BLOCKED_BY_PENDING_EVENTS'),
  journalCorrupt('JOURNAL_CORRUPT'),
  journalFull('JOURNAL_FULL'),
  journalIoError('JOURNAL_IO_ERROR'),
  stalePlanEvent('STALE_PLAN_EVENT'),
  planIdConflict('PLAN_ID_CONFLICT'),
  invalidEventOrder('INVALID_EVENT_ORDER'),
  legacyCleanupFailed('LEGACY_CLEANUP_FAILED'),
  platformUnavailable('PLATFORM_UNAVAILABLE'),
  soundPickerUnavailable('SOUND_PICKER_UNAVAILABLE'),
  soundPickerCancelled('SOUND_PICKER_CANCELLED'),
  soundPickerBusy('SOUND_PICKER_BUSY'),
  internalError('INTERNAL_ERROR'),
  channelUnavailable('CHANNEL_UNAVAILABLE'),
  timeout('TIMEOUT'),
  malformedResponse('MALFORMED_RESPONSE'),
  unknown('UNKNOWN');

  const BackgroundControlErrorCode(this.code);

  final String code;

  static BackgroundControlErrorCode? tryFromNativeCode(Object? raw) {
    if (raw is! String) return null;
    return switch (raw) {
      'INVALID_ARGUMENT' => BackgroundControlErrorCode.invalidArgument,
      'INVALID_PLAN' => BackgroundControlErrorCode.invalidPlan,
      'PLAN_STORAGE_CORRUPT' => BackgroundControlErrorCode.planStorageCorrupt,
      'PLAN_STORAGE_IO_ERROR' => BackgroundControlErrorCode.planStorageIoError,
      'PLAN_STALE_GENERATION' => BackgroundControlErrorCode.planStaleGeneration,
      'PLAN_GENERATION_CONFLICT' =>
        BackgroundControlErrorCode.planGenerationConflict,
      'PLAN_TOO_LARGE' => BackgroundControlErrorCode.planTooLarge,
      'PLAN_BLOCKED_BY_PENDING_EVENTS' =>
        BackgroundControlErrorCode.planBlockedByPendingEvents,
      'JOURNAL_CORRUPT' => BackgroundControlErrorCode.journalCorrupt,
      'JOURNAL_FULL' => BackgroundControlErrorCode.journalFull,
      'JOURNAL_IO_ERROR' => BackgroundControlErrorCode.journalIoError,
      'STALE_PLAN_EVENT' => BackgroundControlErrorCode.stalePlanEvent,
      'PLAN_ID_CONFLICT' => BackgroundControlErrorCode.planIdConflict,
      'INVALID_EVENT_ORDER' => BackgroundControlErrorCode.invalidEventOrder,
      'LEGACY_CLEANUP_FAILED' => BackgroundControlErrorCode.legacyCleanupFailed,
      'PLATFORM_UNAVAILABLE' => BackgroundControlErrorCode.platformUnavailable,
      'SOUND_PICKER_UNAVAILABLE' =>
        BackgroundControlErrorCode.soundPickerUnavailable,
      'SOUND_PICKER_CANCELLED' =>
        BackgroundControlErrorCode.soundPickerCancelled,
      'SOUND_PICKER_BUSY' => BackgroundControlErrorCode.soundPickerBusy,
      'INTERNAL_ERROR' => BackgroundControlErrorCode.internalError,
      _ => null,
    };
  }
}

/// Typed exception thrown by [BackgroundControlClient].
final class BackgroundControlException implements Exception {
  const BackgroundControlException({
    required this.errorCode,
    required this.rawCode,
    required this.message,
    this.health,
    this.pendingCount,
    this.cause,
  });

  final BackgroundControlErrorCode errorCode;
  final String rawCode;
  final String message;
  final String? health;
  final int? pendingCount;
  final Object? cause;

  @override
  String toString() =>
      'BackgroundControlException(code: $rawCode, message: $message'
      '${health != null ? ', health: $health' : ''}'
      '${pendingCount != null ? ', pendingCount: $pendingCount' : ''})';
}

/// Parsed diagnostic status of native `installed_plan.v1.json`.
@immutable
final class InstalledPlanStatus {
  const InstalledPlanStatus({
    required this.schemaVersion,
    required this.health,
    required this.active,
    required this.planId,
    required this.planGeneration,
    required this.currentSegmentIndex,
    required this.segmentCount,
    required this.highestPlanGeneration,
    required this.activeAlarmArmed,
    required this.fileSizeBytes,
    this.errorCode,
    this.rawErrorCode,
    this.errorMessage,
  });

  final int schemaVersion;
  final InstalledPlanHealth health;
  final bool active;
  final String? planId;
  final int? planGeneration;
  final int? currentSegmentIndex;
  final int? segmentCount;
  final int? highestPlanGeneration;
  final bool activeAlarmArmed;
  final int fileSizeBytes;
  final BackgroundControlErrorCode? errorCode;
  final String? rawErrorCode;
  final String? errorMessage;

  static const Set<String> _expectedKeys = <String>{
    'schemaVersion',
    'health',
    'active',
    'planId',
    'planGeneration',
    'currentSegmentIndex',
    'segmentCount',
    'highestPlanGeneration',
    'activeAlarmArmed',
    'fileSizeBytes',
    'errorCode',
    'errorMessage',
  };

  static InstalledPlanStatus parseChannelMap(
    Object? raw, {
    String context = 'installedPlan',
  }) {
    final map = _requireExactStringKeyMap(raw, _expectedKeys, context);
    final schemaVersion = _requireInt(map, 'schemaVersion', context);
    if (schemaVersion != BackgroundControlConstants.schemaVersion) {
      throw _malformed(
        'Unsupported $context.schemaVersion: $schemaVersion',
      );
    }
    final health = InstalledPlanHealth.tryFromId(map['health']);
    if (health == null) {
      throw _malformed('Invalid $context.health: ${map['health']}');
    }
    final active = _requireBool(map, 'active', context);
    final planId = _optionalString(map, 'planId', context);
    final planGeneration = _optionalInt(map, 'planGeneration', context);
    final currentSegmentIndex =
        _optionalInt(map, 'currentSegmentIndex', context);
    final segmentCount = _optionalInt(map, 'segmentCount', context);
    final highestPlanGeneration =
        _optionalInt(map, 'highestPlanGeneration', context);
    final activeAlarmArmed = _requireBool(map, 'activeAlarmArmed', context);
    final fileSizeBytes = _requireInt(map, 'fileSizeBytes', context);
    if (fileSizeBytes < 0) {
      throw _malformed('$context.fileSizeBytes must be non-negative');
    }
    final rawErrorCode = _optionalString(map, 'errorCode', context);
    final errorMessage = _optionalString(map, 'errorMessage', context);

    if (health == InstalledPlanHealth.healthy) {
      if (highestPlanGeneration == null ||
          highestPlanGeneration < BackgroundControlConstants.noPlanGeneration) {
        throw _malformed(
          'Invalid $context.highestPlanGeneration: $highestPlanGeneration',
        );
      }
      if (active) {
        if (planId == null || planId.trim().isEmpty) {
          throw _malformed('Active $context requires non-empty planId');
        }
        if (planGeneration == null || planGeneration < 0) {
          throw _malformed(
            'Active $context requires non-negative planGeneration',
          );
        }
        if (segmentCount == null || segmentCount <= 0) {
          throw _malformed('Active $context requires positive segmentCount');
        }
        if (currentSegmentIndex == null ||
            currentSegmentIndex < 0 ||
            currentSegmentIndex >= segmentCount) {
          throw _malformed(
            'Active $context.currentSegmentIndex out of bounds',
          );
        }
      } else if (planId != null ||
          planGeneration != null ||
          currentSegmentIndex != null ||
          segmentCount != null ||
          activeAlarmArmed) {
        throw _malformed(
          'Inactive $context must have null plan fields and activeAlarmArmed == false',
        );
      }
    } else if (active) {
      throw _malformed('Unhealthy $context cannot report active == true');
    }

    final parsedErrorCode = rawErrorCode == null
        ? null
        : (BackgroundControlErrorCode.tryFromNativeCode(rawErrorCode) ??
            BackgroundControlErrorCode.unknown);

    return InstalledPlanStatus(
      schemaVersion: schemaVersion,
      health: health,
      active: active,
      planId: planId,
      planGeneration: planGeneration,
      currentSegmentIndex: currentSegmentIndex,
      segmentCount: segmentCount,
      highestPlanGeneration: highestPlanGeneration,
      activeAlarmArmed: activeAlarmArmed,
      fileSizeBytes: fileSizeBytes,
      errorCode: parsedErrorCode,
      rawErrorCode: rawErrorCode,
      errorMessage: errorMessage,
    );
  }
}

/// Parsed response from `installPlan`.
@immutable
final class InstallPlanResult {
  const InstallPlanResult({
    required this.installed,
    required this.installedPlan,
  });

  final bool installed;
  final InstalledPlanStatus installedPlan;

  static const Set<String> _expectedKeys = <String>{
    'installed',
    'installedPlan',
  };

  static InstallPlanResult parseChannelMap(Object? raw) {
    final map = _requireExactStringKeyMap(raw, _expectedKeys, 'installPlan');
    return InstallPlanResult(
      installed: _requireBool(map, 'installed', 'installPlan'),
      installedPlan: InstalledPlanStatus.parseChannelMap(map['installedPlan']),
    );
  }
}

/// Parsed response from `cancelPlan`.
@immutable
final class CancelPlanResult {
  const CancelPlanResult({
    required this.cancelled,
    required this.wasActive,
    required this.reason,
    required this.installedPlan,
  });

  final bool cancelled;
  final bool wasActive;
  final String reason;
  final InstalledPlanStatus installedPlan;

  static const Set<String> _expectedKeys = <String>{
    'cancelled',
    'wasActive',
    'reason',
    'installedPlan',
  };

  static CancelPlanResult parseChannelMap(Object? raw) {
    final map = _requireExactStringKeyMap(raw, _expectedKeys, 'cancelPlan');
    return CancelPlanResult(
      cancelled: _requireBool(map, 'cancelled', 'cancelPlan'),
      wasActive: _requireBool(map, 'wasActive', 'cancelPlan'),
      reason: _requireString(map, 'reason', 'cancelPlan'),
      installedPlan: InstalledPlanStatus.parseChannelMap(map['installedPlan']),
    );
  }
}

/// Parsed response from `getBackgroundStatus`.
@immutable
final class BackgroundStatus {
  const BackgroundStatus({
    required this.schemaVersion,
    required this.sdkInt,
    required this.notificationsEnabled,
    required this.postNotificationsGranted,
    required this.canScheduleExactAlarms,
    required this.installedPlan,
    required this.journal,
  });

  final int schemaVersion;
  final int sdkInt;
  final bool notificationsEnabled;
  final bool postNotificationsGranted;
  final bool canScheduleExactAlarms;
  final InstalledPlanStatus installedPlan;
  final NativeJournalStatus journal;

  static const Set<String> _expectedKeys = <String>{
    'schemaVersion',
    'sdkInt',
    'notificationsEnabled',
    'postNotificationsGranted',
    'canScheduleExactAlarms',
    'installedPlan',
    'journal',
  };

  static BackgroundStatus parseChannelMap(Object? raw) {
    final map =
        _requireExactStringKeyMap(raw, _expectedKeys, 'getBackgroundStatus');
    final schemaVersion =
        _requireInt(map, 'schemaVersion', 'getBackgroundStatus');
    if (schemaVersion != BackgroundControlConstants.schemaVersion) {
      throw _malformed(
        'Unsupported getBackgroundStatus.schemaVersion: $schemaVersion',
      );
    }
    final sdkInt = _requireInt(map, 'sdkInt', 'getBackgroundStatus');
    if (sdkInt < 1) {
      throw _malformed('getBackgroundStatus.sdkInt must be positive');
    }
    final NativeJournalStatus journal;
    try {
      journal = NativeJournalStatus.parseChannelMap(map['journal']);
    } on NativeEventBridgeException catch (e) {
      throw BackgroundControlException(
        errorCode: BackgroundControlErrorCode.malformedResponse,
        rawCode: BackgroundControlErrorCode.malformedResponse.code,
        message: 'Malformed journal status in getBackgroundStatus: ${e.message}',
        cause: e,
      );
    }
    return BackgroundStatus(
      schemaVersion: schemaVersion,
      sdkInt: sdkInt,
      notificationsEnabled:
          _requireBool(map, 'notificationsEnabled', 'getBackgroundStatus'),
      postNotificationsGranted:
          _requireBool(map, 'postNotificationsGranted', 'getBackgroundStatus'),
      canScheduleExactAlarms:
          _requireBool(map, 'canScheduleExactAlarms', 'getBackgroundStatus'),
      installedPlan: InstalledPlanStatus.parseChannelMap(map['installedPlan']),
      journal: journal,
    );
  }
}

/// Parsed response from `cancelLegacyNotification1001` (Stage D2 preserved).
@immutable
final class LegacyNotificationCleanupResult {
  const LegacyNotificationCleanupResult({
    required this.notificationId,
    required this.displayedNotificationCancelled,
    required this.scheduledAlarmFound,
    required this.scheduledAlarmCancelled,
    required this.ok,
    required this.errors,
  });

  final int notificationId;
  final bool displayedNotificationCancelled;
  final bool scheduledAlarmFound;
  final bool scheduledAlarmCancelled;
  final bool ok;
  final List<String> errors;

  static const Set<String> _expectedKeys = <String>{
    'notificationId',
    'displayedNotificationCancelled',
    'scheduledAlarmFound',
    'scheduledAlarmCancelled',
    'ok',
    'errors',
  };

  static LegacyNotificationCleanupResult parseChannelMap(Object? raw) {
    final map = _requireExactStringKeyMap(
      raw,
      _expectedKeys,
      'cancelLegacyNotification1001',
    );
    final rawErrors = map['errors'];
    if (rawErrors is! List || rawErrors.any((item) => item is! String)) {
      throw _malformed('cancelLegacyNotification1001.errors must be a string list');
    }
    return LegacyNotificationCleanupResult(
      notificationId:
          _requireInt(map, 'notificationId', 'cancelLegacyNotification1001'),
      displayedNotificationCancelled: _requireBool(
        map,
        'displayedNotificationCancelled',
        'cancelLegacyNotification1001',
      ),
      scheduledAlarmFound: _requireBool(
        map,
        'scheduledAlarmFound',
        'cancelLegacyNotification1001',
      ),
      scheduledAlarmCancelled: _requireBool(
        map,
        'scheduledAlarmCancelled',
        'cancelLegacyNotification1001',
      ),
      ok: _requireBool(map, 'ok', 'cancelLegacyNotification1001'),
      errors: List<String>.unmodifiable(rawErrors.cast<String>()),
    );
  }
}

/// Parsed response from `openExactAlarmSettings`.
@immutable
final class ExactAlarmSettingsResult {
  const ExactAlarmSettingsResult({
    required this.opened,
    required this.supported,
  });

  final bool opened;
  final bool supported;

  static const Set<String> _expectedKeys = <String>{'opened', 'supported'};

  static ExactAlarmSettingsResult parseChannelMap(Object? raw) {
    final map = _requireExactStringKeyMap(
      raw,
      _expectedKeys,
      'openExactAlarmSettings',
    );
    return ExactAlarmSettingsResult(
      opened: _requireBool(map, 'opened', 'openExactAlarmSettings'),
      supported: _requireBool(map, 'supported', 'openExactAlarmSettings'),
    );
  }
}

/// Parsed response from `requestNotificationPermission`.
@immutable
final class NotificationPermissionResult {
  const NotificationPermissionResult({
    required this.granted,
    required this.requested,
    required this.supported,
  });

  final bool granted;
  final bool requested;
  final bool supported;

  static const Set<String> _expectedKeys = <String>{
    'granted',
    'requested',
    'supported',
  };

  static NotificationPermissionResult parseChannelMap(Object? raw) {
    final map = _requireExactStringKeyMap(
      raw,
      _expectedKeys,
      'requestNotificationPermission',
    );
    return NotificationPermissionResult(
      granted: _requireBool(map, 'granted', 'requestNotificationPermission'),
      requested:
          _requireBool(map, 'requested', 'requestNotificationPermission'),
      supported:
          _requireBool(map, 'supported', 'requestNotificationPermission'),
    );
  }
}

/// Parsed response from `pickSystemSound`.
@immutable
final class PickSystemSoundResult {
  const PickSystemSoundResult({
    required this.type,
    required this.uri,
  });

  final SystemSoundType type;
  final String? uri;

  static const Set<String> _expectedKeys = <String>{'type', 'uri'};

  static PickSystemSoundResult parseChannelMap(Object? raw) {
    final map =
        _requireExactStringKeyMap(raw, _expectedKeys, 'pickSystemSound');
    final type = SystemSoundType.tryFromId(map['type']);
    if (type == null) {
      throw _malformed('Invalid pickSystemSound.type: ${map['type']}');
    }
    return PickSystemSoundResult(
      type: type,
      uri: _optionalString(map, 'uri', 'pickSystemSound'),
    );
  }
}

/// Strict Flutter-side client for `dev.tawt.tawt/background_control/v1`.
final class BackgroundControlClient {
  BackgroundControlClient({
    MethodChannel? channel,
    this.timeout = defaultTimeout,
  }) : _channel = channel ?? const MethodChannel(channelName);

  static const String channelName = BackgroundControlConstants.channelName;
  static const Duration defaultTimeout = Duration(seconds: 5);

  static const String methodInstallPlan = 'installPlan';
  static const String methodCancelPlan = 'cancelPlan';
  static const String methodGetBackgroundStatus = 'getBackgroundStatus';
  static const String methodCancelLegacyNotification1001 =
      'cancelLegacyNotification1001';
  static const String methodOpenExactAlarmSettings = 'openExactAlarmSettings';
  static const String methodRequestNotificationPermission =
      'requestNotificationPermission';
  static const String methodPickSystemSound = 'pickSystemSound';

  final MethodChannel _channel;
  final Duration timeout;
  bool _isSoundPickerInFlight = false;

  /// Validates [plan] locally, serializes it to JSON, and invokes `installPlan`.
  Future<InstallPlanResult> installPlan(TransitionPlan plan) async {
    final validationError = TransitionPlan.validate(plan);
    if (validationError != null) {
      throw BackgroundControlException(
        errorCode: BackgroundControlErrorCode.invalidPlan,
        rawCode: BackgroundControlErrorCode.invalidPlan.code,
        message: validationError,
      );
    }
    return installPlanJson(jsonEncode(plan.toJson()));
  }

  /// Sends a pre-serialized [planJson] payload to native `installPlan`.
  Future<InstallPlanResult> installPlanJson(String planJson) async {
    if (planJson.trim().isEmpty) {
      throw const BackgroundControlException(
        errorCode: BackgroundControlErrorCode.invalidArgument,
        rawCode: 'INVALID_ARGUMENT',
        message: 'planJson must be non-blank',
      );
    }
    final raw = await _invoke(
      methodInstallPlan,
      <String, Object>{'planJson': planJson},
    );
    return InstallPlanResult.parseChannelMap(raw);
  }

  /// Cancels the active plan (or advances the cancellation tombstone).
  Future<CancelPlanResult> cancelPlan({
    required int planGeneration,
    required String reason,
  }) async {
    if (planGeneration < 0) {
      throw BackgroundControlException(
        errorCode: BackgroundControlErrorCode.invalidArgument,
        rawCode: BackgroundControlErrorCode.invalidArgument.code,
        message: 'planGeneration must be non-negative, got $planGeneration',
      );
    }
    if (reason.trim().isEmpty || reason != reason.trim()) {
      throw BackgroundControlException(
        errorCode: BackgroundControlErrorCode.invalidArgument,
        rawCode: BackgroundControlErrorCode.invalidArgument.code,
        message: 'reason must be a non-blank trimmed string',
      );
    }
    if (reason.length > BackgroundControlConstants.maxReasonLength) {
      throw BackgroundControlException(
        errorCode: BackgroundControlErrorCode.invalidArgument,
        rawCode: BackgroundControlErrorCode.invalidArgument.code,
        message:
            'reason length exceeds max (${BackgroundControlConstants.maxReasonLength})',
      );
    }
    final raw = await _invoke(
      methodCancelPlan,
      <String, Object>{
        'planGeneration': planGeneration,
        'reason': reason,
      },
    );
    return CancelPlanResult.parseChannelMap(raw);
  }

  /// Queries SDK level, permission flags, installed-plan status, and journal status.
  Future<BackgroundStatus> getBackgroundStatus() async {
    final raw = await _invoke(methodGetBackgroundStatus);
    return BackgroundStatus.parseChannelMap(raw);
  }

  /// Invokes Stage D2's idempotent native cleanup for legacy notification ID `1001`.
  Future<LegacyNotificationCleanupResult> cancelLegacyNotification1001() async {
    final raw = await _invoke(methodCancelLegacyNotification1001);
    return LegacyNotificationCleanupResult.parseChannelMap(raw);
  }

  /// Opens Android's exact-alarm permission settings screen (API 31+).
  Future<ExactAlarmSettingsResult> openExactAlarmSettings() async {
    final raw = await _invoke(methodOpenExactAlarmSettings);
    return ExactAlarmSettingsResult.parseChannelMap(raw);
  }

  /// Requests Android 13+ `POST_NOTIFICATIONS` permission when supported.
  Future<NotificationPermissionResult> requestNotificationPermission() async {
    final raw = await _invoke(methodRequestNotificationPermission);
    return NotificationPermissionResult.parseChannelMap(raw);
  }

  /// Opens the native Android system ringtone/alarm picker (`type`:
  /// `notification` or `alarm`). Returns `{"type": ..., "uri": ...}` where
  /// `null` URI means system default and [BackgroundControlConstants.silentSoundUri]
  /// means Silent. Throws [BackgroundControlErrorCode.soundPickerCancelled] when
  /// the user cancels without changing the saved selection, and
  /// [BackgroundControlErrorCode.soundPickerBusy] if a picker request is
  /// already open.
  ///
  /// Uses [_invokeInteractive] so user-driven selection is not cut off by the
  /// short [timeout] used for ordinary background-control calls.
  Future<PickSystemSoundResult> pickSystemSound(SystemSoundType type) async {
    if (_isSoundPickerInFlight) {
      throw BackgroundControlException(
        errorCode: BackgroundControlErrorCode.soundPickerBusy,
        rawCode: BackgroundControlErrorCode.soundPickerBusy.code,
        message: 'A system sound picker is already open',
      );
    }
    _isSoundPickerInFlight = true;
    try {
      final raw = await _invokeInteractive(
        methodPickSystemSound,
        <String, Object>{'type': type.id},
      );
      return PickSystemSoundResult.parseChannelMap(raw);
    } finally {
      _isSoundPickerInFlight = false;
    }
  }

  Future<Object?> _invoke(String method, [Object? arguments]) async {
    try {
      return await _channel
          .invokeMethod<Object?>(method, arguments)
          .timeout(timeout);
    } on TimeoutException catch (e) {
      throw BackgroundControlException(
        errorCode: BackgroundControlErrorCode.timeout,
        rawCode: BackgroundControlErrorCode.timeout.code,
        message: 'Background control call "$method" timed out after '
            '${timeout.inMilliseconds}ms',
        cause: e,
      );
    } catch (e) {
      throw _mapChannelError(method, e);
    }
  }

  Future<Object?> _invokeInteractive(
    String method, [
    Object? arguments,
  ]) async {
    try {
      return await _channel.invokeMethod<Object?>(method, arguments);
    } catch (e) {
      throw _mapChannelError(method, e);
    }
  }

  BackgroundControlException _mapChannelError(String method, Object e) {
    if (e is MissingPluginException) {
      return BackgroundControlException(
        errorCode: BackgroundControlErrorCode.channelUnavailable,
        rawCode: BackgroundControlErrorCode.channelUnavailable.code,
        message: e.message ?? 'Background control channel is unavailable',
        cause: e,
      );
    }
    if (e is PlatformException) {
      return _mapPlatformException(e);
    }
    if (e is BackgroundControlException) {
      return e;
    }
    return BackgroundControlException(
      errorCode: BackgroundControlErrorCode.malformedResponse,
      rawCode: BackgroundControlErrorCode.malformedResponse.code,
      message: 'Unexpected channel failure for $method',
      cause: e,
    );
  }

  BackgroundControlException _mapPlatformException(PlatformException e) {
    final mappedCode = BackgroundControlErrorCode.tryFromNativeCode(e.code) ??
        BackgroundControlErrorCode.unknown;

    String? health;
    int? pendingCount;
    final details = e.details;
    if (details is Map) {
      final rawHealth = details['health'];
      if (rawHealth is String) {
        health = rawHealth;
      }
      final rawPending = details['pendingCount'];
      if (rawPending is int && rawPending >= 0) {
        pendingCount = rawPending;
      }
    }

    return BackgroundControlException(
      errorCode: mappedCode,
      rawCode: e.code,
      message: e.message ?? 'Native background control error (${e.code})',
      health: health,
      pendingCount: pendingCount,
      cause: e,
    );
  }
}

BackgroundControlException _malformed(String message) =>
    BackgroundControlException(
      errorCode: BackgroundControlErrorCode.malformedResponse,
      rawCode: BackgroundControlErrorCode.malformedResponse.code,
      message: message,
    );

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
    throw _malformed('$context.$key must be an integer');
  }
  return value;
}

int? _optionalInt(Map<String, Object?> map, String key, String context) {
  final value = map[key];
  if (value == null) return null;
  if (value is! int) {
    throw _malformed('$context.$key must be an integer or null');
  }
  return value;
}

bool _requireBool(Map<String, Object?> map, String key, String context) {
  final value = map[key];
  if (value is! bool) {
    throw _malformed('$context.$key must be a boolean');
  }
  return value;
}

String _requireString(Map<String, Object?> map, String key, String context) {
  final value = map[key];
  if (value is! String) {
    throw _malformed('$context.$key must be a string');
  }
  return value;
}

String? _optionalString(Map<String, Object?> map, String key, String context) {
  final value = map[key];
  if (value == null) return null;
  if (value is! String) {
    throw _malformed('$context.$key must be a string or null');
  }
  return value;
}
