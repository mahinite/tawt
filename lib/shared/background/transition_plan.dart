import 'package:flutter/foundation.dart';

import '../../core/constants/app_constants.dart';
import '../../features/timer/domain/timer_mode.dart';

/// Reason why a [TransitionPlan] terminates in its paused [TerminalPausedState].
enum TransitionPlanStopReason {
  autoStartDisabled('autoStartDisabled'),
  planExhausted('planExhausted');

  const TransitionPlanStopReason(this.id);

  final String id;

  static TransitionPlanStopReason? tryFromId(Object? raw) {
    return switch (raw) {
      'autoStartDisabled' => TransitionPlanStopReason.autoStartDisabled,
      'planExhausted' => TransitionPlanStopReason.planExhausted,
      _ => null,
    };
  }
}

/// A single contiguous runnable session segment inside a [TransitionPlan].
///
/// Contains only explicit precomputed timestamps and mode/cycle metadata so
/// native Android code never needs to reimplement Dart timer transition rules.
@immutable
final class TransitionSegment {
  const TransitionSegment({
    required this.segmentIndex,
    required this.segmentId,
    required this.mode,
    required this.cycleCount,
    required this.startMs,
    required this.endMs,
    required this.durationSeconds,
    required this.autoStartNext,
  });

  final int segmentIndex;
  final String segmentId;
  final TimerMode mode;
  final int cycleCount;
  final int startMs;
  final int endMs;
  final int durationSeconds;
  final bool autoStartNext;

  Map<String, dynamic> toJson() => {
        'segmentIndex': segmentIndex,
        'segmentId': segmentId,
        'mode': mode.id,
        'cycleCount': cycleCount,
        'startMs': startMs,
        'endMs': endMs,
        'durationSeconds': durationSeconds,
        'autoStartNext': autoStartNext,
      };

  static TransitionSegment? tryFromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;

    final segmentIndex = raw['segmentIndex'];
    if (segmentIndex is! int || segmentIndex < 0) return null;

    final segmentId = raw['segmentId'];
    if (segmentId is! String || segmentId.trim().isEmpty) return null;

    final mode = _tryParseTimerMode(raw['mode']);
    if (mode == null) return null;

    final cycleCount = raw['cycleCount'];
    if (cycleCount is! int || cycleCount < 0) return null;

    final startMs = raw['startMs'];
    if (startMs is! int || startMs < 0) return null;

    final endMs = raw['endMs'];
    if (endMs is! int || endMs < 0 || endMs <= startMs) return null;

    final durationSeconds = raw['durationSeconds'];
    if (durationSeconds is! int ||
        durationSeconds <= 0 ||
        durationSeconds > TransitionPlan.maxDurationSeconds) {
      return null;
    }

    final autoStartNext = raw['autoStartNext'];
    if (autoStartNext is! bool) return null;

    return TransitionSegment(
      segmentIndex: segmentIndex,
      segmentId: segmentId,
      mode: mode,
      cycleCount: cycleCount,
      startMs: startMs,
      endMs: endMs,
      durationSeconds: durationSeconds,
      autoStartNext: autoStartNext,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is TransitionSegment &&
            other.segmentIndex == segmentIndex &&
            other.segmentId == segmentId &&
            other.mode == mode &&
            other.cycleCount == cycleCount &&
            other.startMs == startMs &&
            other.endMs == endMs &&
            other.durationSeconds == durationSeconds &&
            other.autoStartNext == autoStartNext;
  }

  @override
  int get hashCode => Object.hash(
        segmentIndex,
        segmentId,
        mode,
        cycleCount,
        startMs,
        endMs,
        durationSeconds,
        autoStartNext,
      );

  @override
  String toString() =>
      'TransitionSegment(index: $segmentIndex, id: $segmentId, '
      'mode: ${mode.id}, cycleCount: $cycleCount, '
      'startMs: $startMs, endMs: $endMs, '
      'durationSeconds: $durationSeconds, autoStartNext: $autoStartNext)';
}

/// Exact paused next-session state reached when the final segment of a
/// [TransitionPlan] finishes.
@immutable
final class TerminalPausedState {
  const TerminalPausedState({
    required this.mode,
    required this.cycleCount,
    required this.remainingSeconds,
    required this.stopReason,
  });

  final TimerMode mode;
  final int cycleCount;
  final int remainingSeconds;
  final TransitionPlanStopReason stopReason;

  Map<String, dynamic> toJson() => {
        'mode': mode.id,
        'cycleCount': cycleCount,
        'remainingSeconds': remainingSeconds,
        'stopReason': stopReason.id,
      };

  static TerminalPausedState? tryFromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;

    final mode = _tryParseTimerMode(raw['mode']);
    if (mode == null) return null;

    final cycleCount = raw['cycleCount'];
    if (cycleCount is! int || cycleCount < 0) return null;

    final remainingSeconds = raw['remainingSeconds'];
    if (remainingSeconds is! int ||
        remainingSeconds <= 0 ||
        remainingSeconds > TransitionPlan.maxDurationSeconds) {
      return null;
    }

    final stopReason = TransitionPlanStopReason.tryFromId(raw['stopReason']);
    if (stopReason == null) return null;

    return TerminalPausedState(
      mode: mode,
      cycleCount: cycleCount,
      remainingSeconds: remainingSeconds,
      stopReason: stopReason,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is TerminalPausedState &&
            other.mode == mode &&
            other.cycleCount == cycleCount &&
            other.remainingSeconds == remainingSeconds &&
            other.stopReason == stopReason;
  }

  @override
  int get hashCode => Object.hash(mode, cycleCount, remainingSeconds, stopReason);

  @override
  String toString() =>
      'TerminalPausedState(mode: ${mode.id}, cycleCount: $cycleCount, '
      'remainingSeconds: $remainingSeconds, stopReason: ${stopReason.id})';
}

/// Immutable, versioned Dart-precomputed sequence of future timer transitions.
///
/// Dart remains the sole authority for mode, cycle, duration, and auto-start
/// rules. Native code may execute only the explicit [segments] and final
/// [terminalState] carried by a validated plan.
@immutable
final class TransitionPlan {
  TransitionPlan({
    this.schemaVersion = currentSchemaVersion,
    required this.planId,
    required this.planGeneration,
    required this.createdAtMs,
    required this.sourceAggregateRevision,
    required this.soundEnabled,
    required List<TransitionSegment> segments,
    required this.terminalState,
  }) : segments = List<TransitionSegment>.unmodifiable(segments);

  static const int currentSchemaVersion = 1;
  static const int maxHorizonMs = 24 * Duration.millisecondsPerHour;
  static const int maxSegments = 128;
  static const int maxDurationSeconds = AppConstants.maxDurationMinutes * 60;

  final int schemaVersion;
  final String planId;
  final int planGeneration;
  final int createdAtMs;
  final int sourceAggregateRevision;
  final bool soundEnabled;
  final List<TransitionSegment> segments;
  final TerminalPausedState terminalState;

  Map<String, dynamic> toJson() => {
        'schemaVersion': schemaVersion,
        'planId': planId,
        'planGeneration': planGeneration,
        'createdAtMs': createdAtMs,
        'sourceAggregateRevision': sourceAggregateRevision,
        'soundEnabled': soundEnabled,
        'segments': segments.map((s) => s.toJson()).toList(growable: false),
        'terminalState': terminalState.toJson(),
      };

  /// Returns a validation error description when [plan] violates any structural,
  /// timestamp, duration, ordering, or transition invariant, or `null` if valid.
  static String? validate(TransitionPlan plan) {
    if (plan.schemaVersion != currentSchemaVersion) {
      return 'Unsupported schemaVersion: ${plan.schemaVersion}';
    }
    if (plan.planId.trim().isEmpty) {
      return 'planId must be non-empty';
    }
    if (plan.planGeneration < 0) {
      return 'planGeneration must be non-negative';
    }
    if (plan.createdAtMs < 0) {
      return 'createdAtMs must be non-negative';
    }
    if (plan.sourceAggregateRevision < 0) {
      return 'sourceAggregateRevision must be non-negative';
    }
    if (plan.segments.isEmpty) {
      return 'segments must be non-empty';
    }
    if (plan.segments.length > maxSegments) {
      return 'segments length exceeds maxSegments ($maxSegments)';
    }

    final seenIds = <String>{};
    for (var i = 0; i < plan.segments.length; i++) {
      final segment = plan.segments[i];
      if (segment.segmentIndex != i) {
        return 'segmentIndex mismatch at index $i: ${segment.segmentIndex}';
      }
      if (segment.segmentId.trim().isEmpty) {
        return 'segmentId must be non-empty at index $i';
      }
      if (!seenIds.add(segment.segmentId)) {
        return 'Duplicate segmentId: ${segment.segmentId}';
      }
      if (segment.cycleCount < 0) {
        return 'cycleCount must be non-negative at index $i';
      }
      if (segment.startMs < 0 || segment.endMs < 0) {
        return 'Segment timestamps must be non-negative at index $i';
      }
      if (segment.endMs <= segment.startMs) {
        return 'endMs must be > startMs at index $i';
      }
      if (segment.durationSeconds <= 0 ||
          segment.durationSeconds > maxDurationSeconds) {
        return 'durationSeconds out of range at index $i: '
            '${segment.durationSeconds}';
      }

      final expectedSpanMs =
          segment.durationSeconds * Duration.millisecondsPerSecond;
      final actualSpanMs = segment.endMs - segment.startMs;
      if (actualSpanMs != expectedSpanMs) {
        return 'Duration/timestamp mismatch at index $i: '
            'span=${actualSpanMs}ms, expected=${expectedSpanMs}ms';
      }

      if (i > 0) {
        final prev = plan.segments[i - 1];
        if (segment.startMs != prev.endMs) {
          return 'Non-contiguous timestamps between index ${i - 1} and $i';
        }
        final transitionError = _validateTransitionPair(
          fromMode: prev.mode,
          fromCycleCount: prev.cycleCount,
          toMode: segment.mode,
          toCycleCount: segment.cycleCount,
          label: 'segment ${i - 1} -> $i',
        );
        if (transitionError != null) {
          return transitionError;
        }
      }

      final isLast = i == plan.segments.length - 1;
      if (!isLast && !segment.autoStartNext) {
        return 'Non-final segment $i must have autoStartNext == true';
      }
      if (isLast && segment.autoStartNext) {
        return 'Final segment $i must have autoStartNext == false';
      }
    }

    final horizonSpanMs = plan.segments.last.endMs - plan.segments.first.startMs;
    if (horizonSpanMs > maxHorizonMs) {
      return 'Plan horizon exceeds maxHorizonMs ($maxHorizonMs ms)';
    }

    final terminal = plan.terminalState;
    if (terminal.cycleCount < 0) {
      return 'terminalState.cycleCount must be non-negative';
    }
    if (terminal.remainingSeconds <= 0 ||
        terminal.remainingSeconds > maxDurationSeconds) {
      return 'terminalState.remainingSeconds out of range: '
          '${terminal.remainingSeconds}';
    }
    if (terminal.stopReason == TransitionPlanStopReason.autoStartDisabled &&
        plan.segments.length != 1) {
      return 'autoStartDisabled requires exactly 1 segment, '
          'got ${plan.segments.length}';
    }

    final last = plan.segments.last;
    final terminalTransitionError = _validateTransitionPair(
      fromMode: last.mode,
      fromCycleCount: last.cycleCount,
      toMode: terminal.mode,
      toCycleCount: terminal.cycleCount,
      label: 'final segment -> terminalState',
    );
    if (terminalTransitionError != null) {
      return terminalTransitionError;
    }

    return null;
  }

  /// Strictly parses and validates a serialized [TransitionPlan] JSON object.
  ///
  /// Returns `null` for unsupported schema versions, missing or wrong-typed
  /// fields, invalid enums, or any invariant violation.
  static TransitionPlan? tryFromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;

    final schemaVersion = raw['schemaVersion'];
    if (schemaVersion is! int || schemaVersion != currentSchemaVersion) {
      return null;
    }

    final planId = raw['planId'];
    if (planId is! String || planId.trim().isEmpty) return null;

    final planGeneration = raw['planGeneration'];
    if (planGeneration is! int || planGeneration < 0) return null;

    final createdAtMs = raw['createdAtMs'];
    if (createdAtMs is! int || createdAtMs < 0) return null;

    final sourceAggregateRevision = raw['sourceAggregateRevision'];
    if (sourceAggregateRevision is! int || sourceAggregateRevision < 0) {
      return null;
    }

    final soundEnabled = raw['soundEnabled'];
    if (soundEnabled is! bool) return null;

    final rawSegments = raw['segments'];
    if (rawSegments is! List || rawSegments.isEmpty) return null;

    final parsedSegments = <TransitionSegment>[];
    for (final item in rawSegments) {
      final segment = TransitionSegment.tryFromJson(item);
      if (segment == null) return null;
      parsedSegments.add(segment);
    }

    final terminalState = TerminalPausedState.tryFromJson(raw['terminalState']);
    if (terminalState == null) return null;

    final candidate = TransitionPlan(
      schemaVersion: schemaVersion,
      planId: planId,
      planGeneration: planGeneration,
      createdAtMs: createdAtMs,
      sourceAggregateRevision: sourceAggregateRevision,
      soundEnabled: soundEnabled,
      segments: parsedSegments,
      terminalState: terminalState,
    );

    if (validate(candidate) != null) return null;
    return candidate;
  }

  static String? _validateTransitionPair({
    required TimerMode fromMode,
    required int fromCycleCount,
    required TimerMode toMode,
    required int toCycleCount,
    required String label,
  }) {
    if (fromMode == TimerMode.pomodoro) {
      if (toMode == TimerMode.pomodoro) {
        return 'Invalid mode transition ($label): pomodoro -> pomodoro';
      }
      if (toCycleCount != fromCycleCount) {
        return 'Invalid cycleCount transition ($label): '
            'expected $fromCycleCount, got $toCycleCount';
      }
      return null;
    }

    if (toMode != TimerMode.pomodoro) {
      return 'Invalid mode transition ($label): ${fromMode.id} -> ${toMode.id}';
    }
    if (toCycleCount != fromCycleCount + 1) {
      return 'Invalid cycleCount transition ($label): '
          'expected ${fromCycleCount + 1}, got $toCycleCount';
    }
    return null;
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is TransitionPlan &&
            other.schemaVersion == schemaVersion &&
            other.planId == planId &&
            other.planGeneration == planGeneration &&
            other.createdAtMs == createdAtMs &&
            other.sourceAggregateRevision == sourceAggregateRevision &&
            other.soundEnabled == soundEnabled &&
            _listEquals(other.segments, segments) &&
            other.terminalState == terminalState;
  }

  @override
  int get hashCode => Object.hash(
        schemaVersion,
        planId,
        planGeneration,
        createdAtMs,
        sourceAggregateRevision,
        soundEnabled,
        Object.hashAll(segments),
        terminalState,
      );

  @override
  String toString() =>
      'TransitionPlan(schemaVersion: $schemaVersion, planId: $planId, '
      'planGeneration: $planGeneration, createdAtMs: $createdAtMs, '
      'sourceAggregateRevision: $sourceAggregateRevision, '
      'soundEnabled: $soundEnabled, segments: ${segments.length}, '
      'terminalState: $terminalState)';
}

TimerMode? _tryParseTimerMode(Object? raw) {
  return switch (raw) {
    'pomodoro' => TimerMode.pomodoro,
    'shortBreak' => TimerMode.shortBreak,
    'longBreak' => TimerMode.longBreak,
    _ => null,
  };
}

bool _listEquals<T>(List<T> a, List<T> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
