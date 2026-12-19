import 'package:flutter/material.dart';

import '../../../core/theme/tokens.dart';
import '../domain/task.dart';

class TaskItem extends StatelessWidget {
  const TaskItem({
    super.key,
    required this.task,
    required this.isActive,
    this.isDragging = false,
    required this.onEdit,
    required this.onComplete,
    required this.onDelete,
    this.onMenuOpened,
  });

  final Task task;
  final bool isActive;
  final bool isDragging;
  final VoidCallback onEdit;
  final VoidCallback onComplete;
  final VoidCallback onDelete;
  final VoidCallback? onMenuOpened;

  @override
  Widget build(BuildContext context) {
    final colors = context.tawtColors;
    final isCompleted = task.status == TaskStatus.completed;
    final isElevated = isActive || isDragging;

    final Color cardColor = isCompleted
        ? colors.surfaceSubtle
        : isElevated
            ? colors.surfaceElevated
            : colors.surface;
    final Color cardBorder = isCompleted
        ? colors.borderSubtle
        : isElevated
            ? colors.borderStrong
            : colors.border;

    final titleText = Text(
      task.title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontFamily: 'Geist',
        fontSize: 15,
        fontWeight: FontWeight.w500,
        height: 1.3,
        decoration: isCompleted ? TextDecoration.lineThrough : null,
        color: isCompleted ? colors.textMuted : colors.textPrimary,
      ),
    );

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: cardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              if (!isCompleted)
                Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: Icon(
                    Icons.drag_indicator_rounded,
                    size: 20,
                    color: isElevated ? colors.textSecondary : colors.textMuted,
                  ),
                ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (isCompleted)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: titleText,
                      )
                    else
                      InkWell(
                        onTap: onEdit,
                        borderRadius: BorderRadius.circular(8),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: titleText,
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
              const SizedBox(width: 4),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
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
                    style: IconButton.styleFrom(
                      minimumSize: const Size(40, 40),
                      fixedSize: const Size(40, 40),
                      padding: EdgeInsets.zero,
                    ),
                    padding: EdgeInsets.zero,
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
                    onOpened: onMenuOpened,
                    onSelected: (value) {
                      switch (value) {
                        case 'edit':
                          onEdit();
                        case 'delete':
                          onDelete();
                      }
                    },
                    itemBuilder: (_) => [
                      if (!isCompleted)
                        PopupMenuItem(
                          value: 'edit',
                          child: Text(
                            'Edit',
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
          const SizedBox(height: 12),
          SizedBox(
            height: 4,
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