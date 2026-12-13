import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/theme/tawt_theme.dart';
import 'features/focus/focus_screen.dart';
import 'features/settings/presentation/settings_notifier.dart';
import 'features/timer/presentation/timer_notifier.dart';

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
  }

  @override
  void dispose() {
    _lifecycleListener.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final themeId = ref.watch(settingsProvider.select((s) => s.themeId));
    final isDark = themeId != TawtTheme.lightId;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: isDark
          ? SystemUiOverlayStyle.light.copyWith(
              statusBarColor: Colors.transparent,
              systemNavigationBarColor: const Color(0xFF000000),
            )
          : SystemUiOverlayStyle.dark.copyWith(
              statusBarColor: Colors.transparent,
              systemNavigationBarColor: const Color(0xFFFFFFFF),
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
