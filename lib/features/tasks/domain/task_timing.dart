import '../../../shared/services/clock.dart';
import '../../settings/domain/settings.dart';

/// Immutable timing view of a single task passed into [TaskTiming] helpers.
///
/// [focusedMs] is the authoritative accumulated focus time in milliseconds.
/// [completedSeconds] is strictly a derived compatibility projection.
final class TaskTimingEntry {
  const TaskTimingEntry({
    required this.id,
    required this.targetMinutes,
    required this.focusedMs,
  });

  final String id;
  final int targetMinutes;
  final int focusedMs;

  int get targetMs =>
      targetMinutes <= 0 ? 0 : targetMinutes * Duration.millisecondsPerMinute;

  int get normalizedFocusedMs => focusedMs < 0 ? 0 : focusedMs;

  int get completedSeconds =>
      TaskTiming.completedSecondsFromMs(normalizedFocusedMs);

  TaskTimingEntry copyWith({
    String? id,
    int? targetMinutes,
    int? focusedMs,
  }) {
    return TaskTimingEntry(
      id: id ?? this.id,
      targetMinutes: targetMinutes ?? this.targetMinutes,
      focusedMs: focusedMs ?? this.focusedMs,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is TaskTimingEntry &&
            other.id == id &&
            other.targetMinutes == targetMinutes &&
            other.focusedMs == focusedMs;
  }

  @override
  int get hashCode => Object.hash(id, targetMinutes, focusedMs);

  @override
  String toString() =>
      'TaskTimingEntry(id: $id, targetMinutes: $targetMinutes, focusedMs: $focusedMs)';
}

/// Derived timing readout for a single task under a specific global mode.
final class TaskTimingSnapshot {
  const TaskTimingSnapshot({
    required this.taskId,
    required this.mode,
    required this.autoAdvanceTask,
    required this.targetMs,
    required this.focusedMs,
    required this.remainingMs,
    required this.overtimeMs,
    required this.isExpired,
    required this.isInOvertime,
    required this.progress,
  });

  final String taskId;
  final TaskTimerMode mode;
  final bool autoAdvanceTask;
  final int targetMs;
  final int focusedMs;

  /// Remaining countdown milliseconds in [TaskTimerMode.timer], or `null` in
  /// [TaskTimerMode.stopwatch].
  final int? remainingMs;

  /// Overtime milliseconds beyond [targetMs] in `Timer + Manual` mode.
  /// Always `0` in `Timer + Auto` and `Stopwatch + Manual`.
  final int overtimeMs;

  /// Whether the task has reached or exceeded its target allocation.
  /// Always `false` in [TaskTimerMode.stopwatch].
  final bool isExpired;

  /// Whether the task is strictly past its target allocation in
  /// `Timer + Manual` mode.
  final bool isInOvertime;

  /// Clamped `0.0..1.0` progress ratio in [TaskTimerMode.timer], or `null` in
  /// [TaskTimerMode.stopwatch]. Returns `0.0` if [targetMs] is `<= 0`.
  final double? progress;

  int get completedSeconds => TaskTiming.completedSecondsFromMs(focusedMs);

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is TaskTimingSnapshot &&
            other.taskId == taskId &&
            other.mode == mode &&
            other.autoAdvanceTask == autoAdvanceTask &&
            other.targetMs == targetMs &&
            other.focusedMs == focusedMs &&
            other.remainingMs == remainingMs &&
            other.overtimeMs == overtimeMs &&
            other.isExpired == isExpired &&
            other.isInOvertime == isInOvertime &&
            other.progress == progress;
  }

  @override
  int get hashCode => Object.hash(
        taskId,
        mode,
        autoAdvanceTask,
        targetMs,
        focusedMs,
        remainingMs,
        overtimeMs,
        isExpired,
        isInOvertime,
        progress,
      );

  @override
  String toString() =>
      'TaskTimingSnapshot(taskId: $taskId, mode: $mode, autoAdvanceTask: $autoAdvanceTask, '
      'targetMs: $targetMs, focusedMs: $focusedMs, remainingMs: $remainingMs, '
      'overtimeMs: $overtimeMs, isExpired: $isExpired, isInOvertime: $isInOvertime, '
      'progress: $progress)';
}

/// Pure result of distributing elapsed focus time across an active task queue.
final class TaskTimingQueueResult {
  TaskTimingQueueResult({
    required List<TaskTimingEntry> updatedQueue,
    required List<TaskTimingEntry> completedTasks,
    required List<String> newlyExpiredTaskIds,
    required this.elapsedMs,
    required this.remainingUnassignedMs,
    required this.nextAnchorMs,
    required this.activeTaskChanged,
    required this.activeSnapshot,
  })  : updatedQueue = List<TaskTimingEntry>.unmodifiable(updatedQueue),
        completedTasks = List<TaskTimingEntry>.unmodifiable(completedTasks),
        newlyExpiredTaskIds = List<String>.unmodifiable(newlyExpiredTaskIds);

  /// Remaining active tasks in priority order (first item is current).
  final List<TaskTimingEntry> updatedQueue;

  /// Tasks completed automatically during this accounting step, in completion
  /// order. Always empty in Manual modes.
  final List<TaskTimingEntry> completedTasks;

  /// Task IDs that crossed from `< targetMs` to `>= targetMs` during this step.
  ///
  /// Suitable for one-shot expiry notifications: tasks that were already at or
  /// past [TaskTimingEntry.targetMs] before this call are not included.
  final List<String> newlyExpiredTaskIds;

  /// Non-negative elapsed milliseconds derived for this step.
  final int elapsedMs;

  /// Elapsed milliseconds that could not be assigned because the active queue
  /// was empty or became empty in `Timer + Auto` mode.
  final int remainingUnassignedMs;

  /// Anchor timestamp to persist for the next accounting step.
  ///
  /// Re-anchored to `nowMs` even when the system clock moves backwards so
  /// subsequent forward time resumes accruing immediately without losing time.
  final int nextAnchorMs;

  /// Whether the ID of the head active task changed during this step.
  final bool activeTaskChanged;

  /// Snapshot of the resulting head active task, or `null` if the queue is
  /// empty.
  final TaskTimingSnapshot? activeSnapshot;

  bool get hasActiveTask => updatedQueue.isNotEmpty;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is TaskTimingQueueResult &&
            _listEquals(other.updatedQueue, updatedQueue) &&
            _listEquals(other.completedTasks, completedTasks) &&
            _listEquals(other.newlyExpiredTaskIds, newlyExpiredTaskIds) &&
            other.elapsedMs == elapsedMs &&
            other.remainingUnassignedMs == remainingUnassignedMs &&
            other.nextAnchorMs == nextAnchorMs &&
            other.activeTaskChanged == activeTaskChanged &&
            other.activeSnapshot == activeSnapshot;
  }

  @override
  int get hashCode => Object.hash(
        Object.hashAll(updatedQueue),
        Object.hashAll(completedTasks),
        Object.hashAll(newlyExpiredTaskIds),
        elapsedMs,
        remainingUnassignedMs,
        nextAnchorMs,
        activeTaskChanged,
        activeSnapshot,
      );

  @override
  String toString() =>
      'TaskTimingQueueResult(updatedQueue: $updatedQueue, completedTasks: $completedTasks, '
      'newlyExpiredTaskIds: $newlyExpiredTaskIds, elapsedMs: $elapsedMs, '
      'remainingUnassignedMs: $remainingUnassignedMs, nextAnchorMs: $nextAnchorMs, '
      'activeTaskChanged: $activeTaskChanged, activeSnapshot: $activeSnapshot)';
}

/// Pure, side-effect-free timestamp accounting helpers for Tawt task timing.
///
/// Supports the three valid product configurations:
/// - `Timer + Auto Advance`: complete and roll over excess time through queue.
/// - `Timer + Manual`: accumulate actual focus time and overtime without
///   auto-completing; report one-shot expiry crossings.
/// - `Stopwatch + Manual`: accumulate actual focus time with no target, expiry,
///   or overtime semantics.
///
/// `Stopwatch + Auto Advance` is rejected with an [ArgumentError].
abstract final class TaskTiming {
  /// Compatibility projection of authoritative [focusedMs] into whole seconds.
  static int completedSecondsFromMs(int focusedMs) {
    return focusedMs <= 0 ? 0 : focusedMs ~/ Duration.millisecondsPerSecond;
  }

  /// Computes non-negative elapsed milliseconds from [anchorMs] to [nowMs].
  ///
  /// Returns `0` when the system clock moves backwards (`nowMs < anchorMs`).
  static int computeElapsedMs({
    required int anchorMs,
    required int nowMs,
  }) {
    final delta = nowMs - anchorMs;
    return delta > 0 ? delta : 0;
  }

  /// Rejects unsupported `(mode, autoAdvanceTask)` combinations in both debug
  /// and release builds.
  static void validateConfig({
    required TaskTimerMode mode,
    required bool autoAdvanceTask,
  }) {
    if (mode == TaskTimerMode.stopwatch && autoAdvanceTask) {
      throw ArgumentError(
        'TaskTimerMode.stopwatch cannot be combined with autoAdvanceTask == true',
      );
    }
  }

  /// Evaluates derived timing state from a task's stored [TaskTimingEntry.focusedMs].
  static TaskTimingSnapshot evaluateTask({
    required TaskTimingEntry task,
    required TaskTimerMode mode,
    required bool autoAdvanceTask,
  }) {
    validateConfig(mode: mode, autoAdvanceTask: autoAdvanceTask);
    return _buildSnapshot(
      task: task,
      focusedMs: task.normalizedFocusedMs,
      mode: mode,
      autoAdvanceTask: autoAdvanceTask,
    );
  }

  /// Projects a single task's derived timing state at [nowMs] given an active
  /// focus window starting at [anchorMs], without mutating [task].
  ///
  /// In `Timer + Auto`, the projected `focusedMs` is capped at `targetMs`
  /// (unless already above `targetMs`) to match [applyTimestamps].
  static TaskTimingSnapshot evaluateTaskAt({
    required TaskTimingEntry task,
    required TaskTimerMode mode,
    required bool autoAdvanceTask,
    required int anchorMs,
    required int nowMs,
  }) {
    validateConfig(mode: mode, autoAdvanceTask: autoAdvanceTask);
    final elapsedMs = computeElapsedMs(anchorMs: anchorMs, nowMs: nowMs);
    final baseFocusedMs = task.normalizedFocusedMs;
    final targetMs = task.targetMs;

    final int projectedFocusedMs;
    if (mode == TaskTimerMode.timer && autoAdvanceTask) {
      if (baseFocusedMs >= targetMs) {
        projectedFocusedMs = baseFocusedMs;
      } else {
        final sum = baseFocusedMs + elapsedMs;
        projectedFocusedMs = sum > targetMs ? targetMs : sum;
      }
    } else {
      projectedFocusedMs = baseFocusedMs + elapsedMs;
    }

    return _buildSnapshot(
      task: task,
      focusedMs: projectedFocusedMs,
      mode: mode,
      autoAdvanceTask: autoAdvanceTask,
    );
  }

  /// Convenience wrapper around [applyTimestamps] using a [Clock].
  static TaskTimingQueueResult applyWithClock({
    required List<TaskTimingEntry> activeQueue,
    required TaskTimerMode mode,
    required bool autoAdvanceTask,
    required int anchorMs,
    required Clock clock,
  }) {
    return applyTimestamps(
      activeQueue: activeQueue,
      mode: mode,
      autoAdvanceTask: autoAdvanceTask,
      anchorMs: anchorMs,
      nowMs: clock.nowMs(),
    );
  }

  /// Applies elapsed time between [anchorMs] and [nowMs] to [activeQueue].
  static TaskTimingQueueResult applyTimestamps({
    required List<TaskTimingEntry> activeQueue,
    required TaskTimerMode mode,
    required bool autoAdvanceTask,
    required int anchorMs,
    required int nowMs,
  }) {
    final elapsedMs = computeElapsedMs(anchorMs: anchorMs, nowMs: nowMs);
    return applyElapsedMs(
      activeQueue: activeQueue,
      mode: mode,
      autoAdvanceTask: autoAdvanceTask,
      elapsedMs: elapsedMs,
      nextAnchorMs: nowMs,
    );
  }

  /// Distributes [elapsedMs] across [activeQueue] according to [mode] and
  /// [autoAdvanceTask].
  ///
  /// Negative [elapsedMs] values are clamped to `0`.
  static TaskTimingQueueResult applyElapsedMs({
    required List<TaskTimingEntry> activeQueue,
    required TaskTimerMode mode,
    required bool autoAdvanceTask,
    required int elapsedMs,
    int nextAnchorMs = 0,
  }) {
    validateConfig(mode: mode, autoAdvanceTask: autoAdvanceTask);
    final safeElapsedMs = elapsedMs < 0 ? 0 : elapsedMs;
    final previousHeadId = activeQueue.isEmpty ? null : activeQueue.first.id;

    if (activeQueue.isEmpty) {
      return TaskTimingQueueResult(
        updatedQueue: const <TaskTimingEntry>[],
        completedTasks: const <TaskTimingEntry>[],
        newlyExpiredTaskIds: const <String>[],
        elapsedMs: safeElapsedMs,
        remainingUnassignedMs: safeElapsedMs,
        nextAnchorMs: nextAnchorMs,
        activeTaskChanged: false,
        activeSnapshot: null,
      );
    }

    if (mode == TaskTimerMode.stopwatch) {
      final head = activeQueue.first;
      final updatedHead = head.copyWith(
        focusedMs: head.normalizedFocusedMs + safeElapsedMs,
      );
      final updatedQueue = <TaskTimingEntry>[
        updatedHead,
        ...activeQueue.skip(1),
      ];
      return TaskTimingQueueResult(
        updatedQueue: updatedQueue,
        completedTasks: const <TaskTimingEntry>[],
        newlyExpiredTaskIds: const <String>[],
        elapsedMs: safeElapsedMs,
        remainingUnassignedMs: 0,
        nextAnchorMs: nextAnchorMs,
        activeTaskChanged: false,
        activeSnapshot: _buildSnapshot(
          task: updatedHead,
          focusedMs: updatedHead.normalizedFocusedMs,
          mode: mode,
          autoAdvanceTask: autoAdvanceTask,
        ),
      );
    }

    if (!autoAdvanceTask) {
      // Timer + Manual: accrue actual focus time and overtime on head task
      // without auto-completing; emit expiry strictly on the crossing edge.
      final head = activeQueue.first;
      final baseFocusedMs = head.normalizedFocusedMs;
      final nextFocusedMs = baseFocusedMs + safeElapsedMs;
      final targetMs = head.targetMs;
      final wasExpired = baseFocusedMs >= targetMs;
      final isExpired = nextFocusedMs >= targetMs;
      final updatedHead = head.copyWith(focusedMs: nextFocusedMs);
      final updatedQueue = <TaskTimingEntry>[
        updatedHead,
        ...activeQueue.skip(1),
      ];
      return TaskTimingQueueResult(
        updatedQueue: updatedQueue,
        completedTasks: const <TaskTimingEntry>[],
        newlyExpiredTaskIds:
            !wasExpired && isExpired ? <String>[head.id] : const <String>[],
        elapsedMs: safeElapsedMs,
        remainingUnassignedMs: 0,
        nextAnchorMs: nextAnchorMs,
        activeTaskChanged: false,
        activeSnapshot: _buildSnapshot(
          task: updatedHead,
          focusedMs: nextFocusedMs,
          mode: mode,
          autoAdvanceTask: autoAdvanceTask,
        ),
      );
    }

    // Timer + Auto Advance: fill each task up to targetMs, complete it, and
    // roll remaining milliseconds forward to subsequent active tasks.
    var pool = safeElapsedMs;
    final completedTasks = <TaskTimingEntry>[];
    final newlyExpiredTaskIds = <String>[];
    final remainingQueue = <TaskTimingEntry>[];

    for (var i = 0; i < activeQueue.length; i++) {
      final task = activeQueue[i];
      final baseFocusedMs = task.normalizedFocusedMs;
      final targetMs = task.targetMs;
      final neededMs = targetMs - baseFocusedMs;

      if (neededMs <= 0) {
        // Already at or past target (e.g. edited estimate or switched from
        // Manual overtime). Complete immediately without truncating actual time.
        completedTasks.add(task.copyWith(focusedMs: baseFocusedMs));
        continue;
      }

      if (pool >= neededMs) {
        final nextFocusedMs = baseFocusedMs + neededMs;
        pool -= neededMs;
        completedTasks.add(task.copyWith(focusedMs: nextFocusedMs));
        newlyExpiredTaskIds.add(task.id);
        continue;
      }

      final updatedTask = task.copyWith(focusedMs: baseFocusedMs + pool);
      pool = 0;
      remainingQueue.add(updatedTask);
      if (i + 1 < activeQueue.length) {
        remainingQueue.addAll(activeQueue.sublist(i + 1));
      }
      break;
    }

    final nextHeadId = remainingQueue.isEmpty ? null : remainingQueue.first.id;
    final activeSnapshot = remainingQueue.isEmpty
        ? null
        : _buildSnapshot(
            task: remainingQueue.first,
            focusedMs: remainingQueue.first.normalizedFocusedMs,
            mode: mode,
            autoAdvanceTask: autoAdvanceTask,
          );

    return TaskTimingQueueResult(
      updatedQueue: remainingQueue,
      completedTasks: completedTasks,
      newlyExpiredTaskIds: newlyExpiredTaskIds,
      elapsedMs: safeElapsedMs,
      remainingUnassignedMs: remainingQueue.isEmpty ? pool : 0,
      nextAnchorMs: nextAnchorMs,
      activeTaskChanged: previousHeadId != nextHeadId,
      activeSnapshot: activeSnapshot,
    );
  }

  static TaskTimingSnapshot _buildSnapshot({
    required TaskTimingEntry task,
    required int focusedMs,
    required TaskTimerMode mode,
    required bool autoAdvanceTask,
  }) {
    final safeFocusedMs = focusedMs < 0 ? 0 : focusedMs;
    final targetMs = task.targetMs;

    if (mode == TaskTimerMode.stopwatch) {
      return TaskTimingSnapshot(
        taskId: task.id,
        mode: mode,
        autoAdvanceTask: autoAdvanceTask,
        targetMs: targetMs,
        focusedMs: safeFocusedMs,
        remainingMs: null,
        overtimeMs: 0,
        isExpired: false,
        isInOvertime: false,
        progress: null,
      );
    }

    final remainingMs = safeFocusedMs >= targetMs ? 0 : targetMs - safeFocusedMs;
    final isExpired = safeFocusedMs >= targetMs;
    final overtimeMs = !autoAdvanceTask && safeFocusedMs > targetMs
        ? safeFocusedMs - targetMs
        : 0;
    final progress = targetMs <= 0
        ? 0.0
        : (safeFocusedMs / targetMs).clamp(0.0, 1.0);

    return TaskTimingSnapshot(
      taskId: task.id,
      mode: mode,
      autoAdvanceTask: autoAdvanceTask,
      targetMs: targetMs,
      focusedMs: safeFocusedMs,
      remainingMs: remainingMs,
      overtimeMs: overtimeMs,
      isExpired: isExpired,
      isInOvertime: overtimeMs > 0,
      progress: progress,
    );
  }
}

bool _listEquals<T>(List<T> a, List<T> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
