import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/tokens.dart';
import 'tasks_notifier.dart';

class ActiveTaskLine extends ConsumerWidget {
  const ActiveTaskLine({super.key, required this.onOpenTasks});

  final VoidCallback onOpenTasks;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activeTask = ref.watch(tasksProvider.select((s) => s.activeTask));
    final colors = context.tawtColors;
    final hasTask = activeTask != null;

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 360),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: Semantics(
                  button: true,
                  label: hasTask
                      ? 'Current task: ${activeTask.title}, tap to change'
                      : 'No current task, tap to select',
                  child: Material(
                    color: colors.surfaceSubtle,
                    borderRadius: BorderRadius.circular(12),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: onOpenTasks,
                      hoverColor: colors.surfaceActive,
                      focusColor: colors.surfaceActive,
                      highlightColor: colors.surfaceActive,
                      splashFactory: InkRipple.splashFactory,
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 120),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: hasTask
                                ? colors.borderStrong
                                : colors.borderSubtle,
                            width: 1.5,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text.rich(
                                TextSpan(
                                  children: [
                                    TextSpan(
                                      text: 'current task: ',
                                      style: TextStyle(
                                        fontFamily: 'Geist',
                                        fontSize: 14,
                                        color: colors.textMuted,
                                      ),
                                    ),
                                    TextSpan(
                                      text: hasTask ? activeTask.title : 'none',
                                      style: TextStyle(
                                        fontFamily: 'Geist',
                                        fontSize: 14,
                                        fontWeight: hasTask
                                            ? FontWeight.w500
                                            : FontWeight.w400,
                                        color: hasTask
                                            ? colors.textPrimary
                                            : colors.textFaint,
                                      ),
                                    ),
                                  ],
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Icon(
                              Icons.chevron_right_rounded,
                              size: 18,
                              color: hasTask
                                  ? colors.textSecondary
                                  : colors.textFaint,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (hasTask) ...[
                const SizedBox(width: 8),
                Tooltip(
                  message: 'Mark Done',
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () => ref
                        .read(tasksProvider.notifier)
                        .completeTask(activeTask.id),
                    child: SizedBox(
                      width: 38,
                      height: 38,
                      child: Icon(
                        Icons.check_circle_outline_rounded,
                        size: 18,
                        color: colors.textMuted,
                      ),
                    ),
                  ),
                ),
              ],
              const SizedBox(width: 8),
              Tooltip(
                message: 'Tasks',
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: onOpenTasks,
                  child: SizedBox(
                    width: 38,
                    height: 38,
                    child: Icon(
                      Icons.format_list_bulleted_rounded,
                      size: 18,
                      color: colors.textSecondary,
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (hasTask) ...[
            const SizedBox(height: 6),
            SizedBox(
              width: 200,
              height: 2.5,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ColoredBox(color: colors.progressTrack),
                    FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: activeTask.progress,
                      child: ColoredBox(color: colors.progressFill),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
