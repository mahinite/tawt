import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/tokens.dart';
import 'task_item.dart';
import 'tasks_notifier.dart';

class TaskPanel extends ConsumerStatefulWidget {
  const TaskPanel({super.key});

  @override
  ConsumerState<TaskPanel> createState() => _TaskPanelState();
}

class _TaskPanelState extends ConsumerState<TaskPanel> {
  late final TextEditingController _titleController;
  late final TextEditingController _minutesController;
  final FocusNode _minutesFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    final tasksState = ref.read(tasksProvider);
    _titleController = TextEditingController(text: tasksState.draftTitle);
    _minutesController = TextEditingController(text: tasksState.draftMinutes);
    _minutesFocus.addListener(_onMinutesFocusChange);
  }

  void _onMinutesFocusChange() {
    if (_minutesFocus.hasFocus) return;
    final parsed = int.tryParse(_minutesController.text.trim());
    final safe = (parsed == null || parsed <= 0) ? 1 : parsed;
    _minutesController.text = safe.toString();
    ref.read(tasksProvider.notifier).setDraftMinutes(safe.toString());
  }

  @override
  void dispose() {
    _minutesFocus.removeListener(_onMinutesFocusChange);
    _minutesFocus.dispose();
    _titleController.dispose();
    _minutesController.dispose();
    super.dispose();
  }

  void _submit() {
    final title = _titleController.text.trim();
    if (title.isEmpty) return;

    final parsed = int.tryParse(_minutesController.text.trim());
    final targetMinutes = (parsed == null || parsed <= 0) ? 1 : parsed;

    ref.read(tasksProvider.notifier).addTask(
          title: title,
          targetMinutes: targetMinutes,
        );
    _titleController.clear();
    _minutesController.text = ref.read(tasksProvider).draftMinutes;
  }

  @override
  Widget build(BuildContext context) {
    final tasksState = ref.watch(tasksProvider);
    final colors = context.tawtColors;
    final viewport = MediaQuery.sizeOf(context);
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final isCompact = layoutModeFromSize(viewport) == LayoutMode.compact;

    final pending = tasksState.pendingTasks;
    final completed = tasksState.completedTasks;
    final notifier = ref.read(tasksProvider.notifier);

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: Container(
        constraints: BoxConstraints(
          maxHeight: viewport.height * 0.85,
        ),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: isCompact
              ? const BorderRadius.vertical(top: Radius.circular(24))
              : BorderRadius.circular(24),
          border: Border.all(color: colors.borderStrong),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Header
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Tasks',
                    style: TextStyle(
                      fontFamily: 'Geist',
                      fontSize: 20,
                      fontWeight: FontWeight.w500,
                      color: colors.textPrimary,
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icon(Icons.close_rounded, color: colors.textMuted),
                    tooltip: 'Close',
                  ),
                ],
              ),
            ),
            Divider(height: 1, thickness: 1, color: colors.borderSubtle),

            // Task list
            Flexible(
              child: tasksState.tasks.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: 48,
                        horizontal: 24,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 56,
                            height: 56,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: colors.surfaceSubtle,
                              border: Border.all(color: colors.border),
                            ),
                            child: Icon(
                              Icons.add_rounded,
                              color: colors.textMuted,
                              size: 24,
                            ),
                          ),
                          const SizedBox(height: 14),
                          Text(
                            'No tasks yet. Create one to get started.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontFamily: 'Geist',
                              fontSize: 14,
                              color: colors.textMuted,
                            ),
                          ),
                        ],
                      ),
                    )
                  : ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.all(16),
                      children: [
                        for (var i = 0; i < pending.length; i++) ...[
                          TaskItem(
                            key: ValueKey(pending[i].id),
                            task: pending[i],
                            isActive: pending[i].id == tasksState.activeTaskId,
                            onSelect: () {
                              notifier.setActiveTask(pending[i].id);
                              Navigator.of(context).pop();
                            },
                            onComplete: () =>
                                notifier.completeTask(pending[i].id),
                            onDelete: () => notifier.deleteTask(pending[i].id),
                            onMoveUp: () => notifier.moveTaskPriority(
                              pending[i].id,
                              moveUp: true,
                            ),
                            onMoveDown: () => notifier.moveTaskPriority(
                              pending[i].id,
                              moveUp: false,
                            ),
                          ),
                          if (i < pending.length - 1) const SizedBox(height: 8),
                        ],
                        if (completed.isNotEmpty) ...[
                          if (pending.isNotEmpty) const SizedBox(height: 16),
                          Divider(
                            height: 1,
                            thickness: 1,
                            color: colors.borderSubtle,
                          ),
                          const SizedBox(height: 14),
                          Text(
                            'Completed',
                            style: TextStyle(
                              fontFamily: 'Geist',
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: colors.textFaint,
                            ),
                          ),
                          const SizedBox(height: 10),
                          for (var i = 0; i < completed.length; i++) ...[
                            TaskItem(
                              key: ValueKey(completed[i].id),
                              task: completed[i],
                              isActive: false,
                              onSelect: () {},
                              onComplete: () {},
                              onDelete: () =>
                                  notifier.deleteTask(completed[i].id),
                              onMoveUp: () => notifier.moveTaskPriority(
                                completed[i].id,
                                moveUp: true,
                              ),
                              onMoveDown: () => notifier.moveTaskPriority(
                                completed[i].id,
                                moveUp: false,
                              ),
                            ),
                            if (i < completed.length - 1)
                              const SizedBox(height: 8),
                          ],
                        ],
                      ],
                    ),
            ),

            Divider(height: 1, thickness: 1, color: colors.borderSubtle),

            // Add task form
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _titleController,
                      onChanged: notifier.setDraftTitle,
                      onSubmitted: (_) => _submit(),
                      textInputAction: TextInputAction.done,
                      style: TextStyle(
                        fontFamily: 'Geist',
                        fontSize: 14,
                        color: colors.textPrimary,
                      ),
                      decoration: const InputDecoration(
                        hintText: 'What to focus on?',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 68,
                    child: TextField(
                      controller: _minutesController,
                      focusNode: _minutesFocus,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      textAlign: TextAlign.center,
                      onChanged: notifier.setDraftMinutes,
                      onSubmitted: (_) => _submit(),
                      style: TextStyle(
                        fontFamily: 'Geist',
                        fontSize: 14,
                        fontFeatures: const [FontFeature.tabularFigures()],
                        color: colors.textPrimary,
                      ),
                      decoration: InputDecoration(
                        suffixText: 'm',
                        suffixStyle: TextStyle(
                          fontFamily: 'Geist',
                          fontSize: 13,
                          color: colors.textMuted,
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 12,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 48,
                    height: 48,
                    child: Material(
                      color: _titleController.text.trim().isEmpty
                          ? colors.surfaceActive
                          : colors.pillActiveBackground,
                      borderRadius: BorderRadius.circular(14),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: _titleController.text.trim().isEmpty
                            ? null
                            : _submit,
                        child: Icon(
                          Icons.add_rounded,
                          size: 22,
                          color: _titleController.text.trim().isEmpty
                              ? colors.textFaint
                              : colors.pillActiveText,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
