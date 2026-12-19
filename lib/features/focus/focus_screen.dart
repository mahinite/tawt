import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/tokens.dart';
import '../settings/presentation/settings_page.dart';
import '../tasks/presentation/active_task_line.dart';
import '../tasks/presentation/tasks_page.dart';
import '../timer/presentation/cycle_line.dart';
import '../timer/presentation/mode_selector.dart';
import '../timer/presentation/timer_controls.dart';
import '../timer/presentation/timer_display.dart';
import '../timer/presentation/timer_notifier.dart';
import 'focus_layout.dart';

class FocusScreen extends ConsumerWidget {
  const FocusScreen({super.key});

  void _openTasks(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const TasksPage()),
    );
  }

  void _openSettings(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const SettingsPage()),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.tawtColors;
    final timerNotifier = ref.read(timerProvider.notifier);

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.space): timerNotifier.toggle,
        const SingleActivator(LogicalKeyboardKey.keyR): timerNotifier.reset,
        const SingleActivator(LogicalKeyboardKey.keyS): timerNotifier.skip,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: colors.background,
          resizeToAvoidBottomInset: false,
          body: SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final safeSize = constraints.biggest;
                final layoutMode = layoutModeFromSize(safeSize);
                final isLandscape = safeSize.width > safeSize.height;

                return Stack(
                  children: [
                    Positioned.fill(
                      child: FocusLayout(
                        layoutMode: layoutMode,
                        viewportSize: safeSize,
                        mode: ModeSelector(
                          constraints: BoxConstraints(maxWidth: constraints.maxWidth),
                          isLandscape: isLandscape,
                        ),
                        timer: TimerDisplay(
                          constraints: BoxConstraints(maxWidth: constraints.maxWidth * 0.9),
                          isLandscape: isLandscape,
                        ),
                        cycle: CycleLine(
                          viewportSize: safeSize,
                          layoutMode: layoutMode,
                        ),
                        controls: TimerControls(viewportSize: safeSize),
                        task: ActiveTaskLine(
                          onOpenTasks: () => _openTasks(context),
                          isLandscape: isLandscape,
                          constraints: BoxConstraints(maxWidth: constraints.maxWidth),
                        ),
                      ),
                    ),

                    // Top-right More / Settings trigger
                    Positioned(
                      top: 8,
                      right: 8,
                      child: Tooltip(
                        message: 'Settings',
                        child: Material(
                          color: Colors.transparent,
                          shape: const CircleBorder(),
                          child: InkWell(
                            customBorder: const CircleBorder(),
                            onTap: () => _openSettings(context),
                            child: SizedBox(
                              width: 48,
                              height: 48,
                              child: Icon(
                                Icons.more_vert_rounded,
                                size: 22,
                                color: colors.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
