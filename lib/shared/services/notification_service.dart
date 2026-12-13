import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import '../../features/timer/domain/timer_mode.dart';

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
  LocalNotificationService();

  static const int _timerNotificationId = 1001;
  static const String _channelId = 'tawt_timer_completion';
  static const String _channelName = 'Timer Completion';
  static const String _channelDescription =
      'Alerts when a focus or break session finishes';

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  bool _initialized = false;
  bool _permissionRequested = false;

  @override
  Future<void> init() async {
    if (_initialized || kIsWeb) return;
    try {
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
      _initialized = true;
    } catch (_) {
      // Safe fallback in test or unsupported environments
    }
  }

  @override
  Future<void> requestPermissionsIfNeeded() async {
    if (_permissionRequested || kIsWeb) return;
    _permissionRequested = true;
    if (!_initialized) {
      await init();
    }
    try {
      if (defaultTargetPlatform == TargetPlatform.android) {
        final androidPlugin = _plugin.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
        await androidPlugin?.requestNotificationsPermission();
      }
    } catch (_) {
      // Degrade gracefully when permission cannot be requested
    }
  }

  @override
  Future<void> scheduleSessionEnd({
    required int endTimestampMs,
    required TimerMode completedMode,
  }) async {
    if (kIsWeb) return;
    if (!_initialized) {
      await init();
    }
    if (!_initialized) return;

    final scheduled =
        tz.TZDateTime.fromMillisecondsSinceEpoch(tz.UTC, endTimestampMs);
    if (!scheduled.isAfter(tz.TZDateTime.now(tz.UTC))) return;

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

    try {
      await _plugin.zonedSchedule(
        id: _timerNotificationId,
        title: title,
        body: body,
        scheduledDate: scheduled,
        notificationDetails: details,
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      );
    } on PlatformException {
      // Android 14+ without exact alarm permission: fall back to inexact
      try {
        await _plugin.zonedSchedule(
          id: _timerNotificationId,
          title: title,
          body: body,
          scheduledDate: scheduled,
          notificationDetails: details,
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        );
      } catch (_) {}
    } catch (_) {}
  }

  @override
  Future<void> cancelScheduled() async {
    if (!_initialized || kIsWeb) return;
    try {
      await _plugin.cancel(id: _timerNotificationId);
    } catch (_) {}
  }
}
