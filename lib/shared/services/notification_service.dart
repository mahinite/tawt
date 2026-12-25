import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import '../../features/timer/domain/timer_mode.dart';

typedef LegacyNotificationCancelBridge = Future<bool> Function();
typedef ZonedScheduleAction = Future<void> Function({
  required int id,
  required String title,
  required String body,
  required tz.TZDateTime scheduledDate,
  required NotificationDetails notificationDetails,
  required AndroidScheduleMode androidScheduleMode,
});

abstract interface class NotificationService {
  Future<void> init();
  Future<void> requestPermissionsIfNeeded();
  Future<void> scheduleSessionEnd({
    required int endTimestampMs,
    required TimerMode completedMode,
  });
  Future<void> cancelScheduled();
}

class NoopNotificationService implements NotificationService {
  const NoopNotificationService();

  @override
  Future<void> init() async {}

  @override
  Future<void> requestPermissionsIfNeeded() async {}

  @override
  Future<void> scheduleSessionEnd({
    required int endTimestampMs,
    required TimerMode completedMode,
  }) async {}

  @override
  Future<void> cancelScheduled() async {}
}

class LocalNotificationService implements NotificationService {
  LocalNotificationService({
    Future<void> Function()? initAction,
    Future<void> Function()? requestPermissionAction,
    ZonedScheduleAction? zonedScheduleAction,
    Future<void> Function(int id)? pluginCancelAction,
    LegacyNotificationCancelBridge? nativeCancelBridge,
    bool? isWebOverride,
    DateTime Function()? nowUtc,
  })  : _initHook = initAction,
        _permissionHook = requestPermissionAction,
        _scheduleHook = zonedScheduleAction,
        _cancelHook = pluginCancelAction,
        _nativeCancelHook = nativeCancelBridge,
        _isWeb = isWebOverride ?? kIsWeb,
        _nowUtc = nowUtc ?? _defaultNowUtc;

  static const int timerNotificationId = 1001;
  static const String backgroundControlChannelName =
      'dev.tawt.tawt/background_control/v1';
  static const String methodCancelLegacyNotification1001 =
      'cancelLegacyNotification1001';

  static const String _channelId = 'tawt_timer_completion';
  static const String _channelName = 'Timer Completion';
  static const String _channelDescription =
      'Alerts when a focus or break session finishes';
  static const MethodChannel _controlChannel =
      MethodChannel(backgroundControlChannelName);

  static DateTime _defaultNowUtc() => tz.TZDateTime.now(tz.UTC);

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  final Future<void> Function()? _initHook;
  final Future<void> Function()? _permissionHook;
  final ZonedScheduleAction? _scheduleHook;
  final Future<void> Function(int id)? _cancelHook;
  final LegacyNotificationCancelBridge? _nativeCancelHook;
  final bool _isWeb;
  final DateTime Function() _nowUtc;

  bool _initialized = false;
  bool _permissionRequested = false;
  Future<void>? _initFuture;
  Future<void> _opChain = Future<void>.value();
  int _scheduleGeneration = 0;

  @override
  Future<void> init() {
    if (_isWeb || _initialized) {
      return Future<void>.value();
    }
    final inFlight = _initFuture;
    if (inFlight != null) {
      return inFlight;
    }
    final future = _runInit();
    _initFuture = future;
    return future;
  }

  Future<void> _runInit() async {
    try {
      final hook = _initHook;
      if (hook != null) {
        await hook();
      } else {
        tz_data.initializeTimeZones();
        const androidSettings =
            AndroidInitializationSettings('@mipmap/ic_launcher');
        const windowsSettings = WindowsInitializationSettings(
          appName: 'Tawt',
          appUserModelId: 'dev.tawt.tawt',
          guid: 'f2a4c7d0-8e1b-4c6a-9a3e-7c5d2e1b0a94',
        );
        const initSettings = InitializationSettings(
          android: androidSettings,
          windows: windowsSettings,
        );
        await _plugin.initialize(settings: initSettings);
      }
      _initialized = true;
    } catch (_) {
      _initialized = false;
      // Safe fallback in test or unsupported environments; clearing _initFuture
      // in finally allows subsequent attempts to retry.
    } finally {
      _initFuture = null;
    }
  }

  @override
  Future<void> requestPermissionsIfNeeded() async {
    if (_permissionRequested || _isWeb) return;
    if (!_initialized) {
      await init();
    }
    if (!_initialized || _permissionRequested) return;
    _permissionRequested = true;
    try {
      final hook = _permissionHook;
      if (hook != null) {
        await hook();
      } else if (defaultTargetPlatform == TargetPlatform.android) {
        final androidPlugin = _plugin.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
        await androidPlugin?.requestNotificationsPermission();
      }
    } catch (_) {
      // Degrade gracefully when permission cannot be requested.
    }
  }

  @override
  Future<void> scheduleSessionEnd({
    required int endTimestampMs,
    required TimerMode completedMode,
  }) {
    if (_isWeb) return Future<void>.value();
    final generation = ++_scheduleGeneration;
    return _enqueue(() async {
      if (generation != _scheduleGeneration) return;
      if (!_initialized) {
        await init();
      }
      if (generation != _scheduleGeneration || !_initialized) return;

      final scheduled =
          tz.TZDateTime.fromMillisecondsSinceEpoch(tz.UTC, endTimestampMs);
      final now = tz.TZDateTime.fromMillisecondsSinceEpoch(
        tz.UTC,
        _nowUtc().millisecondsSinceEpoch,
      );
      if (!scheduled.isAfter(now)) return;

      final (title, body) = switch (completedMode) {
        TimerMode.pomodoro => (
            'Focus session complete',
            'Time for a break.',
          ),
        TimerMode.shortBreak => (
            'Short break complete',
            'Ready for the next focus session.',
          ),
        TimerMode.longBreak => (
            'Long break complete',
            'Ready for a fresh cycle.',
          ),
      };

      const details = NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          _channelName,
          channelDescription: _channelDescription,
          importance: Importance.high,
          priority: Priority.high,
        ),
      );

      if (generation != _scheduleGeneration) return;

      var platformCallAttempted = false;
      try {
        platformCallAttempted = true;
        await _zonedSchedule(
          id: timerNotificationId,
          title: title,
          body: body,
          scheduledDate: scheduled,
          notificationDetails: details,
          androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
        );
      } on PlatformException {
        if (generation != _scheduleGeneration) {
          await _cancelLocked();
          return;
        }
        // Android 14+ without exact alarm permission: fall back to inexact.
        try {
          platformCallAttempted = true;
          await _zonedSchedule(
            id: timerNotificationId,
            title: title,
            body: body,
            scheduledDate: scheduled,
            notificationDetails: details,
            androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          );
        } catch (_) {}
      } catch (_) {}

      if (platformCallAttempted && generation != _scheduleGeneration) {
        await _cancelLocked();
      }
    });
  }

  @override
  Future<void> cancelScheduled() {
    if (_isWeb) return Future<void>.value();
    ++_scheduleGeneration;
    return _enqueue(_cancelLocked);
  }

  Future<T> _enqueue<T>(Future<T> Function() operation) {
    final completer = Completer<T>();
    _opChain = _opChain.then((_) async {
      try {
        completer.complete(await operation());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<void> _zonedSchedule({
    required int id,
    required String title,
    required String body,
    required tz.TZDateTime scheduledDate,
    required NotificationDetails notificationDetails,
    required AndroidScheduleMode androidScheduleMode,
  }) {
    final hook = _scheduleHook;
    if (hook != null) {
      return hook(
        id: id,
        title: title,
        body: body,
        scheduledDate: scheduledDate,
        notificationDetails: notificationDetails,
        androidScheduleMode: androidScheduleMode,
      );
    }
    return _plugin.zonedSchedule(
      id: id,
      title: title,
      body: body,
      scheduledDate: scheduledDate,
      notificationDetails: notificationDetails,
      androidScheduleMode: androidScheduleMode,
    );
  }

  Future<void> _cancelLocked() async {
    if (_initialized) {
      try {
        final cancelHook = _cancelHook;
        if (cancelHook != null) {
          await cancelHook(timerNotificationId);
        } else {
          await _plugin.cancel(id: timerNotificationId);
        }
      } catch (_) {}
    }
    await _cancelNative();
  }

  Future<bool> _cancelNative() async {
    final bridge = _nativeCancelHook;
    if (bridge != null) {
      try {
        return await bridge();
      } catch (_) {
        return false;
      }
    }
    if (defaultTargetPlatform != TargetPlatform.android) {
      return true;
    }
    try {
      final raw = await _controlChannel
          .invokeMethod<Object?>(methodCancelLegacyNotification1001);
      if (raw is Map) {
        return raw['ok'] != false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }
}
