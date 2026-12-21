import 'package:flutter/services.dart';

import 'native_event_record.dart';

/// Strict Flutter-side client for `dev.tawt.tawt/background_events/v1`.
///
/// Enforces:
/// - Exact method names and request payloads.
/// - Local rejection of negative `throughEventSeq` before hitting platform code.
/// - Strict validation and contiguous sequence verification of native responses.
/// - Predictable mapping of [PlatformException], [MissingPluginException], and
///   malformed payloads to [NativeEventBridgeException].
final class NativeEventJournalClient {
  NativeEventJournalClient({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel(channelName);

  static const String channelName = NativeJournalConstants.channelName;
  static const String methodGetPendingEvents = 'getPendingEvents';
  static const String methodAcknowledgeEvents = 'acknowledgeEvents';
  static const String methodHasPendingEvents = 'hasPendingEvents';
  static const String methodGetJournalStatus = 'getJournalStatus';

  final MethodChannel _channel;

  /// Fetches all unacknowledged pending events and verifies exact contiguity.
  Future<NativePendingEventsBatch> getPendingEvents() async {
    final raw = await _invoke(methodGetPendingEvents);
    return NativePendingEventsBatch.parseChannelMap(raw);
  }

  /// Cumulatively acknowledges all events with `eventSeq <= throughEventSeq`.
  Future<NativeAcknowledgeEventsResult> acknowledgeEvents({
    required int throughEventSeq,
  }) async {
    if (throughEventSeq < 0) {
      throw NativeEventBridgeException(
        errorCode: NativeJournalErrorCode.invalidArgument,
        rawCode: NativeJournalErrorCode.invalidArgument.code,
        message: 'throughEventSeq must be non-negative, got $throughEventSeq',
      );
    }
    final raw = await _invoke(
      methodAcknowledgeEvents,
      <String, Object>{'throughEventSeq': throughEventSeq},
    );
    return NativeAcknowledgeEventsResult.parseChannelMap(raw);
  }

  /// Returns `true` when at least one unacknowledged event remains pending.
  Future<bool> hasPendingEvents() async {
    final raw = await _invoke(methodHasPendingEvents);
    if (raw is! bool) {
      throw NativeEventBridgeException(
        errorCode: NativeJournalErrorCode.malformedResponse,
        rawCode: NativeJournalErrorCode.malformedResponse.code,
        message: 'hasPendingEvents must return a boolean',
      );
    }
    return raw;
  }

  /// Returns current journal health, bounds, sequence headers, and diagnostics.
  Future<NativeJournalStatus> getJournalStatus() async {
    final raw = await _invoke(methodGetJournalStatus);
    return NativeJournalStatus.parseChannelMap(raw);
  }

  Future<Object?> _invoke(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<Object?>(method, arguments);
    } on MissingPluginException catch (e) {
      throw NativeEventBridgeException(
        errorCode: NativeJournalErrorCode.channelUnavailable,
        rawCode: NativeJournalErrorCode.channelUnavailable.code,
        message: e.message ?? 'Background events channel is unavailable',
        cause: e,
      );
    } on PlatformException catch (e) {
      throw _mapPlatformException(e);
    } on NativeEventBridgeException {
      rethrow;
    } catch (e) {
      throw NativeEventBridgeException(
        errorCode: NativeJournalErrorCode.malformedResponse,
        rawCode: NativeJournalErrorCode.malformedResponse.code,
        message: 'Unexpected channel failure for $method',
        cause: e,
      );
    }
  }

  NativeEventBridgeException _mapPlatformException(PlatformException e) {
    final mappedCode = NativeJournalErrorCode.tryFromNativeCode(e.code) ??
        NativeJournalErrorCode.unknown;

    NativeJournalHealth? health;
    int? pendingCount;
    final details = e.details;
    if (details is Map) {
      health = NativeJournalHealth.tryFromId(details['health']);
      final rawPending = details['pendingCount'];
      if (rawPending is int && rawPending >= 0) {
        pendingCount = rawPending;
      }
    }

    return NativeEventBridgeException(
      errorCode: mappedCode,
      rawCode: e.code,
      message: e.message ?? 'Native background journal error (${e.code})',
      health: health,
      pendingCount: pendingCount,
      cause: e,
    );
  }
}
