import 'package:flutter/material.dart';

import '../../../core/theme/tokens.dart';
import '../domain/task.dart';

class TaskItem extends StatelessWidget {
  const TaskItem({
    super.key,
    required this.task,
    required this.isActive,
    required this.onSelect,
    required this.onComplete,
    required this.onDelete,
    required this.onMoveUp,
    required this.onMoveDown,
  });

  final Task task;
  final bool isActive;
  final VoidCallback onSelect;
  final VoidCallback onComplete;
  final VoidCallback onDelete;
  final VoidCallback onMoveUp;
  final VoidCallback onMoveDown;

  @override
  Widget build(BuildContext context) {
    final colors = context.tawtColors;
    final isCompleted = task.status == TaskStatus.completed;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isActive ? colors.surfaceActive : colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isActive ? colors.borderStrong : colors.borderSubtle,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      task.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: 'Geist',
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        decoration:
                            isCompleted ? TextDecoration.lineThrough : null,
                        color:
                            isCompleted ? colors.textFaint : colors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${task.completedMinutes} / ${task.targetMinutes} min',
                      style: TextStyle(
                        fontFamily: 'Geist',
                        fontSize: 12.5,
                        fontFeatures: const [FontFeature.tabularFigures()],
                        color: colors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!isCompleted && !isActive)
                    Tooltip(
                      message: 'Select Task',
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: onSelect,
                        child: SizedBox(
                          width: 40,
                          height: 40,
                          child: Icon(
                            Icons.play_circle_outline_rounded,
                            size: 20,
                            color: colors.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  if (!isCompleted)
                    Tooltip(
                      message: 'Mark Done',
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: onComplete,
                        child: SizedBox(
                          width: 40,
                          height: 40,
                          child: Icon(
                            Icons.check_circle_outline_rounded,
                            size: 20,
                            color: colors.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  PopupMenuButton<String>(
                    icon: Icon(
                      Icons.more_horiz_rounded,
                      size: 20,
                      color: colors.textMuted,
                    ),
                    color: colors.surfaceElevated,
                    elevation: 2,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(color: colors.border),
                    ),
                    onSelected: (value) {
                      switch (value) {
                        case 'up':
                          onMoveUp();
                        case 'down':
                          onMoveDown();
                        case 'delete':
                          onDelete();
                      }
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: 'up',
                        child: Text(
                          'Move Up',
                          style: TextStyle(color: colors.textPrimary),
                        ),
                      ),
                      PopupMenuItem(
                        value: 'down',
                        child: Text(
                          'Move Down',
                          style: TextStyle(color: colors.textPrimary),
                        ),
                      ),
                      PopupMenuItem(
                        value: 'delete',
                        child: Text(
                          'Delete',
                          style: TextStyle(color: colors.destructive),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 3,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ColoredBox(color: colors.progressTrack),
                  FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: task.progress,
                    child: ColoredBox(
                      color: isCompleted
                          ? colors.textFaint
                          : colors.progressFill,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
