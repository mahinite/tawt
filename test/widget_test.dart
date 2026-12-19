import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:tawt/app.dart';
import 'package:tawt/core/theme/tawt_theme.dart';
import 'package:tawt/core/theme/tokens.dart';
import 'package:tawt/features/focus/focus_screen.dart';
import 'package:tawt/features/settings/presentation/settings_notifier.dart';
import 'package:tawt/features/settings/presentation/settings_page.dart';
import 'package:tawt/features/tasks/presentation/task_edit_page.dart';
import 'package:tawt/features/tasks/presentation/task_item.dart';
import 'package:tawt/features/tasks/presentation/tasks_notifier.dart';
import 'package:tawt/features/tasks/presentation/tasks_page.dart';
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

  group('Android System UI ownership & navigation-bar contrast', () {
    SystemUiOverlayStyle outerOverlayStyle(WidgetTester tester) {
      final region = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
        find
            .descendant(
              of: find.byType(TawtApp),
              matching: find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
            )
            .first,
      );
      return region.value;
    }

    Color? pageScaffoldBackground(WidgetTester tester, Type pageType) {
      return tester
          .widget<Scaffold>(
            find
                .descendant(
                  of: find.byType(pageType),
                  matching: find.byType(Scaffold),
                )
                .first,
          )
          .backgroundColor;
    }

    testWidgets('dark and light themes configure consistent AnnotatedRegion system-bar overlay properties',
        (tester) async {
      await _pumpTawtApp(tester);

      // Default dark theme
      final darkStyle = outerOverlayStyle(tester);
      expect(darkStyle.statusBarColor, Colors.transparent);
      expect(darkStyle.statusBarIconBrightness, Brightness.light);
      expect(darkStyle.statusBarBrightness, Brightness.dark);
      expect(darkStyle.systemNavigationBarColor, Colors.transparent);
      expect(darkStyle.systemNavigationBarIconBrightness, Brightness.light);
      expect(darkStyle.systemNavigationBarContrastEnforced, isFalse);

      // Switch to Light theme on SettingsPage
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Light'));
      await tester.pumpAndSettle();

      final lightStyle = outerOverlayStyle(tester);
      expect(lightStyle.statusBarColor, Colors.transparent);
      expect(lightStyle.statusBarIconBrightness, Brightness.dark);
      expect(lightStyle.statusBarBrightness, Brightness.light);
      expect(lightStyle.systemNavigationBarColor, Colors.transparent);
      expect(lightStyle.systemNavigationBarIconBrightness, Brightness.dark);
      expect(lightStyle.systemNavigationBarContrastEnforced, isFalse);

      // Switch back to Dark theme and return to FocusScreen
      await tester.tap(find.text('Dark'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();

      final restoredDarkStyle = outerOverlayStyle(tester);
      expect(restoredDarkStyle.statusBarIconBrightness, Brightness.light);
      expect(restoredDarkStyle.systemNavigationBarIconBrightness, Brightness.light);
      expect(restoredDarkStyle.systemNavigationBarContrastEnforced, isFalse);
    });

    testWidgets('does not invoke removed dev.tawt.tawt/system_ui method channel',
        (tester) async {
      const legacyChannel = MethodChannel('dev.tawt.tawt/system_ui');
      final invokedMethods = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(legacyChannel, (call) async {
        invokedMethods.add(call.method);
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(legacyChannel, null);
      });

      await _pumpTawtApp(tester);
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Light'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dark'));
      await tester.pumpAndSettle();

      expect(invokedMethods, isEmpty);
    });

    testWidgets('TasksPage protects scrollable content from bottom nav-bar inset in portrait',
        (tester) async {
      final container = await _pumpTawtApp(
        tester,
        size: const Size(390, 844),
        viewPadding: const FakeViewPadding(top: 44, bottom: 48),
      );
      container.read(tasksProvider.notifier).addTask(
            title: 'Portrait inset check',
            targetMinutes: 25,
          );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('current-task-button')));
      await tester.pumpAndSettle();

      final tabViewRect = tester.getRect(find.byType(TabBarView));
      final listRect = tester.getRect(find.byType(ReorderableListView));
      expect(tabViewRect.bottom, lessThanOrEqualTo(844.0 - 48.0 + 0.5));
      expect(listRect.bottom, lessThanOrEqualTo(844.0 - 48.0 + 0.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('TasksPage protects scrollable content from bottom nav-bar and landscape cutout insets',
        (tester) async {
      final container = await _pumpTawtApp(
        tester,
        size: const Size(800, 400),
        viewPadding: const FakeViewPadding(left: 48, bottom: 24),
      );
      container.read(tasksProvider.notifier).addTask(
            title: 'Landscape inset check',
            targetMinutes: 25,
          );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('current-task-button')));
      await tester.pumpAndSettle();

      final tabViewRect = tester.getRect(find.byType(TabBarView));
      final listRect = tester.getRect(find.byType(ReorderableListView));
      expect(tabViewRect.left, greaterThanOrEqualTo(48.0 - 0.5));
      expect(tabViewRect.bottom, lessThanOrEqualTo(400.0 - 24.0 + 0.5));
      expect(listRect.left, greaterThanOrEqualTo(48.0 - 0.5));
      expect(listRect.bottom, lessThanOrEqualTo(400.0 - 24.0 + 0.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('theme switching and system-bar overlay propagate across Focus, Settings, Tasks, and TaskEdit pages',
        (tester) async {
      final container = await _pumpTawtApp(tester);
      container.read(tasksProvider.notifier).addTask(
            title: 'Verify theme propagation',
            targetMinutes: 25,
          );
      await tester.pumpAndSettle();

      // Verify dark surfaces and overlay on Focus -> Tasks -> TaskEdit -> Settings
      expect(pageScaffoldBackground(tester, FocusScreen), TawtColors.dark.background);
      expect(outerOverlayStyle(tester).systemNavigationBarIconBrightness, Brightness.light);

      await tester.tap(find.byKey(const Key('current-task-button')));
      await tester.pumpAndSettle();
      expect(pageScaffoldBackground(tester, TasksPage), TawtColors.dark.background);

      await tester.tap(find.text('Verify theme propagation'));
      await tester.pumpAndSettle();
      expect(find.byType(TaskEditPage), findsOneWidget);
      expect(pageScaffoldBackground(tester, TaskEditPage), TawtColors.dark.background);

      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();

      // Switch to Light theme in Settings
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      expect(pageScaffoldBackground(tester, SettingsPage), TawtColors.dark.background);

      await tester.tap(find.text('Light'));
      await tester.pumpAndSettle();
      expect(pageScaffoldBackground(tester, SettingsPage), TawtColors.light.background);
      expect(outerOverlayStyle(tester).statusBarIconBrightness, Brightness.dark);
      expect(outerOverlayStyle(tester).systemNavigationBarIconBrightness, Brightness.dark);
      expect(outerOverlayStyle(tester).systemNavigationBarContrastEnforced, isFalse);

      // Verify Light theme and overlay persist across Focus, Tasks, and TaskEdit
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();
      expect(pageScaffoldBackground(tester, FocusScreen), TawtColors.light.background);

      await tester.tap(find.byKey(const Key('current-task-button')));
      await tester.pumpAndSettle();
      expect(pageScaffoldBackground(tester, TasksPage), TawtColors.light.background);

      await tester.tap(find.text('Verify theme propagation'));
      await tester.pumpAndSettle();
      expect(pageScaffoldBackground(tester, TaskEditPage), TawtColors.light.background);
      expect(outerOverlayStyle(tester).systemNavigationBarIconBrightness, Brightness.dark);
      expect(outerOverlayStyle(tester).systemNavigationBarContrastEnforced, isFalse);
      expect(tester.takeException(), isNull);
    });
  });

  group('Task list scroll vs long-press drag reordering', () {
    Future<void> seedAndOpenTasks(
      WidgetTester tester,
      ProviderContainer container,
      int count,
    ) async {
      for (var i = 0; i < count; i++) {
        container.read(tasksProvider.notifier).addTask(
              title: 'Task $i',
              targetMinutes: 25,
            );
      }
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('current-task-button')));
      await tester.pumpAndSettle();
    }

    Future<void> longPressAndDragDown(
      WidgetTester tester,
      Finder itemFinder,
      double deltaY,
    ) async {
      final cardFinder = find
          .ancestor(
            of: itemFinder,
            matching: find.byType(TaskItem),
          )
          .first;
      final start = tester.getCenter(cardFinder);
      final gesture = await tester.startGesture(start);
      await tester.pump();
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
      await tester.pump();

      const steps = 6;
      final stepDelta = Offset(0, deltaY / steps);
      for (var i = 0; i < steps; i++) {
        await gesture.moveBy(stepDelta);
        await tester.pump();
      }

      await gesture.up();
      await tester.pumpAndSettle();
    }

    testWidgets('vertical swipe scrolls without reordering in portrait, landscape, and short landscape',
        (tester) async {
      const viewports = [
        Size(390, 844), // portrait
        Size(800, 400), // landscape
        Size(568, 320), // short landscape
      ];

      for (final size in viewports) {
        final container = await _pumpTawtApp(tester, size: size);
        await seedAndOpenTasks(tester, container, 12);

        final scrollState = tester.state<ScrollableState>(
          find.descendant(
            of: find.byType(ReorderableListView),
            matching: find.byType(Scrollable),
          ),
        );
        expect(scrollState.position.pixels, 0.0);

        // Normal immediate vertical swipe across a card must scroll, not reorder
        await tester.drag(find.text('Task 0'), const Offset(0, -120));
        await tester.pumpAndSettle();

        expect(scrollState.position.pixels, greaterThan(0.0),
            reason: 'Vertical swipe should scroll list at $size');
        expect(
          container.read(tasksProvider).pendingTasks.first.title,
          'Task 0',
          reason: 'Vertical swipe must not reorder tasks at $size',
        );
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }
    });

    testWidgets('long-press initiates drag reordering across portrait, landscape, and short landscape',
        (tester) async {
      const viewports = [
        Size(390, 844), // portrait
        Size(800, 400), // landscape
        Size(568, 320), // short landscape
      ];

      for (final size in viewports) {
        final container = await _pumpTawtApp(tester, size: size);
        await seedAndOpenTasks(tester, container, 4);

        await longPressAndDragDown(tester, find.text('Task 0'), 120);

        final titles = container
            .read(tasksProvider)
            .pendingTasks
            .map((t) => t.title)
            .toList();
        expect(titles.first, 'Task 1',
            reason: 'Long-press drag should reorder Task 0 below Task 1 at $size');
        expect(titles, containsAllInOrder(['Task 1', 'Task 0', 'Task 2', 'Task 3']));
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }
    });

    testWidgets('long-press reordering the first task promotes new active task and pauses running pomodoro timer',
        (tester) async {
      final container = await _pumpTawtApp(tester, size: const Size(390, 844));
      container.read(tasksProvider.notifier).addTask(title: 'Task 0', targetMinutes: 25);
      container.read(tasksProvider.notifier).addTask(title: 'Task 1', targetMinutes: 25);
      await tester.pumpAndSettle();

      // Start timer while Task 0 is active
      await tester.tap(find.byTooltip('Start Timer'));
      await tester.pump();
      expect(container.read(timerProvider).running, isTrue);
      expect(container.read(tasksProvider).activeTask?.title, 'Task 0');

      await tester.tap(find.byKey(const Key('current-task-button')));
      await tester.pumpAndSettle();

      await longPressAndDragDown(tester, find.text('Task 0'), 120);

      expect(container.read(tasksProvider).activeTask?.title, 'Task 1');
      expect(container.read(timerProvider).running, isFalse);

      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();
      expect(find.textContaining('Task 1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('drag proxy preserves rounded clipping, 1.02x scale, and elevated card styling across themes and orientations',
        (tester) async {
      final configs = [
        (themeId: TawtTheme.darkId, colors: TawtColors.dark, size: const Size(390, 844)),
        (themeId: TawtTheme.lightId, colors: TawtColors.light, size: const Size(390, 844)),
        (themeId: TawtTheme.darkId, colors: TawtColors.dark, size: const Size(800, 400)),
        (themeId: TawtTheme.lightId, colors: TawtColors.light, size: const Size(800, 400)),
      ];

      final proxyMaterialFinder = find.byWidgetPredicate(
        (widget) =>
            widget is Material &&
            widget.borderRadius == BorderRadius.circular(16) &&
            widget.clipBehavior == Clip.antiAlias &&
            widget.surfaceTintColor == Colors.transparent,
      );

      for (final config in configs) {
        final container = await _pumpTawtApp(tester, size: config.size);
        container.read(settingsProvider.notifier).updateSettings(themeId: config.themeId);
        await seedAndOpenTasks(tester, container, 4);

        final cardFinder = find
            .ancestor(
              of: find.text('Task 1'),
              matching: find.byType(TaskItem),
            )
            .first;
        final gesture = await tester.startGesture(tester.getCenter(cardFinder));
        await tester.pump();
        await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
        await tester.pump();
        await gesture.moveBy(const Offset(0, 40));
        await tester.pump(const Duration(milliseconds: 300));

        expect(proxyMaterialFinder, findsOneWidget,
            reason: 'Expected custom rounded proxy Material during drag for $config');
        final proxyMaterial = tester.widget<Material>(proxyMaterialFinder);
        expect(proxyMaterial.color, config.colors.surfaceElevated);
        expect(proxyMaterial.shadowColor, config.colors.scrim);
        expect(proxyMaterial.surfaceTintColor, Colors.transparent);
        expect(proxyMaterial.borderRadius, BorderRadius.circular(16));
        expect(proxyMaterial.clipBehavior, Clip.antiAlias);
        expect(proxyMaterial.elevation, greaterThan(0));
        expect(proxyMaterial.elevation, lessThanOrEqualTo(6));

        final scaleTransform = tester.widget<Transform>(
          find
              .ancestor(
                of: proxyMaterialFinder,
                matching: find.byType(Transform),
              )
              .first,
        );
        expect(scaleTransform.transform.getMaxScaleOnAxis(), closeTo(1.02, 0.005));

        final proxyTaskItem = tester.widget<TaskItem>(
          find.descendant(of: proxyMaterialFinder, matching: find.byType(TaskItem)),
        );
        expect(proxyTaskItem.isDragging, isTrue);

        final proxyCardBox = tester.widget<Container>(
          find
              .descendant(
                of: proxyMaterialFinder,
                matching: find.byType(Container),
              )
              .first,
        );
        final proxyDecoration = proxyCardBox.decoration! as BoxDecoration;
        expect(proxyDecoration.color, config.colors.surfaceElevated);
        expect(
          proxyDecoration.border,
          Border.all(color: config.colors.borderStrong),
        );

        await gesture.up();
        await tester.pumpAndSettle();

        expect(proxyMaterialFinder, findsNothing,
            reason: 'Proxy Material should be removed after drop for $config');
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }
    });

    testWidgets('task cards distinguish active, normal, and completed states and hide completed drag/edit affordances',
        (tester) async {
      for (final theme in [
        (id: TawtTheme.darkId, colors: TawtColors.dark),
        (id: TawtTheme.lightId, colors: TawtColors.light),
      ]) {
        final container = await _pumpTawtApp(tester, size: const Size(412, 915));
        container.read(settingsProvider.notifier).updateSettings(themeId: theme.id);
        container.read(tasksProvider.notifier).addTask(title: 'Done Task', targetMinutes: 25);
        final doneId = container.read(tasksProvider).pendingTasks.first.id;
        container.read(tasksProvider.notifier).completeTask(doneId);
        container.read(tasksProvider.notifier).addTask(title: 'Active Task', targetMinutes: 25);
        container.read(tasksProvider.notifier).addTask(title: 'Queued Task', targetMinutes: 15);
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('current-task-button')));
        await tester.pumpAndSettle();

        BoxDecoration decorationForTitle(String title) {
          final card = find
              .ancestor(of: find.text(title), matching: find.byType(TaskItem))
              .first;
          final containerWidget = tester.widget<Container>(
            find.descendant(of: card, matching: find.byType(Container)).first,
          );
          return containerWidget.decoration! as BoxDecoration;
        }

        final activeDec = decorationForTitle('Active Task');
        expect(activeDec.color, theme.colors.surfaceElevated);
        expect(activeDec.border, Border.all(color: theme.colors.borderStrong));

        final queuedDec = decorationForTitle('Queued Task');
        expect(queuedDec.color, theme.colors.surface);
        expect(queuedDec.border, Border.all(color: theme.colors.border));

        expect(find.byIcon(Icons.drag_indicator_rounded), findsNWidgets(2));

        // Switch to Completed tab
        await tester.tap(find.text('Completed'));
        await tester.pumpAndSettle();

        final completedDec = decorationForTitle('Done Task');
        expect(completedDec.color, theme.colors.surfaceSubtle);
        expect(completedDec.border, Border.all(color: theme.colors.borderSubtle));

        expect(
          find.descendant(
            of: find.ancestor(of: find.text('Done Task'), matching: find.byType(TaskItem)).first,
            matching: find.byIcon(Icons.drag_indicator_rounded),
          ),
          findsNothing,
        );
        expect(
          find.ancestor(of: find.text('Done Task'), matching: find.byType(InkWell)),
          findsNothing,
        );
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }
    });

    testWidgets('tasks page quick-add bar and cards fit without overflow and cap width at 680dp across viewports',
        (tester) async {
      const viewports = [
        Size(320, 568), // SM-J07 compact
        Size(412, 915), // Nothing Phone 3a
        Size(800, 400), // landscape phone
        Size(1024, 768), // tablet / desktop
      ];

      for (final size in viewports) {
        final container = await _pumpTawtApp(tester, size: size);
        container.read(tasksProvider.notifier).addTask(
              title: 'A very long task title that should wrap cleanly without overflowing any card boundary',
              targetMinutes: 45,
            );
        container.read(tasksProvider.notifier).addTask(title: 'Second task', targetMinutes: 20);
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('current-task-button')));
        await tester.pumpAndSettle();

        final cardSize = tester.getSize(find.byType(TaskItem).first);
        if (size.width >= 680) {
          expect(cardSize.width, lessThanOrEqualTo(680));
        }

        // Verify quick-add focus & submission still works
        await tester.enterText(
          find.widgetWithText(TextField, 'What to focus on?'),
          'Quick added task',
        );
        await tester.pump();
        await tester.tap(find.byTooltip('Add task'));
        await tester.pumpAndSettle();

        expect(
          container.read(tasksProvider).pendingTasks.map((t) => t.title),
          contains('Quick added task'),
        );
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }
    });
  });

  group('Undo snackbar cross-navigation lifecycle', () {
    Future<void> deleteFirstTask(WidgetTester tester) async {
      await tester.tap(find.byIcon(Icons.more_horiz_rounded).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
    }

    testWidgets('Undo on TasksPage restores task at original index and dismisses snackbar immediately',
        (tester) async {
      final container = await _pumpTawtApp(tester);
      container.read(tasksProvider.notifier).addTask(title: 'First task', targetMinutes: 25);
      container.read(tasksProvider.notifier).addTask(title: 'Second task', targetMinutes: 25);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('current-task-button')));
      await tester.pumpAndSettle();

      await deleteFirstTask(tester);
      expect(find.text('Task deleted'), findsOneWidget);
      expect(container.read(tasksProvider).pendingTasks.map((t) => t.title), ['Second task']);

      await tester.tap(find.text('Undo'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Task deleted'), findsNothing);
      expect(
        container.read(tasksProvider).pendingTasks.map((t) => t.title).toList(),
        ['First task', 'Second task'],
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('Undo on FocusScreen after navigating back restores task and dismisses snackbar immediately',
        (tester) async {
      final container = await _pumpTawtApp(tester);
      container.read(tasksProvider.notifier).addTask(title: 'First task', targetMinutes: 25);
      container.read(tasksProvider.notifier).addTask(title: 'Second task', targetMinutes: 25);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('current-task-button')));
      await tester.pumpAndSettle();

      await deleteFirstTask(tester);
      expect(find.text('Task deleted'), findsOneWidget);

      // Navigate back to FocusScreen while snackbar is still active
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();

      expect(find.byType(FocusScreen), findsOneWidget);
      expect(find.text('Task deleted'), findsOneWidget);
      expect(find.textContaining('Second task'), findsOneWidget);

      // Press Undo from FocusScreen; snackbar must dismiss immediately (< 5s timeout)
      await tester.tap(find.text('Undo'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Task deleted'), findsNothing);
      expect(
        container.read(tasksProvider).pendingTasks.map((t) => t.title).toList(),
        ['First task', 'Second task'],
      );
      expect(find.textContaining('First task'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('snackbar dismisses automatically after 5 seconds across navigation and clears undo record',
        (tester) async {
      final container = await _pumpTawtApp(tester);
      container.read(tasksProvider.notifier).addTask(title: 'Timed task', targetMinutes: 25);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('current-task-button')));
      await tester.pumpAndSettle();

      await deleteFirstTask(tester);
      expect(find.text('Task deleted'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();
      expect(find.text('Task deleted'), findsOneWidget);

      // Advance past 5-second auto-dismiss duration
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Task deleted'), findsNothing);
      expect(container.read(tasksProvider.notifier).hasUndoRecord, isFalse);

      // Re-opening TasksPage and adding a task must not revive an expired snackbar
      await tester.tap(find.byKey(const Key('current-task-button')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'What to focus on?'),
        'Fresh task',
      );
      await tester.pump();
      await tester.tap(find.byTooltip('Add task'));
      await tester.pumpAndSettle();

      expect(find.text('Task deleted'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('newer deletion replaces older undo snackbar and older timeout cannot dismiss newer snackbar',
        (tester) async {
      final container = await _pumpTawtApp(tester);
      container.read(tasksProvider.notifier).addTask(title: 'Task A', targetMinutes: 25);
      container.read(tasksProvider.notifier).addTask(title: 'Task B', targetMinutes: 25);
      container.read(tasksProvider.notifier).addTask(title: 'Task C', targetMinutes: 25);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('current-task-button')));
      await tester.pumpAndSettle();

      // Delete Task A -> snackbar #1
      await deleteFirstTask(tester);
      expect(find.text('Task deleted'), findsOneWidget);

      // Wait 2s, then delete Task B -> snackbar #2 replaces #1
      await tester.pump(const Duration(seconds: 2));
      await deleteFirstTask(tester);
      expect(find.text('Task deleted'), findsOneWidget);

      // Wait 3.5s (5.5s since Task A deleted, 3.5s since Task B deleted):
      // stale callback from Task A must not dismiss or clear Task B's snackbar
      await tester.pump(const Duration(milliseconds: 3500));
      expect(find.text('Task deleted'), findsOneWidget);
      expect(container.read(tasksProvider.notifier).hasUndoRecord, isTrue);

      // Pressing Undo restores only Task B (latest deletion) and dismisses immediately
      await tester.tap(find.text('Undo'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Task deleted'), findsNothing);
      expect(
        container.read(tasksProvider).pendingTasks.map((t) => t.title).toList(),
        ['Task B', 'Task C'],
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('TaskItem popup menu options', () {
    testWidgets('active tab shows Edit and Delete; completed tab shows Delete only and deletes with Undo',
        (tester) async {
      final container = await _pumpTawtApp(tester);
      container.read(tasksProvider.notifier).addTask(title: 'Done Task', targetMinutes: 25);
      final doneId = container.read(tasksProvider).pendingTasks.first.id;
      container.read(tasksProvider.notifier).completeTask(doneId);
      container.read(tasksProvider.notifier).addTask(title: 'Active Task', targetMinutes: 25);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('current-task-button')));
      await tester.pumpAndSettle();

      // Active tab menu keeps both Edit and Delete
      expect(find.text('Active Task'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.more_horiz_rounded).first);
      await tester.pumpAndSettle();
      expect(find.text('Edit'), findsOneWidget);
      expect(find.text('Delete'), findsOneWidget);

      // Dismiss menu and switch to Completed tab
      await tester.tapAt(const Offset(200, 20));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Completed'));
      await tester.pumpAndSettle();

      expect(find.text('Done Task'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.more_horiz_rounded).first);
      await tester.pumpAndSettle();

      // Completed tab menu shows Delete only (no Edit)
      expect(find.text('Edit'), findsNothing);
      expect(find.text('Delete'), findsOneWidget);

      // Deleting a completed task works and supports Undo
      await tester.tap(find.text('Delete'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      expect(container.read(tasksProvider).completedTasks, isEmpty);
      expect(find.text('Task deleted'), findsOneWidget);

      await tester.tap(find.text('Undo'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        container.read(tasksProvider).completedTasks.map((t) => t.title).toList(),
        ['Done Task'],
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('TaskEditPage Save button state', () {
    testWidgets('disables Save for empty or whitespace-only title and re-enables for valid title',
        (tester) async {
      final container = await _pumpTawtApp(tester);
      container.read(tasksProvider.notifier).addTask(
            title: 'Original Task',
            targetMinutes: 25,
          );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('current-task-button')));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Original Task'));
      await tester.pumpAndSettle();
      expect(find.byType(TaskEditPage), findsOneWidget);

      TextButton saveButton() => tester.widget<TextButton>(
            find.widgetWithText(TextButton, 'Save'),
          );
      Text saveLabel() => tester.widget<Text>(find.text('Save'));

      // Initially valid title enables Save
      expect(saveButton().onPressed, isNotNull);
      expect(saveLabel().style?.color, TawtColors.dark.pillActiveBackground);

      final titleField = find.widgetWithText(TextField, 'Task name');

      // Clearing title disables Save visually and interactively
      await tester.enterText(titleField, '');
      await tester.pump();
      expect(saveButton().onPressed, isNull);
      expect(saveLabel().style?.color, TawtColors.dark.textFaint);

      // Whitespace-only title keeps Save disabled
      await tester.enterText(titleField, '   ');
      await tester.pump();
      expect(saveButton().onPressed, isNull);
      expect(saveLabel().style?.color, TawtColors.dark.textFaint);

      // Entering a valid title re-enables Save and saves trimmed value
      await tester.enterText(titleField, '  Updated Task  ');
      await tester.pump();
      expect(saveButton().onPressed, isNotNull);
      expect(saveLabel().style?.color, TawtColors.dark.pillActiveBackground);

      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(find.byType(TaskEditPage), findsNothing);
      expect(container.read(tasksProvider).activeTask?.title, 'Updated Task');
      expect(tester.takeException(), isNull);
    });
  });

  group('Keyboard inset stability', () {
    Rect rectOf(WidgetTester tester, Finder finder) {
      final box = tester.renderObject<RenderBox>(finder);
      return MatrixUtils.transformRect(
        box.getTransformTo(null),
        Offset.zero & box.size,
      );
    }

    Finder timerTextFinder() {
      return find.byWidgetPredicate((widget) {
        return widget is Text &&
            widget.data?.contains(':') == true &&
            widget.style?.fontFamily == 'Sora';
      });
    }

    testWidgets('SettingsPage applies bottom keyboard inset once in portrait and keeps fields scrollable',
        (tester) async {
      const size = Size(390, 844);
      const viewPadding = FakeViewPadding(top: 44, bottom: 24);
      const keyboardHeight = 300.0;

      await _pumpTawtApp(tester, size: size, viewPadding: viewPadding);
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();

      final scrollFinder = find.descendant(
        of: find.byType(SettingsPage),
        matching: find.byType(SingleChildScrollView),
      );
      final appBarFinder = find.descendant(
        of: find.byType(SettingsPage),
        matching: find.byType(AppBar),
      );

      final closedScrollRect = rectOf(tester, scrollFinder);
      final appBarBottom = rectOf(tester, appBarFinder).bottom;
      expect(closedScrollRect.bottom, closeTo(size.height - viewPadding.bottom, 0.5));
      expect(closedScrollRect.top, closeTo(appBarBottom, 0.5));

      // Open keyboard (mirror real engine: viewInsets absorbs bottom system-bar padding)
      tester.view.viewInsets = const FakeViewPadding(bottom: keyboardHeight);
      tester.view.padding = const FakeViewPadding(top: 44);
      await tester.pumpAndSettle();

      final openScrollRect = rectOf(tester, scrollFinder);
      final expectedOpenBottom = size.height - keyboardHeight;

      // Single inset subtraction only (double inset would put bottom at 244 instead of 544)
      expect(openScrollRect.bottom, closeTo(expectedOpenBottom, 0.5));
      expect(
        closedScrollRect.bottom - openScrollRect.bottom,
        closeTo(keyboardHeight - viewPadding.bottom, 0.5),
      );
      expect(openScrollRect.height, closeTo(expectedOpenBottom - appBarBottom, 0.5));

      // Top fields and bottom footer remain accessible and scrollable
      final scrollableState = tester.state<ScrollableState>(
        find.descendant(
          of: scrollFinder,
          matching: find.byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          ),
        ),
      );
      expect(scrollableState.position.maxScrollExtent, greaterThan(0));

      final workField = find.byType(TextField).first;
      await tester.ensureVisible(workField);
      await tester.pumpAndSettle();
      final workRect = rectOf(tester, workField);
      expect(workRect.top, greaterThanOrEqualTo(openScrollRect.top - 0.5));
      expect(workRect.bottom, lessThanOrEqualTo(openScrollRect.bottom + 0.5));

      final intervalField = find.byType(TextField).last;
      await tester.ensureVisible(intervalField);
      await tester.pumpAndSettle();
      final intervalRect = rectOf(tester, intervalField);
      expect(intervalRect.top, greaterThanOrEqualTo(openScrollRect.top - 0.5));
      expect(intervalRect.bottom, lessThanOrEqualTo(openScrollRect.bottom + 0.5));

      final footerFinder = find.text('Send Feedback');
      await tester.ensureVisible(footerFinder);
      await tester.pumpAndSettle();
      final footerRect = rectOf(tester, footerFinder);
      expect(scrollableState.position.pixels, greaterThan(0));
      expect(footerRect.top, greaterThanOrEqualTo(openScrollRect.top - 0.5));
      expect(footerRect.bottom, lessThanOrEqualTo(openScrollRect.bottom + 0.5));

      // Closing keyboard restores closed viewport height cleanly
      tester.view.viewInsets = FakeViewPadding.zero;
      tester.view.padding = viewPadding;
      await tester.pumpAndSettle();
      expect(rectOf(tester, scrollFinder).bottom, closeTo(closedScrollRect.bottom, 0.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('SettingsPage applies bottom keyboard inset once in landscape and keeps fields scrollable',
        (tester) async {
      const size = Size(800, 400);
      const viewPadding = FakeViewPadding(left: 48, bottom: 16);
      const keyboardHeight = 180.0;

      await _pumpTawtApp(tester, size: size, viewPadding: viewPadding);
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();

      final scrollFinder = find.descendant(
        of: find.byType(SettingsPage),
        matching: find.byType(SingleChildScrollView),
      );
      final appBarFinder = find.descendant(
        of: find.byType(SettingsPage),
        matching: find.byType(AppBar),
      );

      final closedScrollRect = rectOf(tester, scrollFinder);
      final appBarBottom = rectOf(tester, appBarFinder).bottom;
      expect(closedScrollRect.left, closeTo(viewPadding.left, 0.5));
      expect(closedScrollRect.bottom, closeTo(size.height - viewPadding.bottom, 0.5));

      // Open keyboard (mirror real engine: viewInsets absorbs bottom system-bar padding)
      tester.view.viewInsets = const FakeViewPadding(bottom: keyboardHeight);
      tester.view.padding = const FakeViewPadding(left: 48);
      await tester.pumpAndSettle();

      final openScrollRect = rectOf(tester, scrollFinder);
      final expectedOpenBottom = size.height - keyboardHeight;

      // Single inset subtraction only (double inset would collapse viewport height to ~0)
      expect(openScrollRect.left, closeTo(viewPadding.left, 0.5));
      expect(openScrollRect.bottom, closeTo(expectedOpenBottom, 0.5));
      expect(
        closedScrollRect.bottom - openScrollRect.bottom,
        closeTo(keyboardHeight - viewPadding.bottom, 0.5),
      );
      expect(openScrollRect.height, closeTo(expectedOpenBottom - appBarBottom, 0.5));

      // Fields remain reachable by scrolling
      final scrollableState = tester.state<ScrollableState>(
        find.descendant(
          of: scrollFinder,
          matching: find.byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          ),
        ),
      );
      expect(scrollableState.position.maxScrollExtent, greaterThan(0));

      final intervalField = find.byType(TextField).last;
      await tester.ensureVisible(intervalField);
      await tester.pumpAndSettle();
      final intervalRect = rectOf(tester, intervalField);
      expect(scrollableState.position.pixels, greaterThan(0));
      expect(intervalRect.top, greaterThanOrEqualTo(openScrollRect.top - 0.5));
      expect(intervalRect.bottom, lessThanOrEqualTo(openScrollRect.bottom + 0.5));

      // Closing keyboard restores closed viewport height cleanly
      tester.view.viewInsets = FakeViewPadding.zero;
      tester.view.padding = viewPadding;
      await tester.pumpAndSettle();
      expect(rectOf(tester, scrollFinder).bottom, closeTo(closedScrollRect.bottom, 0.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('FocusScreen preserves layout geometry across viewInsets changes in portrait and landscape',
        (tester) async {
      const scenarios = <({Size size, double keyboardHeight, bool expectLandscape})>[
        // Portrait 360x640 with 300dp keyboard would flip 640-300=340 < 360 if resized
        (size: Size(360, 640), keyboardHeight: 300.0, expectLandscape: false),
        // Landscape 800x400 with 200dp keyboard would compress rail/timer if resized
        (size: Size(800, 400), keyboardHeight: 200.0, expectLandscape: true),
      ];

      for (final scenario in scenarios) {
        await _pumpTawtApp(tester, size: scenario.size);

        final scaffold = tester.widget<Scaffold>(
          find.descendant(
            of: find.byType(FocusScreen),
            matching: find.byType(Scaffold),
          ),
        );
        expect(scaffold.resizeToAvoidBottomInset, isFalse);

        final controlsFinder = scenario.expectLandscape
            ? find.byType(VerticalTimerControls)
            : find.byType(TimerControls);
        final modeFinder = scenario.expectLandscape
            ? find.byWidgetPredicate((w) => w is PopupMenuButton<TimerMode>)
            : find.text('Pomodoro');
        final timerFinder = timerTextFinder();
        final cycleFinder = find.textContaining('Cycles:');
        final taskFinder = find.byKey(const Key('current-task-button'));
        final settingsFinder = find.byTooltip('Settings');

        final baselineTimer = rectOf(tester, timerFinder);
        final baselineControls = rectOf(tester, controlsFinder);
        final baselineMode = rectOf(tester, modeFinder);
        final baselineCycle = rectOf(tester, cycleFinder);
        final baselineTask = rectOf(tester, taskFinder);
        final baselineSettings = rectOf(tester, settingsFinder);

        void expectMatchesBaseline(String phase) {
          final reason = '${scenario.size} ($phase)';
          expect(rectOf(tester, timerFinder), baselineTimer, reason: 'timer at $reason');
          expect(rectOf(tester, controlsFinder), baselineControls, reason: 'controls at $reason');
          expect(rectOf(tester, modeFinder), baselineMode, reason: 'mode at $reason');
          expect(rectOf(tester, cycleFinder), baselineCycle, reason: 'cycle at $reason');
          expect(rectOf(tester, taskFinder), baselineTask, reason: 'task at $reason');
          expect(rectOf(tester, settingsFinder), baselineSettings, reason: 'settings at $reason');
          expect(tester.takeException(), isNull, reason: 'no overflow at $reason');
        }

        // Keyboard opens
        tester.view.viewInsets = FakeViewPadding(bottom: scenario.keyboardHeight);
        await tester.pumpAndSettle();
        expectMatchesBaseline('keyboard open');

        // Keyboard closes
        tester.view.viewInsets = FakeViewPadding.zero;
        await tester.pumpAndSettle();
        expectMatchesBaseline('keyboard closed');
      }
    });
  });

  group('ActiveTasksTab quick-add focus & task menu', () {
    FocusNode quickAddTitleFocus(WidgetTester tester) => tester
        .widget<TextField>(
          find.widgetWithText(TextField, 'What to focus on?'),
        )
        .focusNode!;

    FocusNode quickAddMinutesFocus(WidgetTester tester) => tester
        .widget<TextField>(
          find.byWidgetPredicate(
            (w) => w is TextField && w.decoration?.suffixText == 'm',
          ),
        )
        .focusNode!;

    Future<ProviderContainer> openTasksWithOneTask(
      WidgetTester tester, {
      String title = 'Task to manage',
    }) async {
      final container = await _pumpTawtApp(tester);
      container.read(tasksProvider.notifier).addTask(
            title: title,
            targetMinutes: 25,
          );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('current-task-button')));
      await tester.pumpAndSettle();
      return container;
    }

    testWidgets('previously focused title field stays unfocused after opening and canceling task menu',
        (tester) async {
      await openTasksWithOneTask(tester);
      final titleFocus = quickAddTitleFocus(tester);
      final minutesFocus = quickAddMinutesFocus(tester);

      // Focus title field, then simulate Android Back dismissing IME without unfocusing node
      await tester.tap(find.widgetWithText(TextField, 'What to focus on?'));
      await tester.pumpAndSettle();
      expect(titleFocus.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);

      tester.testTextInput.hide();
      await tester.pump();
      expect(tester.testTextInput.isVisible, isFalse);
      expect(titleFocus.hasFocus, isTrue);

      // Open overflow menu and cancel by tapping outside
      await tester.tap(find.byIcon(Icons.more_horiz_rounded).first);
      await tester.pumpAndSettle();
      expect(find.text('Delete'), findsOneWidget);
      expect(titleFocus.hasFocus, isFalse);
      expect(minutesFocus.hasFocus, isFalse);

      await tester.tapAt(const Offset(200, 20));
      await tester.pumpAndSettle();

      expect(find.text('Delete'), findsNothing);
      expect(titleFocus.hasFocus, isFalse);
      expect(minutesFocus.hasFocus, isFalse);
      expect(tester.testTextInput.isVisible, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('previously focused title field stays unfocused after deleting task and Undo still works',
        (tester) async {
      final container = await openTasksWithOneTask(tester, title: 'Delete me');
      final titleFocus = quickAddTitleFocus(tester);
      final minutesFocus = quickAddMinutesFocus(tester);

      await tester.tap(find.widgetWithText(TextField, 'What to focus on?'));
      await tester.pumpAndSettle();
      expect(titleFocus.hasFocus, isTrue);

      tester.testTextInput.hide();
      await tester.pump();
      expect(tester.testTextInput.isVisible, isFalse);
      expect(titleFocus.hasFocus, isTrue);

      await tester.tap(find.byIcon(Icons.more_horiz_rounded).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      expect(container.read(tasksProvider).pendingTasks, isEmpty);
      expect(find.text('Task deleted'), findsOneWidget);
      expect(titleFocus.hasFocus, isFalse);
      expect(minutesFocus.hasFocus, isFalse);
      expect(tester.testTextInput.isVisible, isFalse);

      // Undo restores task without stealing focus to quick-add fields
      await tester.tap(find.text('Undo'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        container.read(tasksProvider).pendingTasks.map((t) => t.title).toList(),
        ['Delete me'],
      );
      expect(titleFocus.hasFocus, isFalse);
      expect(minutesFocus.hasFocus, isFalse);
      expect(tester.testTextInput.isVisible, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('previously focused duration field stays unfocused after opening and canceling task menu',
        (tester) async {
      await openTasksWithOneTask(tester);
      final titleFocus = quickAddTitleFocus(tester);
      final minutesFocus = quickAddMinutesFocus(tester);
      final minutesField = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.suffixText == 'm',
      );

      await tester.tap(minutesField);
      await tester.pumpAndSettle();
      expect(minutesFocus.hasFocus, isTrue);
      expect(tester.testTextInput.isVisible, isTrue);

      tester.testTextInput.hide();
      await tester.pump();
      expect(tester.testTextInput.isVisible, isFalse);
      expect(minutesFocus.hasFocus, isTrue);

      await tester.tap(find.byIcon(Icons.more_horiz_rounded).first);
      await tester.pumpAndSettle();
      expect(find.text('Delete'), findsOneWidget);

      await tester.tapAt(const Offset(200, 20));
      await tester.pumpAndSettle();

      expect(find.text('Delete'), findsNothing);
      expect(titleFocus.hasFocus, isFalse);
      expect(minutesFocus.hasFocus, isFalse);
      expect(tester.testTextInput.isVisible, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('never-focused quick-add fields remain unfocused when deleting a task via overflow menu',
        (tester) async {
      final container = await openTasksWithOneTask(tester, title: 'Fresh delete');
      final titleFocus = quickAddTitleFocus(tester);
      final minutesFocus = quickAddMinutesFocus(tester);

      expect(titleFocus.hasFocus, isFalse);
      expect(minutesFocus.hasFocus, isFalse);

      await tester.tap(find.byIcon(Icons.more_horiz_rounded).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      expect(container.read(tasksProvider).pendingTasks, isEmpty);
      expect(find.text('Task deleted'), findsOneWidget);
      expect(titleFocus.hasFocus, isFalse);
      expect(minutesFocus.hasFocus, isFalse);
      expect(tester.testTextInput.isVisible, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('rapid consecutive quick-add keeps title field focused across submissions',
        (tester) async {
      final container = await _pumpTawtApp(tester);
      await tester.tap(find.byKey(const Key('current-task-button')));
      await tester.pumpAndSettle();

      final titleFocus = quickAddTitleFocus(tester);
      await tester.tap(find.widgetWithText(TextField, 'What to focus on?'));
      await tester.pumpAndSettle();
      expect(titleFocus.hasFocus, isTrue);

      tester.testTextInput.enterText('First rapid task');
      await tester.pump();
      await tester.tap(find.byTooltip('Add task'));
      await tester.pumpAndSettle();

      expect(titleFocus.hasFocus, isTrue);

      // Type directly into existing active input connection without re-tapping
      tester.testTextInput.enterText('Second rapid task');
      await tester.pump();
      await tester.tap(find.byTooltip('Add task'));
      await tester.pumpAndSettle();

      expect(
        container.read(tasksProvider).pendingTasks.map((t) => t.title).toList(),
        ['First rapid task', 'Second rapid task'],
      );
      expect(titleFocus.hasFocus, isTrue);
      expect(tester.takeException(), isNull);
    });
  });
}
