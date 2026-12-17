import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/app_constants.dart';
import '../../core/theme/tokens.dart';
import '../settings/presentation/settings_page.dart';
import '../settings/presentation/settings_panel.dart';
import '../tasks/presentation/active_task_line.dart';
import '../tasks/presentation/tasks_page.dart';
import '../tasks/presentation/task_panel.dart';
import '../timer/presentation/cycle_line.dart';
import '../timer/presentation/mode_selector.dart';
import '../timer/presentation/timer_controls.dart';
import '../timer/presentation/timer_display.dart';
import '../timer/presentation/timer_notifier.dart';
import 'focus_layout.dart';

class FocusScreen extends ConsumerWidget {
  const FocusScreen({super.key});

  void _openTasks(BuildContext context, LayoutMode layoutMode) {
    if (layoutMode == LayoutMode.compact) {
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const TasksPage()),
      );
    } else {
      showTawtPanel(
        context: context,
        layoutMode: layoutMode,
        builder: (_) => const TaskPanel(),
      );
    }
  }

  void _openSettings(BuildContext context, LayoutMode layoutMode) {
    if (layoutMode == LayoutMode.compact) {
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const SettingsPage()),
      );
    } else {
      showTawtPanel(
        context: context,
        layoutMode: layoutMode,
        builder: (_) => const SettingsPanel(),
      );
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.tawtColors;
    final viewportSize = MediaQuery.sizeOf(context);
    final layoutMode = layoutModeFromSize(viewportSize);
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
          body: SafeArea(
            child: Stack(
              children: [
                Positioned.fill(
                  child: FocusLayout(
                    layoutMode: layoutMode,
                    viewportSize: viewportSize,
                    mode: ModeSelector(viewportSize: viewportSize),
                    timer: TimerDisplay(viewportSize: viewportSize),
                    cycle: CycleLine(
                      viewportSize: viewportSize,
                      layoutMode: layoutMode,
                    ),
                    controls: TimerControls(viewportSize: viewportSize),
                    task: ActiveTaskLine(
                      onOpenTasks: () => _openTasks(context, layoutMode),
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
                        onTap: () => _openSettings(context, layoutMode),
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

                // Bottom-right TAWT brand mark
                Positioned(
                  bottom: 16,
                  right: 20,
                  child: IgnorePointer(
                    child: Text(
                      AppConstants.appName,
                      style: TextStyle(
                        fontFamily: 'CourierPrime',
                        fontSize: 15,
                        letterSpacing: 5.2,
                        color: colors.textSecondary,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> showTawtPanel({
  required BuildContext context,
  required LayoutMode layoutMode,
  required WidgetBuilder builder,
}) {
  final colors = context.tawtColors;
  if (layoutMode == LayoutMode.compact) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      barrierColor: colors.scrim,
      backgroundColor: Colors.transparent,
      builder: builder,
    );
  }

  return showDialog<void>(
    context: context,
    barrierColor: colors.scrim,
    builder: (ctx) => Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: TawtFluid.modalMaxWidth(MediaQuery.sizeOf(ctx)),
          maxHeight: MediaQuery.sizeOf(ctx).height * 0.85,
        ),
        child: builder(ctx),
      ),
    ),
  );
}
