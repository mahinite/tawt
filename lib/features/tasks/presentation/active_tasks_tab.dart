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
  final FocusNode _titleFocus = FocusNode();
  final FocusNode _minutesFocus = FocusNode();
  bool _isQuickAddFocused = false;

  @override
  void initState() {
    super.initState();
    final tasksState = ref.read(tasksProvider);
    _titleController = TextEditingController(text: tasksState.draftTitle);
    _minutesController = TextEditingController(text: tasksState.draftMinutes);
    _titleFocus.addListener(_onQuickAddFocusChange);
    _minutesFocus.addListener(_onQuickAddFocusChange);
    _minutesFocus.addListener(_onMinutesFocusChange);
  }

  void _onQuickAddFocusChange() {
    final hasFocus = _titleFocus.hasFocus || _minutesFocus.hasFocus;
    if (hasFocus != _isQuickAddFocused && mounted) {
      setState(() => _isQuickAddFocused = hasFocus);
    }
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
    _titleFocus.removeListener(_onQuickAddFocusChange);
    _minutesFocus.removeListener(_onQuickAddFocusChange);
    _minutesFocus.removeListener(_onMinutesFocusChange);
    _titleFocus.dispose();
    _minutesFocus.dispose();
    _titleController.dispose();
    _minutesController.dispose();
    super.dispose();
  }

  void _unfocusQuickAdd() {
    _titleFocus.unfocus();
    _minutesFocus.unfocus();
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

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680),
        child: Column(
          children: [
            // Unified quick-add bar
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
                decoration: BoxDecoration(
                  color: colors.surface,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: _isQuickAddFocused
                        ? colors.borderStrong
                        : colors.border,
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _titleController,
                        focusNode: _titleFocus,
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
                          isDense: true,
                          filled: false,
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 10,
                          ),
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                        ),
                      ),
                    ),
                    Container(
                      width: 1,
                      height: 22,
                      margin: const EdgeInsets.symmetric(horizontal: 8),
                      color: colors.borderSubtle,
                    ),
                    SizedBox(
                      width: 54,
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
                          isDense: true,
                          filled: false,
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 10,
                          ),
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Tooltip(
                      message: 'Add task',
                      child: SizedBox(
                        width: 42,
                        height: 42,
                        child: Material(
                          color: _titleController.text.trim().isEmpty
                              ? colors.surfaceActive
                              : colors.pillActiveBackground,
                          borderRadius: BorderRadius.circular(12),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(12),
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
                    ),
                  ],
                ),
              ),
            ),

            // Task list
            Expanded(
              child: pending.isEmpty
                  ? _emptyState(colors)
                  : ReorderableListView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                      buildDefaultDragHandles: false,
                      proxyDecorator: (child, index, animation) {
                        final hasTask = index >= 0 && index < pending.length;
                        final isLast = index == pending.length - 1;
                        final bottomGap = hasTask && !isLast ? 10.0 : 0.0;
                        return AnimatedBuilder(
                          animation: animation,
                          builder: (context, _) {
                            final animValue =
                                Curves.easeInOut.transform(animation.value);
                            final scale = lerpDouble(1.0, 1.02, animValue)!;
                            final elevation = lerpDouble(0.0, 6.0, animValue)!;
                            final proxyColors = context.tawtColors;
                            return Padding(
                              padding: EdgeInsets.only(bottom: bottomGap),
                              child: Transform.scale(
                                scale: scale,
                                child: Material(
                                  color: proxyColors.surfaceElevated,
                                  surfaceTintColor: Colors.transparent,
                                  shadowColor: proxyColors.scrim,
                                  elevation: elevation,
                                  borderRadius: BorderRadius.circular(16),
                                  clipBehavior: Clip.antiAlias,
                                  child: hasTask
                                      ? TaskItem(
                                          task: pending[index],
                                          isActive: pending[index].id ==
                                              tasksState.activeTask?.id,
                                          isDragging: true,
                                          onEdit: () {},
                                          onComplete: () {},
                                          onDelete: () {},
                                        )
                                      : child,
                                ),
                              ),
                            );
                          },
                        );
                      },
                      itemCount: pending.length,
                      onReorderItem: (oldIndex, newIndex) {
                        notifier.reorderTasks(oldIndex, newIndex);
                      },
                      itemBuilder: (context, index) {
                        final task = pending[index];
                        final isLast = index == pending.length - 1;
                        return ReorderableDelayedDragStartListener(
                          key: ValueKey(task.id),
                          index: index,
                          child: Padding(
                            padding: EdgeInsets.only(bottom: isLast ? 0 : 10),
                            child: TaskItem(
                              task: task,
                              isActive: task.id == tasksState.activeTask?.id,
                              onEdit: () => _openEditPage(task),
                              onComplete: () => notifier.completeTask(task.id),
                              onDelete: () => notifier.deleteTask(task.id),
                              onMenuOpened: _unfocusQuickAdd,
                            ),
                          ),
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