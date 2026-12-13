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
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: onOpenTasks,
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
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
                            text: activeTask != null ? activeTask.title : 'none',
                            style: TextStyle(
                              fontFamily: 'Geist',
                              fontSize: 14,
                              fontWeight: activeTask != null
                                  ? FontWeight.w500
                                  : FontWeight.w400,
                              color: activeTask != null
                                  ? colors.textPrimary
                                  : colors.textFaint,
                            ),
                          ),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
              ),
              if (activeTask != null)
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
          if (activeTask != null) ...[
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
