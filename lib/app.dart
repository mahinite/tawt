import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/theme/tawt_theme.dart';
import 'features/focus/focus_screen.dart';
import 'features/settings/presentation/settings_notifier.dart';
import 'features/timer/presentation/timer_notifier.dart';

const MethodChannel _systemUiChannel = MethodChannel('dev.tawt.tawt/system_ui');

class TawtApp extends ConsumerStatefulWidget {
  const TawtApp({super.key});

  @override
  ConsumerState<TawtApp> createState() => _TawtAppState();
}

class _TawtAppState extends ConsumerState<TawtApp> {
  late final AppLifecycleListener _lifecycleListener;

  @override
  void initState() {
    super.initState();
    _lifecycleListener = AppLifecycleListener(
      onResume: () {
        ref.read(timerProvider.notifier).reconcileWithClock();
      },
      onShow: () {
        ref.read(timerProvider.notifier).reconcileWithClock();
      },
    );
    _updateSystemBars(ref.read(settingsProvider).themeId);
  }

  @override
  void dispose() {
    _lifecycleListener.dispose();
    super.dispose();
  }

  Future<void> _updateSystemBars(String themeId) async {
    final isDark = themeId != TawtTheme.lightId;
    try {
      await _systemUiChannel.invokeMethod('setSystemBarsLight', {'isLight': !isDark});
    } on PlatformException catch (_) {
      // Ignore if channel not available (e.g., on non-Android platforms)
    }
  }

  @override
  Widget build(BuildContext context) {
    final themeId = ref.watch(settingsProvider.select((s) => s.themeId));
    final isDark = themeId != TawtTheme.lightId;

    ref.listen<String>(settingsProvider.select((s) => s.themeId), (prev, next) {
      if (prev != next) {
        _updateSystemBars(next);
      }
    });

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: isDark
          ? SystemUiOverlayStyle.light.copyWith(
              statusBarColor: Colors.transparent,
              statusBarIconBrightness: Brightness.light,
              systemNavigationBarColor: Colors.transparent,
              systemNavigationBarIconBrightness: Brightness.light,
            )
          : SystemUiOverlayStyle.dark.copyWith(
              statusBarColor: Colors.transparent,
              statusBarIconBrightness: Brightness.dark,
              systemNavigationBarColor: Colors.transparent,
              systemNavigationBarIconBrightness: Brightness.dark,
            ),
      child: MaterialApp(
        title: 'TAWT',
        debugShowCheckedModeBanner: false,
        theme: TawtTheme.light(),
        darkTheme: TawtTheme.dark(),
        themeMode: TawtTheme.themeModeFromId(themeId),
        home: const FocusScreen(),
      ),
    );
  }
}
