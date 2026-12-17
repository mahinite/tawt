import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/tokens.dart';
import 'active_tasks_tab.dart';
import 'completed_tasks_tab.dart';
import 'tasks_notifier.dart';

class TasksPage extends ConsumerStatefulWidget {
  const TasksPage({super.key});

  @override
  ConsumerState<TasksPage> createState() => _TasksPageState();
}

class _TasksPageState extends ConsumerState<TasksPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.tawtColors;

    return Scaffold(
      backgroundColor: colors.background,
      appBar: AppBar(
        title: Text(
          'Tasks',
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
        bottom: TabBar(
          controller: _tabController,
          indicatorColor: colors.pillActiveBackground,
          labelColor: colors.textPrimary,
          unselectedLabelColor: colors.textMuted,
          labelStyle: const TextStyle(
            fontFamily: 'Geist',
            fontWeight: FontWeight.w500,
            fontSize: 14,
          ),
          unselectedLabelStyle: const TextStyle(
            fontFamily: 'Geist',
            fontWeight: FontWeight.w500,
            fontSize: 14,
          ),
          tabs: const [
            Tab(text: 'Active'),
            Tab(text: 'Completed'),
          ],
        ),
      ),
      body: _UndoListener(
        child: TabBarView(
          controller: _tabController,
          children: const [
            ActiveTasksTab(),
            CompletedTasksTab(),
          ],
        ),
      ),
    );
  }
}

class _UndoListener extends ConsumerStatefulWidget {
  const _UndoListener({required this.child});

  final Widget child;

  @override
  ConsumerState<_UndoListener> createState() => _UndoListenerState();
}

class _UndoListenerState extends ConsumerState<_UndoListener> {
  bool _snackbarShown = false;

  @override
  Widget build(BuildContext context) {
    ref.listen<TasksState>(tasksProvider, (prev, next) {
      if (prev == null) return;
      final notifier = ref.read(tasksProvider.notifier);
      if (notifier.hasUndoRecord && !_snackbarShown) {
        _showUndoSnackBar(context, notifier);
      }
    });
    return widget.child;
  }

  void _showUndoSnackBar(BuildContext context, TasksNotifier notifier) {
    final colors = context.tawtColors;
    _snackbarShown = true;

    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Task deleted',
          style: TextStyle(
            fontFamily: 'Geist',
            color: colors.textPrimary,
          ),
        ),
        action: SnackBarAction(
          label: 'Undo',
          textColor: colors.pillActiveText,
          onPressed: () {
            notifier.undoDeletion();
            _snackbarShown = false;
            ScaffoldMessenger.of(context).hideCurrentSnackBar();
          },
        ),
        duration: const Duration(seconds: 5),
        behavior: SnackBarBehavior.floating,
        backgroundColor: colors.surfaceElevated,
        elevation: 8,
      ),
    );

    // Reset flag when snackbar is dismissed (timeout or swipe)
    Future.delayed(const Duration(seconds: 5) + const Duration(milliseconds: 100), () {
      if (mounted && _snackbarShown && !ref.read(tasksProvider.notifier).hasUndoRecord) {
        _snackbarShown = false;
      }
    });
  }
}