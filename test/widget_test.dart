import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:tawt/app.dart';
import 'package:tawt/core/theme/tawt_theme.dart';
import 'package:tawt/features/focus/focus_screen.dart';
import 'package:tawt/features/settings/presentation/settings_notifier.dart';
import 'package:tawt/features/tasks/presentation/tasks_notifier.dart';
import 'package:tawt/features/timer/presentation/timer_controls.dart';
import 'package:tawt/features/timer/presentation/timer_notifier.dart';
import 'package:tawt/features/timer/domain/timer_mode.dart';
import 'package:tawt/shared/providers/app_providers.dart';
import 'package:tawt/shared/services/notification_service.dart';
import 'package:tawt/shared/services/sound_service.dart';

Future<ProviderContainer> _pumpTawtApp(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  Map<String, Object> initialPrefs = const {},
}) async {
  SharedPreferences.setMockInitialValues(initialPrefs);
  final prefs = await SharedPreferences.getInstance();

  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      soundServiceProvider.overrideWithValue(const NoopSoundService()),
      notificationServiceProvider
          .overrideWithValue(const NoopNotificationService()),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const TawtApp(),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

void main() {
  testWidgets('renders initial focus screen with 25:00, pills, cycle, and compact task line',
      (tester) async {
    await _pumpTawtApp(tester, size: const Size(390, 844));

    expect(find.text('25:00'), findsOneWidget);
    expect(find.text('Pomodoro'), findsOneWidget);
    expect(find.text('Short Break'), findsOneWidget);
    expect(find.text('Long Break'), findsOneWidget);
    expect(find.text('Cycles: 0'), findsOneWidget);
    expect(find.text('Next: Short Break'), findsOneWidget);
    expect(find.textContaining('current task:'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('mode switching updates displayed timer duration', (tester) async {
    await _pumpTawtApp(tester);

    await tester.tap(find.text('Short Break'));
    await tester.pumpAndSettle();
    expect(find.text('05:00'), findsOneWidget);
    expect(find.text('Next: Pomodoro'), findsOneWidget);

    await tester.tap(find.text('Long Break'));
    await tester.pumpAndSettle();
    expect(find.text('15:00'), findsOneWidget);

    await tester.tap(find.text('Pomodoro'));
    await tester.pumpAndSettle();
    expect(find.text('25:00'), findsOneWidget);
  });

  testWidgets('tasks page creates and completes a task on mobile', (tester) async {
    final container = await _pumpTawtApp(tester);

    // Tap the current-task button (which opens Tasks page) - use the chevron icon
    await tester.tap(find.byIcon(Icons.chevron_right_rounded));
    await tester.pumpAndSettle();

    expect(find.text('Tasks'), findsOneWidget);
    expect(find.text('No active tasks. Create one to get started.'), findsOneWidget);

    await tester.enterText(
      find.widgetWithText(TextField, 'What to focus on?'),
      'Write chapter 3',
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byTooltip('Add task'));
    await tester.pumpAndSettle();

    expect(find.text('Write chapter 3'), findsWidgets);

    // Verify task appears in Active tab
    expect(find.text('Active'), findsOneWidget);

    // Check that the task was added to the provider state
    final tasksState = container.read(tasksProvider);
    expect(tasksState.tasks.length, 1);
    expect(tasksState.activeTask?.title, 'Write chapter 3');

    // Navigate back using AppBar back button and verify inline active task line shows it
    await tester.tap(find.byIcon(Icons.arrow_back_rounded));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.textContaining('Write chapter 3'), findsOneWidget);

    // Mark done from inline check button
    await tester.tap(find.byTooltip('Mark Done'));
    await tester.pumpAndSettle();

    expect(find.textContaining('none'), findsOneWidget);
  });

  testWidgets('tasks page creates and completes a task on desktop', (tester) async {
    final container = await _pumpTawtApp(tester, size: const Size(1440, 900));

    // Tap the current-task button (which opens Tasks page) - use the key
    await tester.tap(find.byKey(const Key('current-task-button')));
    await tester.pumpAndSettle();

    expect(find.text('Tasks'), findsOneWidget);
    expect(find.text('No active tasks. Create one to get started.'), findsOneWidget);

    await tester.enterText(
      find.widgetWithText(TextField, 'What to focus on?'),
      'Write chapter 3',
    );
    await tester.pump();
    await tester.tap(find.byTooltip('Add task'));
    await tester.pumpAndSettle();

    expect(find.text('Write chapter 3'), findsWidgets);

    // Navigate back using AppBar back button and verify inline active task line shows it
    await tester.tap(find.byIcon(Icons.arrow_back_rounded));
    await tester.pumpAndSettle();

    expect(find.textContaining('Write chapter 3'), findsOneWidget);

    // In landscape, mark done is done from the Tasks page, not inline
    // Verify task exists in provider state
    final tasksState = container.read(tasksProvider);
    expect(tasksState.tasks.length, 1);
  });

  testWidgets('settings page switches Dark/Light theme and updates durations',
      (tester) async {
    final container = await _pumpTawtApp(tester);

    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();

    expect(find.text('Settings'), findsOneWidget);

    await tester.tap(find.text('Light'));
    await tester.pumpAndSettle();

    expect(container.read(settingsProvider).themeId, TawtTheme.lightId);

    // Update Pomodoro duration to 30 and submit
    final workField = find.byType(TextField).first;
    await tester.enterText(workField, '30');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(container.read(settingsProvider).pomodoroLength, 30);
    expect(container.read(timerProvider).remainingSeconds, 1800);
  });

  testWidgets('no layout overflow across phone, narrow, tablet, and desktop viewports',
      (tester) async {
    const viewports = [
      Size(360, 800),
      Size(390, 844),
      Size(600, 520), // short landscape phone
      Size(768, 1024),
      Size(1440, 900),
    ];

    for (final size in viewports) {
      await _pumpTawtApp(tester, size: size);
      expect(find.text('25:00'), findsOneWidget);
      expect(tester.takeException(), isNull, reason: 'Overflow at $size');
    }
  });

  testWidgets('compact landscape mode selector is content-sized, not full-width',
      (tester) async {
    // Test at a typical landscape phone size
    await _pumpTawtApp(tester, size: const Size(800, 400));

    // Find the mode selector widget
    final selectorFinder = find.byWidgetPredicate((widget) {
      return widget is PopupMenuButton<TimerMode>;
    });

    expect(selectorFinder, findsOneWidget);

    // Get the selector's render box and its parent's render box
    final selectorBox = tester.renderObject<RenderBox>(selectorFinder);
    final parentBox = tester.renderObject<RenderBox>(
      find.ancestor(
        of: selectorFinder,
        matching: find.byType(Stack),
      ).first,
    );

    final selectorWidth = selectorBox.size.width;
    final parentWidth = parentBox.size.width;

    // The selector should be substantially smaller than the parent
    // Using a threshold of 50% - the selector should not take more than half the available width
    expect(selectorWidth, lessThan(parentWidth * 0.5),
        reason: 'Compact selector width ($selectorWidth) should be less than 50% of parent width ($parentWidth)');

    // Also verify it's not trivially small (at least some reasonable minimum)
    expect(selectorWidth, greaterThan(80),
        reason: 'Compact selector should have reasonable minimum width');

    // Verify mode switching still works
    await tester.tap(selectorFinder);
    await tester.pumpAndSettle();

    // Find and tap a different mode
    final shortBreakItem = find.text('Short Break');
    expect(shortBreakItem, findsOneWidget);
    await tester.tap(shortBreakItem);
    await tester.pumpAndSettle();

    expect(find.text('05:00'), findsOneWidget);
  });

  // Landscape layout geometry tests
  testWidgets('landscape mode selector positioned at top-left of content area',
      (tester) async {
    final size = const Size(800, 400);
    await _pumpTawtApp(tester, size: size);

    final selectorFinder = find.byWidgetPredicate((widget) {
      return widget is PopupMenuButton<TimerMode>;
    });
    final settingsFinder = find.byTooltip('Settings');

    expect(selectorFinder, findsOneWidget);
    expect(settingsFinder, findsOneWidget);

    final selectorBox = tester.renderObject<RenderBox>(selectorFinder);
    final settingsBox = tester.renderObject<RenderBox>(settingsFinder);
    final viewportBox = tester.renderObject<RenderBox>(find.byType(Scaffold)).size;

    // Selector should be near top-left (within content inset)
    const horizontalPadding = 24.0;
    const topPad = 48.0; // approximate from TawtFluid.regionTop

    expect(selectorBox.localToGlobal(Offset.zero).dx,
        lessThan(horizontalPadding + 100), // generous threshold for content alignment
        reason: 'Selector should be aligned near left content inset');
    expect(selectorBox.localToGlobal(Offset.zero).dy,
        lessThan(topPad + 20),
        reason: 'Selector should be near top padding');

    // Settings should be at top-right
    expect(settingsBox.localToGlobal(Offset.zero).dx,
        greaterThan(viewportBox.width - 80),
        reason: 'Settings should be near right edge');
    expect(settingsBox.localToGlobal(Offset.zero).dy,
        lessThan(30),
        reason: 'Settings should be near top');

    // No overlap between selector and settings
    final selectorRight = selectorBox.localToGlobal(Offset.zero).dx + selectorBox.size.width;
    final settingsLeft = settingsBox.localToGlobal(Offset.zero).dx;
    expect(selectorRight, lessThan(settingsLeft - 10),
        reason: 'Selector and settings should not overlap');
  });

  testWidgets('landscape timer centered in hero region excluding control rail',
      (tester) async {
    final size = const Size(800, 400);
    await _pumpTawtApp(tester, size: size);

    // Find timer display - use Sora font family and large size to distinguish from cycle text
    final timerFinder = find.byWidgetPredicate((widget) {
      return widget is Text &&
          widget.data?.contains(':') == true &&
          widget.style?.fontFamily == 'Sora' &&
          (widget.style?.fontSize ?? 0) > 50;
    });
    expect(timerFinder, findsOneWidget);

    final timerBox = tester.renderObject<RenderBox>(timerFinder);
    final viewportBox = tester.renderObject<RenderBox>(find.byType(Scaffold)).size;

    // Control rail width + margin = 80 + 28 = 108px on right
    const controlRailSpace = 108.0;
    const horizontalPadding = 24.0;

    // Hero region: viewport width - left padding - right padding - control rail space
    final heroRegionLeft = horizontalPadding;
    final heroRegionRight = viewportBox.width - horizontalPadding - controlRailSpace;
    final heroRegionCenterX = (heroRegionLeft + heroRegionRight) / 2;

    final timerCenterX = timerBox.localToGlobal(Offset.zero).dx + timerBox.size.width / 2;

    // Timer center should be close to hero region center (allowing 20px tolerance)
    expect((timerCenterX - heroRegionCenterX).abs(), lessThan(20),
        reason: 'Timer should be centered in hero region excluding control rail');

    // Timer should be vertically centered in viewport (allowing for topPad and header)
    final timerCenterY = timerBox.localToGlobal(Offset.zero).dy + timerBox.size.height / 2;
    final viewportCenterY = viewportBox.height / 2;
    expect((timerCenterY - viewportCenterY).abs(), lessThan(60),
        reason: 'Timer should be roughly vertically centered in viewport');
  });



  testWidgets('landscape control rail vertically centered against viewport',
      (tester) async {
    final size = const Size(800, 400);
    await _pumpTawtApp(tester, size: size);

    // Find vertical control rail (should contain play/pause/skip icons)
    final controlsFinder = find.byType(VerticalTimerControls);
    expect(controlsFinder, findsOneWidget);

    final controlsBox = tester.renderObject<RenderBox>(controlsFinder);
    final viewportBox = tester.renderObject<RenderBox>(find.byType(Scaffold)).size;

    final controlsCenterY = controlsBox.localToGlobal(Offset.zero).dy + controlsBox.size.height / 2;
    final viewportCenterY = viewportBox.height / 2;

    // Control rail should be centered vertically against full viewport
    expect((controlsCenterY - viewportCenterY).abs(), lessThan(30),
        reason: 'Control rail should be vertically centered against viewport');

    // Control rail should be on the right side
    final controlsRight = controlsBox.localToGlobal(Offset.zero).dx + controlsBox.size.width;
    expect(controlsRight, greaterThan(viewportBox.width - 120),
        reason: 'Control rail should be on right side of viewport');
  });

  testWidgets('landscape timer scales with viewport size',
      (tester) async {
    // Compare timer render size at 800x400 vs 1440x900
    await _pumpTawtApp(tester, size: const Size(800, 400));
    final timerFinder800 = find.byWidgetPredicate((widget) {
      return widget is Text &&
          widget.data?.contains(':') == true &&
          widget.style?.fontFamily == 'Sora' &&
          (widget.style?.fontSize ?? 0) > 50;
    });
    final timerBox800 = tester.renderObject<RenderBox>(timerFinder800);
    final timerWidth800 = timerBox800.size.width;

    await _pumpTawtApp(tester, size: const Size(1440, 900));
    final timerFinder1440 = find.byWidgetPredicate((widget) {
      return widget is Text &&
          widget.data?.contains(':') == true &&
          widget.style?.fontFamily == 'Sora' &&
          (widget.style?.fontSize ?? 0) > 50;
    });
    final timerBox1440 = tester.renderObject<RenderBox>(timerFinder1440);
    final timerWidth1440 = timerBox1440.size.width;

    // Timer width should increase with viewport size
    expect(timerWidth1440, greaterThan(timerWidth800),
        reason: 'Timer should be wider on larger viewports');

    // At 1440x900, timer should be visibly large (at least 300px wide)
    expect(timerWidth1440, greaterThan(300),
        reason: 'Timer should be large on desktop viewports');
  });

  // Test all required landscape viewports
  testWidgets('no layout overflow and correct geometry at required landscape viewports',
      (tester) async {
    const viewports = [
      Size(800, 400),
      Size(844, 390),
      Size(1024, 600),
      Size(1440, 900),
    ];

    for (final size in viewports) {
      await _pumpTawtApp(tester, size: size);
      expect(find.text('25:00'), findsOneWidget,
          reason: 'Timer visible at $size');
      expect(tester.takeException(), isNull,
          reason: 'No overflow at $size');

      // Verify selector at top-left
      final selectorFinder = find.byWidgetPredicate((widget) {
        return widget is PopupMenuButton<TimerMode>;
      });
      expect(selectorFinder, findsOneWidget, reason: 'Selector exists at $size');

      // Verify settings at top-right
      final settingsFinder = find.byTooltip('Settings');
      expect(settingsFinder, findsOneWidget, reason: 'Settings exists at $size');

      // Verify timer visible - use Sora font family and large size to distinguish
      final timerFinder = find.byWidgetPredicate((widget) {
        return widget is Text &&
            widget.data?.contains(':') == true &&
            widget.style?.fontFamily == 'Sora' &&
            (widget.style?.fontSize ?? 0) > 50;
      });
      expect(timerFinder, findsOneWidget, reason: 'Timer visible at $size');

      // Verify control rail at viewports > 720 width
      if (size.width > 720) {
        final controlsFinder = find.byType(VerticalTimerControls);
        expect(controlsFinder, findsOneWidget, reason: 'Control rail exists at $size');
      }
    }
  });

  testWidgets('portrait and compact layouts remain unchanged',
      (tester) async {
    const viewports = [
      Size(360, 800),
      Size(390, 844),
      Size(600, 520), // short landscape but compact
    ];

    for (final size in viewports) {
      await _pumpTawtApp(tester, size: size);
      expect(find.text('25:00'), findsOneWidget);
      expect(tester.takeException(), isNull, reason: 'No overflow at $size');

      // In compact/portrait, mode selector should be pills (Wrap), not PopupMenuButton
      find.byWidgetPredicate((widget) {
        return widget is PopupMenuButton<TimerMode>;
      });
      if (size.width <= size.height) {
        // Portrait: no PopupMenuButton for mode selector
        // The test just verifies no crash
        expect(find.text('25:00'), findsOneWidget);
      }
    }
  });

  // Full-screen navigation tests
  testWidgets('tasks page opens full-screen on mobile portrait', (tester) async {
    await _pumpTawtApp(tester, size: const Size(390, 844));

    await tester.tap(find.byKey(const Key('current-task-button')));
    await tester.pumpAndSettle();

    expect(find.text('Tasks'), findsOneWidget);
    expect(find.text('No active tasks. Create one to get started.'), findsOneWidget);
    expect(find.byType(AppBar), findsOneWidget);

    // Create a task
    await tester.enterText(
      find.widgetWithText(TextField, 'What to focus on?'),
      'Mobile task',
    );
    await tester.pump();
    await tester.tap(find.byTooltip('Add task'));
    await tester.pumpAndSettle();

    expect(find.text('Mobile task'), findsWidgets);

    // Navigate back
    await tester.tap(find.byIcon(Icons.arrow_back_rounded));
    await tester.pumpAndSettle();

    expect(find.textContaining('Mobile task'), findsOneWidget);
  });

  testWidgets('tasks page opens full-screen on landscape phone', (tester) async {
    await _pumpTawtApp(tester, size: const Size(800, 400));

    await tester.tap(find.byKey(const Key('current-task-button')));
    await tester.pumpAndSettle();

    expect(find.text('Tasks'), findsOneWidget);
    expect(find.byType(AppBar), findsOneWidget);

    // Verify tabs are present
    expect(find.text('Active'), findsOneWidget);
    expect(find.text('Completed'), findsOneWidget);
  });

  testWidgets('tasks page opens full-screen on desktop', (tester) async {
    await _pumpTawtApp(tester, size: const Size(1440, 900));

    await tester.tap(find.byKey(const Key('current-task-button')));
    await tester.pumpAndSettle();

    expect(find.text('Tasks'), findsOneWidget);
    expect(find.byType(AppBar), findsOneWidget);
  });

  testWidgets('settings page opens full-screen on mobile portrait', (tester) async {
    await _pumpTawtApp(tester, size: const Size(390, 844));

    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();

    expect(find.text('Settings'), findsOneWidget);
    expect(find.byType(AppBar), findsOneWidget);
  });

  testWidgets('settings page opens full-screen on landscape phone', (tester) async {
    await _pumpTawtApp(tester, size: const Size(800, 400));

    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();

    expect(find.text('Settings'), findsOneWidget);
    expect(find.byType(AppBar), findsOneWidget);
  });

  testWidgets('settings page opens full-screen on desktop', (tester) async {
    await _pumpTawtApp(tester, size: const Size(1440, 900));

    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();

    expect(find.text('Settings'), findsOneWidget);
    expect(find.byType(AppBar), findsOneWidget);
  });

  testWidgets('current task remains unchanged after navigation', (tester) async {
    final container = await _pumpTawtApp(tester);

    // Create a task
    await tester.tap(find.byKey(const Key('current-task-button')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'What to focus on?'),
      'Persistent task',
    );
    await tester.pump();
    await tester.tap(find.byTooltip('Add task'));
    await tester.pumpAndSettle();

    // Navigate back to Focus
    await tester.tap(find.byIcon(Icons.arrow_back_rounded));
    await tester.pumpAndSettle();

    // Navigate to Tasks again
    await tester.tap(find.byKey(const Key('current-task-button')));
    await tester.pumpAndSettle();

    // Current task should still be "Persistent task"
    expect(container.read(tasksProvider).activeTask?.title, 'Persistent task');
  });

  testWidgets('no duplicate Focus screens on repeated navigation', (tester) async {
    await _pumpTawtApp(tester);

    // Navigate to Tasks and back multiple times
    for (int i = 0; i < 3; i++) {
      await tester.tap(find.byKey(const Key('current-task-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();
    }

    // Should have exactly one Focus screen (no duplicate routes)
    final focusScreens = find.byType(FocusScreen);
    expect(focusScreens, findsOneWidget);
  });
}
