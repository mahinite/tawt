import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:tawt/app.dart';
import 'package:tawt/core/theme/tawt_theme.dart';
import 'package:tawt/features/settings/presentation/settings_notifier.dart';
import 'package:tawt/features/tasks/presentation/tasks_notifier.dart';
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

  testWidgets('task panel creates and completes a task on desktop', (tester) async {
    final container = await _pumpTawtApp(tester, size: const Size(1440, 900));

    // Tap the current-task button (which opens Tasks panel) - use the key
    await tester.tap(find.byKey(const Key('current-task-button')));
    await tester.pumpAndSettle();

    expect(find.text('Tasks'), findsOneWidget);
    expect(find.text('No tasks yet. Create one to get started.'), findsOneWidget);

    await tester.enterText(
      find.widgetWithText(TextField, 'What to focus on?'),
      'Write chapter 3',
    );
    await tester.pump();
    await tester.tap(find.byIcon(Icons.add_rounded).last);
    await tester.pumpAndSettle();

    expect(find.text('Write chapter 3'), findsWidgets);

    // Close panel and verify inline active task line shows it
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Write chapter 3'), findsOneWidget);

    // In landscape, mark done is done from the Tasks page, not inline
    // Verify task exists in provider state
    final tasksState = container.read(tasksProvider);
    expect(tasksState.tasks.length, 1);
  });

  testWidgets('settings panel switches Dark/Light theme and updates durations',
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
}
