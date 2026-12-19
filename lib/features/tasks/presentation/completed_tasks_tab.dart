import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/tokens.dart';
import 'task_item.dart';
import 'tasks_notifier.dart';

class CompletedTasksTab extends ConsumerWidget {
  const CompletedTasksTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tasksState = ref.watch(tasksProvider);
    final colors = context.tawtColors;
    final completed = tasksState.completedTasks;
    final notifier = ref.read(tasksProvider.notifier);

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680),
        child: Column(
          children: [
            if (completed.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton.icon(
                      onPressed: () =>
                          _showDeleteAllConfirmation(context, notifier),
                      icon: Icon(
                        Icons.delete_sweep_rounded,
                        size: 18,
                        color: colors.destructive,
                      ),
                      label: Text(
                        'Delete All',
                        style: TextStyle(
                          fontFamily: 'Geist',
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                          color: colors.destructive,
                        ),
                      ),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: completed.isEmpty
                  ? _emptyState(colors)
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                      itemCount: completed.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 10),
                      itemBuilder: (context, index) {
                        final task = completed[index];
                        return TaskItem(
                          key: ValueKey(task.id),
                          task: task,
                          isActive: false,
                          onEdit: () {},
                          onComplete: () {},
                          onDelete: () => notifier.deleteTask(task.id),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _emptyState(TawtColors colors) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: colors.surface,
                border: Border.all(color: colors.border),
              ),
              child: Icon(
                Icons.check_circle_outline_rounded,
                color: colors.textMuted,
                size: 24,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'No completed tasks yet.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: 'Geist',
                fontSize: 14,
                color: colors.textMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showDeleteAllConfirmation(
    BuildContext context,
    TasksNotifier notifier,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete all completed tasks?'),
        content: const Text(
          'This action cannot be undone. All completed tasks will be permanently removed.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete All'),
          ),
        ],
      ),
    );

    if (confirmed == true && context.mounted) {
      notifier.deleteAllCompleted();
    }
  }
}