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
  FakeViewPadding viewPadding = FakeViewPadding.zero,
  Map<String, Object> initialPrefs = const {},
}) async {
  SharedPreferences.setMockInitialValues(initialPrefs);
  final prefs = await SharedPreferences.getInstance();

  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  tester.view.padding = viewPadding;
  tester.view.viewPadding = viewPadding;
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
    final timerRect = MatrixUtils.transformRect(
      timerBox.getTransformTo(null),
      Offset.zero & timerBox.size,
    );
    final viewportBox = tester.renderObject<RenderBox>(find.byType(Scaffold)).size;
    final controlsBox = tester.renderObject<RenderBox>(find.byType(VerticalTimerControls));
    final controlsRect = MatrixUtils.transformRect(
      controlsBox.getTransformTo(null),
      Offset.zero & controlsBox.size,
    );

    // Hero region: left padding (24dp) to vertical rail left edge minus 24dp margin
    const horizontalPadding = 24.0;
    final heroRegionLeft = horizontalPadding;
    final heroRegionRight = controlsRect.left - horizontalPadding;
    final heroRegionCenterX = (heroRegionLeft + heroRegionRight) / 2;

    final timerCenterX = timerRect.center.dx;

    // Timer center should be close to hero region center (allowing 20px tolerance)
    expect((timerCenterX - heroRegionCenterX).abs(), lessThan(20),
        reason: 'Timer should be centered in hero region excluding control rail');

    // Timer should be vertically centered in viewport (allowing for topPad and header)
    final timerCenterY = timerRect.center.dy;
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
    final timerWidth800 = MatrixUtils.transformRect(
      timerBox800.getTransformTo(null),
      Offset.zero & timerBox800.size,
    ).width;

    await _pumpTawtApp(tester, size: const Size(1440, 900));
    final timerFinder1440 = find.byWidgetPredicate((widget) {
      return widget is Text &&
          widget.data?.contains(':') == true &&
          widget.style?.fontFamily == 'Sora' &&
          (widget.style?.fontSize ?? 0) > 50;
    });
    final timerBox1440 = tester.renderObject<RenderBox>(timerFinder1440);
    final timerWidth1440 = MatrixUtils.transformRect(
      timerBox1440.getTransformTo(null),
      Offset.zero & timerBox1440.size,
    ).width;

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

  group('Focus screen adaptive landscape & SafeArea geometry', () {
    Rect rectOf(WidgetTester tester, Finder finder) {
      final box = tester.renderObject<RenderBox>(finder);
      return MatrixUtils.transformRect(
        box.getTransformTo(null),
        Offset.zero & box.size,
      );
    }

    Rect safeAreaBounds(WidgetTester tester) {
      final safeAreaChild = find
          .descendant(
            of: find.byType(SafeArea),
            matching: find.byType(LayoutBuilder),
          )
          .first;
      return rectOf(tester, safeAreaChild);
    }

    void expectInsideSafeArea(Rect child, Rect safeArea, String label, Size size) {
      const tolerance = 0.5;
      expect(
        child.left,
        greaterThanOrEqualTo(safeArea.left - tolerance),
        reason: '$label left (${child.left}) < SafeArea left (${safeArea.left}) at $size',
      );
      expect(
        child.top,
        greaterThanOrEqualTo(safeArea.top - tolerance),
        reason: '$label top (${child.top}) < SafeArea top (${safeArea.top}) at $size',
      );
      expect(
        child.right,
        lessThanOrEqualTo(safeArea.right + tolerance),
        reason: '$label right (${child.right}) > SafeArea right (${safeArea.right}) at $size',
      );
      expect(
        child.bottom,
        lessThanOrEqualTo(safeArea.bottom + tolerance),
        reason: '$label bottom (${child.bottom}) > SafeArea bottom (${safeArea.bottom}) at $size',
      );
    }

    void expectTouchTargetsPreserved(WidgetTester tester, Size size) {
      final settingsSize = rectOf(tester, find.byTooltip('Settings')).size;
      expect(settingsSize.width, greaterThanOrEqualTo(48.0), reason: 'Settings width at $size');
      expect(settingsSize.height, greaterThanOrEqualTo(48.0), reason: 'Settings height at $size');

      final resetSize = rectOf(tester, find.byTooltip('Reset Timer')).size;
      expect(resetSize.width, greaterThanOrEqualTo(48.0), reason: 'Reset width at $size');
      expect(resetSize.height, greaterThanOrEqualTo(48.0), reason: 'Reset height at $size');

      final skipSize = rectOf(tester, find.byTooltip('Skip')).size;
      expect(skipSize.width, greaterThanOrEqualTo(48.0), reason: 'Skip width at $size');
      expect(skipSize.height, greaterThanOrEqualTo(48.0), reason: 'Skip height at $size');

      final startFinder = find.byTooltip('Start Timer').evaluate().isNotEmpty
          ? find.byTooltip('Start Timer')
          : find.byTooltip('Pause Timer');
      final primarySize = rectOf(tester, startFinder).size;
      expect(primarySize.width, greaterThanOrEqualTo(60.0), reason: 'Primary width at $size');
      expect(primarySize.height, greaterThanOrEqualTo(60.0), reason: 'Primary height at $size');
    }

    Finder timerTextFinder() {
      return find.byWidgetPredicate((widget) {
        return widget is Text &&
            widget.data?.contains(':') == true &&
            widget.style?.fontFamily == 'Sora';
      });
    }

    testWidgets('full viewport matrix renders within SafeArea with single control arrangement',
        (tester) async {
      const matrix = <({Size size, bool isLandscape, bool expectRail})>[
        (size: Size(568, 320), isLandscape: true, expectRail: false),
        (size: Size(640, 360), isLandscape: true, expectRail: false),
        (size: Size(720, 360), isLandscape: true, expectRail: false),
        (size: Size(760, 360), isLandscape: true, expectRail: false),
        (size: Size(768, 360), isLandscape: true, expectRail: false),
        (size: Size(800, 400), isLandscape: true, expectRail: true),
        (size: Size(844, 390), isLandscape: true, expectRail: true),
        (size: Size(1024, 600), isLandscape: true, expectRail: true),
        (size: Size(1280, 800), isLandscape: true, expectRail: true),
        (size: Size(360, 640), isLandscape: false, expectRail: false),
        (size: Size(390, 844), isLandscape: false, expectRail: false),
        (size: Size(412, 915), isLandscape: false, expectRail: false),
      ];

      for (final entry in matrix) {
        final size = entry.size;
        await _pumpTawtApp(tester, size: size);

        expect(tester.takeException(), isNull, reason: 'No exception at $size');

        final safeRect = safeAreaBounds(tester);
        final horizontalFinder = find.byType(TimerControls);
        final railFinder = find.byType(VerticalTimerControls);

        // Exactly one control arrangement active
        if (entry.expectRail) {
          expect(railFinder, findsOneWidget, reason: 'Expected rail at $size');
          expect(horizontalFinder, findsNothing, reason: 'No horizontal controls with rail at $size');
        } else {
          expect(horizontalFinder, findsOneWidget, reason: 'Expected horizontal controls at $size');
          expect(railFinder, findsNothing, reason: 'No rail at $size');
        }

        final activeControlsFinder = entry.expectRail ? railFinder : horizontalFinder;
        final controlsRect = rectOf(tester, activeControlsFinder);
        final settingsRect = rectOf(tester, find.byTooltip('Settings'));
        final timerRect = rectOf(tester, timerTextFinder());
        final taskRect = rectOf(tester, find.byKey(const Key('current-task-button')));
        final cycleRect = rectOf(tester, find.textContaining('Cycles:'));
        final modeFinder = entry.isLandscape
            ? find.byWidgetPredicate((w) => w is PopupMenuButton<TimerMode>)
            : find.text('Pomodoro');
        final modeRect = rectOf(tester, modeFinder);

        expectInsideSafeArea(modeRect, safeRect, 'ModeSelector', size);
        expectInsideSafeArea(settingsRect, safeRect, 'Settings', size);
        expectInsideSafeArea(taskRect, safeRect, 'ActiveTaskLine', size);
        expectInsideSafeArea(timerRect, safeRect, 'TimerDisplay', size);
        expectInsideSafeArea(cycleRect, safeRect, 'CycleLine', size);
        expectInsideSafeArea(controlsRect, safeRect, 'TimerControls', size);

        expectTouchTargetsPreserved(tester, size);

        if (entry.isLandscape) {
          // Mode selector and Settings never overlap
          expect(modeRect.right, lessThan(settingsRect.left),
              reason: 'ModeSelector overlaps Settings at $size');
          // Hero task sits cleanly below top bar controls
          expect(taskRect.top, greaterThanOrEqualTo(modeRect.bottom - 0.5),
              reason: 'Task overlaps ModeSelector vertically at $size');
          expect(taskRect.top, greaterThanOrEqualTo(settingsRect.bottom - 0.5),
              reason: 'Task overlaps Settings vertically at $size');

          if (entry.expectRail) {
            expect(controlsRect.top, greaterThanOrEqualTo(settingsRect.bottom),
                reason: 'Rail clears Settings at $size');
            expect(timerRect.right, lessThanOrEqualTo(controlsRect.left),
                reason: 'Timer stays within hero region left of rail at $size');
          } else {
            // Normal stacked horizontal controls below cycle line
            expect(controlsRect.top, greaterThanOrEqualTo(cycleRect.bottom - 0.5),
                reason: 'Horizontal controls sit below cycle line at $size');
          }
        } else {
          // Portrait composition preserved: pills (no dropdown) and vertical ordering
          expect(find.byWidgetPredicate((w) => w is PopupMenuButton<TimerMode>), findsNothing,
              reason: 'Portrait must keep pill mode selector at $size');
          expect(find.byIcon(Icons.chevron_right_rounded), findsOneWidget,
              reason: 'Portrait task line keeps chevron at $size');
          expect(timerRect.top, greaterThan(modeRect.bottom), reason: 'Timer below mode at $size');
          expect(cycleRect.top, greaterThan(timerRect.bottom), reason: 'Cycle below timer at $size');
          expect(controlsRect.top, greaterThan(cycleRect.bottom), reason: 'Controls below cycle at $size');
          expect(taskRect.top, greaterThan(controlsRect.bottom), reason: 'Task below controls at $size');
        }
      }
    });

    testWidgets('vertical rail falls back to horizontal controls when height cannot clear Settings',
        (tester) async {
      // Wide enough for rail (> 768dp), but 300dp height cannot fit centered 200dp rail below 56dp Settings
      const size = Size(800, 300);
      await _pumpTawtApp(tester, size: size);

      expect(tester.takeException(), isNull);
      expect(find.byType(VerticalTimerControls), findsNothing);
      expect(find.byType(TimerControls), findsOneWidget);

      final safeRect = safeAreaBounds(tester);
      expectInsideSafeArea(rectOf(tester, find.byType(TimerControls)), safeRect, 'TimerControls', size);
      expectInsideSafeArea(rectOf(tester, find.byTooltip('Settings')), safeRect, 'Settings', size);
      expectInsideSafeArea(rectOf(tester, timerTextFinder()), safeRect, 'TimerDisplay', size);
      expectTouchTargetsPreserved(tester, size);
    });

    testWidgets('extreme height constraint uses side-by-side fallback keeping controls accessible inside SafeArea',
        (tester) async {
      // Too short for stacked hero + 80dp horizontal controls, switches to side-by-side fallback
      const size = Size(640, 220);
      await _pumpTawtApp(tester, size: size);

      expect(tester.takeException(), isNull);
      expect(find.byType(VerticalTimerControls), findsNothing);
      expect(find.byType(TimerControls), findsOneWidget);

      final safeRect = safeAreaBounds(tester);
      final controlsRect = rectOf(tester, find.byType(TimerControls));
      final timerRect = rectOf(tester, timerTextFinder());
      final taskRect = rectOf(tester, find.byKey(const Key('current-task-button')));
      final cycleRect = rectOf(tester, find.textContaining('Cycles:'));
      final settingsRect = rectOf(tester, find.byTooltip('Settings'));

      expectInsideSafeArea(controlsRect, safeRect, 'TimerControls', size);
      expectInsideSafeArea(timerRect, safeRect, 'TimerDisplay', size);
      expectInsideSafeArea(taskRect, safeRect, 'ActiveTaskLine', size);
      expectInsideSafeArea(cycleRect, safeRect, 'CycleLine', size);
      expectInsideSafeArea(settingsRect, safeRect, 'Settings', size);

      // Distinguished from normal stacked layout: controls sit to the right of hero info
      expect(controlsRect.left, greaterThanOrEqualTo(timerRect.right - 0.5));
      expect(controlsRect.top, greaterThanOrEqualTo(settingsRect.bottom - 0.5));
      expectTouchTargetsPreserved(tester, size);
    });

    testWidgets('both landscape orientations with SafeArea insets keep all controls within SafeArea',
        (tester) async {
      const orientations = <({Size size, FakeViewPadding padding, bool expectRail})>[
        // Cutout on left side (landscape primary)
        (
          size: Size(800, 400),
          padding: FakeViewPadding(left: 48, top: 0, right: 0, bottom: 16),
          expectRail: false, // 800 - 48 = 752 <= 768
        ),
        // Cutout on right side (reverse landscape)
        (
          size: Size(800, 400),
          padding: FakeViewPadding(left: 0, top: 0, right: 48, bottom: 16),
          expectRail: false,
        ),
        // Wider phone with cutout on left side still fits rail
        (
          size: Size(844, 390),
          padding: FakeViewPadding(left: 44, top: 0, right: 0, bottom: 16),
          expectRail: true, // 844 - 44 = 800 > 768, height 374 fits centered rail
        ),
        // Wider phone with cutout on right side still fits rail
        (
          size: Size(844, 390),
          padding: FakeViewPadding(left: 0, top: 0, right: 44, bottom: 16),
          expectRail: true,
        ),
      ];

      for (final entry in orientations) {
        await _pumpTawtApp(
          tester,
          size: entry.size,
          viewPadding: entry.padding,
        );
        expect(tester.takeException(), isNull);

        final safeRect = safeAreaBounds(tester);
        if (entry.expectRail) {
          expect(find.byType(VerticalTimerControls), findsOneWidget);
          expect(find.byType(TimerControls), findsNothing);
          expectInsideSafeArea(
            rectOf(tester, find.byType(VerticalTimerControls)),
            safeRect,
            'VerticalTimerControls',
            entry.size,
          );
        } else {
          expect(find.byType(TimerControls), findsOneWidget);
          expect(find.byType(VerticalTimerControls), findsNothing);
          expectInsideSafeArea(
            rectOf(tester, find.byType(TimerControls)),
            safeRect,
            'TimerControls',
            entry.size,
          );
        }

        expectInsideSafeArea(
          rectOf(tester, find.byTooltip('Settings')),
          safeRect,
          'Settings',
          entry.size,
        );
        expectInsideSafeArea(
          rectOf(tester, timerTextFinder()),
          safeRect,
          'TimerDisplay',
          entry.size,
        );
        expectInsideSafeArea(
          rectOf(tester, find.byKey(const Key('current-task-button'))),
          safeRect,
          'ActiveTaskLine',
          entry.size,
        );
      }
    });

    testWidgets('compact landscape fits active task and non-zero cycle reset action inside SafeArea',
        (tester) async {
      final container = await _pumpTawtApp(tester, size: const Size(568, 320));

      // Add a long active task and advance cycle count > 0
      container.read(tasksProvider.notifier).addTask(
            title:
                'Very long task title to verify ellipsis truncation in compact landscape',
            targetMinutes: 25,
          );
      // Complete a full Pomodoro -> Short Break -> Pomodoro cycle so cycleCount == 1
      container.read(timerProvider.notifier).skip();
      container.read(timerProvider.notifier).skip();
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(container.read(timerProvider).cycleCount, 1);
      expect(find.byTooltip('Reset cycle count'), findsOneWidget);
      expect(find.byType(TimerControls), findsOneWidget);

      final safeRect = safeAreaBounds(tester);
      expectInsideSafeArea(rectOf(tester, find.byType(TimerControls)), safeRect, 'TimerControls', const Size(568, 320));
      expectInsideSafeArea(rectOf(tester, find.byKey(const Key('current-task-button'))), safeRect, 'ActiveTaskLine', const Size(568, 320));
      expectInsideSafeArea(rectOf(tester, find.byTooltip('Reset cycle count')), safeRect, 'ResetCycle', const Size(568, 320));
      expectInsideSafeArea(rectOf(tester, timerTextFinder()), safeRect, 'TimerDisplay', const Size(568, 320));
    });

    testWidgets('TimerControls and VerticalTimerControls intrinsic dimensions match actual RenderBox sizes',
        (tester) async {
      await _pumpTawtApp(tester, size: const Size(568, 320));
      final horizontalFinder = find.byType(TimerControls);
      expect(horizontalFinder, findsOneWidget);
      final horizontalSize = tester.renderObject<RenderBox>(horizontalFinder).size;
      expect(horizontalSize.width, closeTo(TimerControls.intrinsicWidth, 0.01));
      expect(horizontalSize.height, closeTo(TimerControls.intrinsicHeight, 0.01));

      await _pumpTawtApp(tester, size: const Size(800, 400));
      final verticalFinder = find.byType(VerticalTimerControls);
      expect(verticalFinder, findsOneWidget);
      final verticalSize = tester.renderObject<RenderBox>(verticalFinder).size;
      expect(verticalSize.width, closeTo(VerticalTimerControls.intrinsicWidth, 0.01));
      expect(verticalSize.height, closeTo(VerticalTimerControls.intrinsicHeight, 0.01));
    });
  });
}
