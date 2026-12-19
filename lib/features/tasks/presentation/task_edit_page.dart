import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/theme/tokens.dart';
import '../domain/task.dart';
import 'tasks_notifier.dart';

class TaskEditPage extends ConsumerStatefulWidget {
  const TaskEditPage({super.key, required this.task});

  final Task task;

  @override
  ConsumerState<TaskEditPage> createState() => _TaskEditPageState();
}

class _TaskEditPageState extends ConsumerState<TaskEditPage> {
  late final TextEditingController _titleController;
  late final TextEditingController _minutesController;
  final FocusNode _minutesFocus = FocusNode();
  late bool _canSave;

  @override
  void initState() {
    super.initState();
    _titleController = TextEditingController(text: widget.task.title);
    _minutesController = TextEditingController(
      text: widget.task.targetMinutes.toString(),
    );
    _canSave = _titleController.text.trim().isNotEmpty;
    _titleController.addListener(_onTitleChanged);
  }

  void _onTitleChanged() {
    final canSave = _titleController.text.trim().isNotEmpty;
    if (canSave != _canSave) {
      setState(() => _canSave = canSave);
    }
  }

  @override
  void dispose() {
    _titleController.removeListener(_onTitleChanged);
    _minutesFocus.dispose();
    _titleController.dispose();
    _minutesController.dispose();
    super.dispose();
  }

  void _save() {
    final title = _titleController.text.trim();
    if (title.isEmpty) return;

    final parsed = int.tryParse(_minutesController.text.trim());
    final targetMinutes = (parsed == null || parsed <= 0)
        ? AppConstants.defaultTaskMinutes
        : parsed.clamp(
            AppConstants.minDurationMinutes,
            AppConstants.maxDurationMinutes,
          );

    ref.read(tasksProvider.notifier).editTask(
          widget.task.id,
          title,
          targetMinutes,
        );
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.tawtColors;

    return Scaffold(
      backgroundColor: colors.background,
      appBar: AppBar(
        title: Text(
          'Edit Task',
          style: TextStyle(
            fontFamily: 'Geist',
            fontWeight: FontWeight.w500,
            color: colors.textPrimary,
          ),
        ),
        backgroundColor: colors.background,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_rounded, color: colors.textPrimary),
          onPressed: () => Navigator.of(context).pop(),
        ),
        actions: [
          TextButton(
            onPressed: _canSave ? _save : null,
            child: Text(
              'Save',
              style: TextStyle(
                fontFamily: 'Geist',
                fontSize: 14,
                fontWeight: FontWeight.w500,
                color: _canSave
                    ? colors.pillActiveBackground
                    : colors.textFaint,
              ),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _titleController,
                textInputAction: TextInputAction.next,
                style: TextStyle(
                  fontFamily: 'Geist',
                  fontSize: 16,
                  color: colors.textPrimary,
                ),
                decoration: InputDecoration(
                  labelText: 'Task name',
                  labelStyle: TextStyle(
                    fontFamily: 'Geist',
                    color: colors.textMuted,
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
              const SizedBox(height: 20),
              TextField(
                controller: _minutesController,
                focusNode: _minutesFocus,
                keyboardType: TextInputType.number,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                ],
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: 'Geist',
                  fontSize: 16,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: colors.textPrimary,
                ),
                decoration: InputDecoration(
                  labelText: 'Allocated duration (minutes)',
                  labelStyle: TextStyle(
                    fontFamily: 'Geist',
                    color: colors.textMuted,
                  ),
                  suffixText: 'min',
                  suffixStyle: TextStyle(
                    fontFamily: 'Geist',
                    fontSize: 14,
                    color: colors.textMuted,
                  ),
                  filled: true,
                  fillColor: colors.surfaceSubtle,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 14,
                  ),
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
            ],
          ),
        ),
      ),
    );
  }
}