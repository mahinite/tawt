import 'package:flutter/foundation.dart';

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
    required this.completedSeconds,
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
  final int completedSeconds;
  final TaskStatus status;
  final int priority;
  final int createdAtMs;
  final int? completedAtMs;
  final int? updatedAtMs;
  final String? projectId;

  int get completedMinutes => completedSeconds ~/ 60;

  int get targetSeconds => targetMinutes * 60;

  double get progress {
    if (targetSeconds <= 0) return 0;
    return (completedSeconds / targetSeconds).clamp(0.0, 1.0);
  }

  int get progressPercent => (progress * 100).round();

  Task copyWith({
    String? id,
    String? title,
    int? targetMinutes,
    int? completedSeconds,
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
      completedSeconds: completedSeconds ?? this.completedSeconds,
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
    final completedMinutes = (json['completedMinutes'] as num?)?.toInt() ?? 0;
    final completedSeconds =
        (json['completedSeconds'] as num?)?.toInt() ?? (completedMinutes * 60);
    return Task(
      id: json['id'] as String,
      title: json['title'] as String? ?? '',
      targetMinutes: ((json['targetMinutes'] as num?)?.toInt() ?? 1).clamp(1, 1440),
      completedSeconds: completedSeconds < 0 ? 0 : completedSeconds,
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
            other.completedSeconds == completedSeconds &&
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
        completedSeconds,
        status,
        priority,
        createdAtMs,
        completedAtMs,
        updatedAtMs,
        projectId,
      );
}
