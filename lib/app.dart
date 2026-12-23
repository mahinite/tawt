import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/theme/tawt_theme.dart';
import 'features/focus/focus_screen.dart';
import 'features/settings/presentation/settings_notifier.dart';
import 'features/tasks/presentation/tasks_notifier.dart';
import 'features/timer/presentation/timer_notifier.dart';
import 'shared/providers/app_providers.dart';

class TawtApp extends ConsumerStatefulWidget {
  const TawtApp({super.key});

  @override
  ConsumerState<TawtApp> createState() => _TawtAppState();
}

class _TawtAppState extends ConsumerState<TawtApp> {
  final GlobalKey<ScaffoldMessengerState> _scaffoldMessengerKey =
      GlobalKey<ScaffoldMessengerState>();
  late final AppLifecycleListener _lifecycleListener;
  int _handledUndoRevision = 0;

  @override
  void initState() {
    super.initState();
    _lifecycleListener = AppLifecycleListener(
      onResume: () {
        ref.read(timerProvider.notifier).reconcileWithClock();
        unawaited(
          ref.read(appStateCoordinatorProvider).reconcileNativeEvents(
                getSettings: () => ref.read(settingsProvider),
              ),
        );
      },
      onShow: () {
        ref.read(timerProvider.notifier).reconcileWithClock();
        unawaited(
          ref.read(appStateCoordinatorProvider).reconcileNativeEvents(
                getSettings: () => ref.read(settingsProvider),
              ),
        );
      },
    );
  }

  @override
  void dispose() {
    _lifecycleListener.dispose();
    super.dispose();
  }

  void _showUndoSnackBar(TasksNotifier notifier, int revision) {
    final messenger = _scaffoldMessengerKey.currentState;
    if (messenger == null) return;

    _handledUndoRevision = revision;
    messenger.clearSnackBars();

    final controller = messenger.showSnackBar(
      SnackBar(
        content: const Text(
          'Task deleted',
          style: TextStyle(fontFamily: 'Geist'),
        ),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () {
            notifier.undoDeletion(revision);
            if (_handledUndoRevision == revision) {
              _scaffoldMessengerKey.currentState?.hideCurrentSnackBar(
                reason: SnackBarClosedReason.action,
              );
            }
          },
        ),
        duration: const Duration(seconds: 5),
        persist: false,
      ),
    );

    controller.closed.then((_) {
      if (mounted && _handledUndoRevision == revision) {
        ref.read(tasksProvider.notifier).clearUndoRecord(revision);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final themeId = ref.watch(settingsProvider.select((s) => s.themeId));
    final isDark = themeId != TawtTheme.lightId;

    ref.listen<TasksState>(tasksProvider, (prev, next) {
      if (prev == null) return;
      final notifier = ref.read(tasksProvider.notifier);
      if (notifier.hasUndoRecord) {
        final revision = notifier.undoRevision;
        if (revision != _handledUndoRevision) {
          _showUndoSnackBar(notifier, revision);
        }
      }
    });

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: isDark
          ? SystemUiOverlayStyle.light.copyWith(
              statusBarColor: Colors.transparent,
              statusBarIconBrightness: Brightness.light,
              systemNavigationBarColor: Colors.transparent,
              systemNavigationBarIconBrightness: Brightness.light,
              systemNavigationBarContrastEnforced: false,
            )
          : SystemUiOverlayStyle.dark.copyWith(
              statusBarColor: Colors.transparent,
              statusBarIconBrightness: Brightness.dark,
              systemNavigationBarColor: Colors.transparent,
              systemNavigationBarIconBrightness: Brightness.dark,
              systemNavigationBarContrastEnforced: false,
            ),
      child: MaterialApp(
        title: 'TAWT',
        debugShowCheckedModeBanner: false,
        scaffoldMessengerKey: _scaffoldMessengerKey,
        theme: TawtTheme.light(),
        darkTheme: TawtTheme.dark(),
        themeMode: TawtTheme.themeModeFromId(themeId),
        home: const FocusScreen(),
      ),
    );
  }
}
