import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/theme/tokens.dart';
import '../domain/task.dart';
import 'task_edit_page.dart';
import 'task_item.dart';
import 'tasks_notifier.dart';
import 'package:flutter/services.dart';

class ActiveTasksTab extends ConsumerStatefulWidget {
  const ActiveTasksTab({super.key});

  @override
  ConsumerState<ActiveTasksTab> createState() => _ActiveTasksTabState();
}

class _ActiveTasksTabState extends ConsumerState<ActiveTasksTab> {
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
    final safe = (parsed == null || parsed <= 0) ? 1 : parsed.clamp(
      AppConstants.minDurationMinutes,
      AppConstants.maxDurationMinutes,
    );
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
    final targetMinutes = (parsed == null || parsed <= 0)
        ? AppConstants.defaultTaskMinutes
        : parsed.clamp(
            AppConstants.minDurationMinutes,
            AppConstants.maxDurationMinutes,
          );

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
    final pending = tasksState.pendingTasks;
    final notifier = ref.read(tasksProvider.notifier);

    return Column(
      children: [
        // Quick-add form
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _titleController,
                  onChanged: notifier.setDraftTitle,
                  onSubmitted: (_) => _submit(),
                  textInputAction: TextInputAction.next,
                  style: TextStyle(
                    fontFamily: 'Geist',
                    fontSize: 14,
                    color: colors.textPrimary,
                  ),
                  decoration: InputDecoration(
                    hintText: 'What to focus on?',
                    hintStyle: TextStyle(color: colors.textFaint),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    filled: true,
                    fillColor: colors.surfaceSubtle,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: colors.border),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: colors.border),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: colors.borderStrong),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 72,
                child: TextField(
                  controller: _minutesController,
                  focusNode: _minutesFocus,
                  keyboardType: TextInputType.number,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                  ],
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
                    filled: true,
                    fillColor: colors.surfaceSubtle,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: colors.border),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: colors.border),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: colors.borderStrong),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Tooltip(
                message: 'Add task',
                child: SizedBox(
                  width: 44,
                  height: 44,
                  child: Material(
                    color: _titleController.text.trim().isEmpty
                        ? colors.surfaceActive
                        : colors.pillActiveBackground,
                    borderRadius: BorderRadius.circular(12),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: _titleController.text.trim().isEmpty ? null : _submit,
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
              ),
            ],
          ),
        ),

        // Task list
        Expanded(
          child: pending.isEmpty
              ? _emptyState(colors)
              : ReorderableListView.builder(
                  padding: const EdgeInsets.all(16),
                  buildDefaultDragHandles: false,
                  proxyDecorator: (child, index, animation) {
                    return AnimatedBuilder(
                      animation: animation,
                      builder: (context, child) {
                        final animValue =
                            Curves.easeInOut.transform(animation.value);
                        final elevation = lerpDouble(0, 4, animValue)!;
                        final proxyColors = context.tawtColors;
                        return Material(
                          color: proxyColors.background,
                          surfaceTintColor: Colors.transparent,
                          shadowColor: proxyColors.scrim,
                          elevation: elevation,
                          borderRadius: BorderRadius.circular(16),
                          clipBehavior: Clip.antiAlias,
                          child: child,
                        );
                      },
                      child: child,
                    );
                  },
                  itemCount: pending.length,
                  onReorderItem: (oldIndex, newIndex) {
                    notifier.reorderTasks(oldIndex, newIndex);
                  },
                  itemBuilder: (context, index) {
                    final task = pending[index];
                    return ReorderableDelayedDragStartListener(
                      key: ValueKey(task.id),
                      index: index,
                      child: TaskItem(
                        task: task,
                        isActive: task.id == tasksState.activeTask?.id,
                        onEdit: () => _openEditPage(task),
                        onComplete: () => notifier.completeTask(task.id),
                        onDelete: () => notifier.deleteTask(task.id),
                      ),
                    );
                  },
                ),
        ),
      ],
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
              'No active tasks. Create one to get started.',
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

  void _openEditPage(Task task) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => TaskEditPage(task: task),
      ),
    );
  }
}