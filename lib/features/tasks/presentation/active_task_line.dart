import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/tokens.dart';
import 'tasks_notifier.dart';

class ActiveTaskLine extends ConsumerWidget {
  const ActiveTaskLine({
    super.key,
    required this.onOpenTasks,
    this.isLandscape = false,
    this.constraints,
  });

  final VoidCallback onOpenTasks;
  final bool isLandscape;
  final BoxConstraints? constraints;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activeTask = ref.watch(tasksProvider.select((s) => s.activeTask));
    final colors = context.tawtColors;
    final hasTask = activeTask != null;

    final maxWidth = isLandscape
        ? (constraints?.maxWidth ?? 400) * 0.6
        : 360.0;

    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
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
                        padding: EdgeInsets.symmetric(
                          horizontal: isLandscape ? 12 : 14,
                          vertical: isLandscape ? 8 : 10,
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
                                      text: isLandscape ? '' : 'current task: ',
                                      style: TextStyle(
                                        fontFamily: 'Geist',
                                        fontSize: isLandscape ? 13 : 14,
                                        color: colors.textMuted,
                                      ),
                                    ),
                                    TextSpan(
                                      text: hasTask ? activeTask.title : 'none',
                                      style: TextStyle(
                                        fontFamily: 'Geist',
                                        fontSize: isLandscape ? 13 : 14,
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
                            if (!isLandscape) ...[
                              const SizedBox(width: 8),
                              Icon(
                                Icons.chevron_right_rounded,
                                size: 16,
                                color: hasTask
                                    ? colors.textSecondary
                                    : colors.textFaint,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (hasTask && !isLandscape) ...[
                const SizedBox(width: 8),
                Tooltip(
                  message: 'Mark Done',
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () => ref
                        .read(tasksProvider.notifier)
                        .completeTask(activeTask.id),
                    child: SizedBox(
                      width: 34,
                      height: 34,
                      child: Icon(
                        Icons.check_circle_outline_rounded,
                        size: 16,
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
                    width: isLandscape ? 34 : 38,
                    height: isLandscape ? 34 : 38,
                    child: Icon(
                      Icons.format_list_bulleted_rounded,
                      size: isLandscape ? 16 : 18,
                      color: colors.textSecondary,
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (hasTask && !isLandscape) ...[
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
