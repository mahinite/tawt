import 'package:flutter/foundation.dart';

import 'task_timing.dart';

enum TaskStatus {
  active('active'),
  completed('completed');

  const TaskStatus(this.id);
  final String id;

  static TaskStatus fromId(String? id) {
    return id == 'completed' ? TaskStatus.completed : TaskStatus.active;
  }
}

@immutable
class Task {
  const Task({
    required this.id,
    required this.title,
    required this.targetMinutes,
    required this.focusedMs,
    required this.status,
    required this.priority,
    required this.createdAtMs,
    this.completedAtMs,
    this.updatedAtMs,
    this.projectId,
  });

  final String id;
  final String title;
  final int targetMinutes;

  /// Authoritative accumulated focused time in milliseconds.
  final int focusedMs;
  final TaskStatus status;
  final int priority;
  final int createdAtMs;
  final int? completedAtMs;
  final int? updatedAtMs;
  final String? projectId;

  /// Compatibility projection derived strictly from [focusedMs].
  int get completedSeconds => TaskTiming.completedSecondsFromMs(focusedMs);

  int get completedMinutes => completedSeconds ~/ 60;

  int get targetSeconds => targetMinutes * 60;

  int get targetMs =>
      targetMinutes <= 0 ? 0 : targetMinutes * Duration.millisecondsPerMinute;

  double get progress {
    if (targetMs <= 0) return 0;
    return (focusedMs / targetMs).clamp(0.0, 1.0);
  }

  int get progressPercent => (progress * 100).round();

  TaskTimingEntry toTimingEntry() {
    return TaskTimingEntry(
      id: id,
      targetMinutes: targetMinutes,
      focusedMs: focusedMs,
    );
  }

  Task copyWith({
    String? id,
    String? title,
    int? targetMinutes,
    int? focusedMs,
    TaskStatus? status,
    int? priority,
    int? createdAtMs,
    int? Function()? completedAtMs,
    int? Function()? updatedAtMs,
    String? Function()? projectId,
  }) {
    return Task(
      id: id ?? this.id,
      title: title ?? this.title,
      targetMinutes: targetMinutes ?? this.targetMinutes,
      focusedMs: focusedMs != null
          ? (focusedMs < 0 ? 0 : focusedMs)
          : this.focusedMs,
      status: status ?? this.status,
      priority: priority ?? this.priority,
      createdAtMs: createdAtMs ?? this.createdAtMs,
      completedAtMs:
          completedAtMs != null ? completedAtMs() : this.completedAtMs,
      updatedAtMs: updatedAtMs != null ? updatedAtMs() : this.updatedAtMs,
      projectId: projectId != null ? projectId() : this.projectId,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'targetMinutes': targetMinutes,
        'focusedMs': focusedMs,
        'completedMinutes': completedMinutes,
        'completedSeconds': completedSeconds,
        'status': status.id,
        'priority': priority,
        'createdAt': createdAtMs,
        'completedAt': completedAtMs,
        'updatedAt': updatedAtMs,
        'projectId': projectId,
      };

  factory Task.fromJson(Map<String, dynamic> json) {
    final rawFocusedMs = json['focusedMs'];
    final int focusedMs;
    if (rawFocusedMs is num && rawFocusedMs.isFinite) {
      final parsed = rawFocusedMs.toInt();
      focusedMs = parsed < 0 ? 0 : parsed;
    } else {
      final rawMinutes = json['completedMinutes'];
      final completedMinutes =
          rawMinutes is num && rawMinutes.isFinite ? rawMinutes.toInt() : 0;
      final rawSeconds = json['completedSeconds'];
      final completedSeconds = rawSeconds is num && rawSeconds.isFinite
          ? rawSeconds.toInt()
          : (completedMinutes * 60);
      focusedMs = completedSeconds < 0
          ? 0
          : completedSeconds * Duration.millisecondsPerSecond;
    }

    final rawTargetMinutes = json['targetMinutes'];
    final targetMinutes =
        rawTargetMinutes is num && rawTargetMinutes.isFinite
            ? rawTargetMinutes.toInt().clamp(1, 1440)
            : 1;

    return Task(
      id: json['id'] as String,
      title: json['title'] as String? ?? '',
      targetMinutes: targetMinutes,
      focusedMs: focusedMs,
      status: TaskStatus.fromId(json['status'] as String?),
      priority: (json['priority'] as num?)?.toInt() ?? 0,
      createdAtMs: (json['createdAt'] as num?)?.toInt() ?? 0,
      completedAtMs: (json['completedAt'] as num?)?.toInt(),
      updatedAtMs: (json['updatedAt'] as num?)?.toInt(),
      projectId: json['projectId'] as String?,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is Task &&
            other.id == id &&
            other.title == title &&
            other.targetMinutes == targetMinutes &&
            other.focusedMs == focusedMs &&
            other.status == status &&
            other.priority == priority &&
            other.createdAtMs == createdAtMs &&
            other.completedAtMs == completedAtMs &&
            other.updatedAtMs == updatedAtMs &&
            other.projectId == projectId;
  }

  @override
  int get hashCode => Object.hash(
        id,
        title,
        targetMinutes,
        focusedMs,
        status,
        priority,
        createdAtMs,
        completedAtMs,
        updatedAtMs,
        projectId,
      );
}
