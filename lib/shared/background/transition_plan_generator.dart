import '../../features/settings/domain/settings.dart';
import '../../features/timer/domain/timer_engine.dart';
import '../../features/timer/domain/timer_mode.dart';
import '../../features/timer/domain/timer_state.dart';
import 'transition_plan.dart';

/// Pure Dart generator that precomputes bounded [TransitionPlan] instances from
/// a running [TimerState] using [TimerEngine]'s existing transition helpers.
///
/// Uses a single unified [autoStartNextSession] flag rather than separate
/// break/pomodoro auto-start preferences. Does not modify [Settings] or
/// [TimerEngine].
abstract final class TransitionPlanGenerator {
  static TransitionPlan generate({
    required TimerState runningState,
    required Settings settings,
    required bool autoStartNextSession,
    required String planId,
    required int planGeneration,
    required int createdAtMs,
    required int sourceAggregateRevision,
    int maxHorizonMs = TransitionPlan.maxHorizonMs,
    int maxSegments = TransitionPlan.maxSegments,
  }) {
    if (!runningState.running) {
      throw ArgumentError.value(
        runningState.running,
        'runningState.running',
        'Cannot generate a TransitionPlan from a paused TimerState',
      );
    }
    final firstStartMs = runningState.startTimestampMs;
    final firstEndMs = runningState.endTimestampMs;
    if (firstStartMs == null || firstEndMs == null) {
      throw ArgumentError(
        'runningState must have non-null startTimestampMs and endTimestampMs',
      );
    }
    if (firstStartMs < 0 || firstEndMs <= firstStartMs) {
      throw ArgumentError(
        'runningState timestamps must satisfy 0 <= startTimestampMs < endTimestampMs',
      );
    }
    final firstSpanMs = firstEndMs - firstStartMs;
    if (firstSpanMs % Duration.millisecondsPerSecond != 0) {
      throw ArgumentError(
        'runningState session span must be a whole number of seconds',
      );
    }
    final firstDurationSeconds = firstSpanMs ~/ Duration.millisecondsPerSecond;
    if (firstDurationSeconds <= 0 ||
        firstDurationSeconds > TransitionPlan.maxDurationSeconds) {
      throw ArgumentError.value(
        firstDurationSeconds,
        'runningState',
        'First segment duration must be in 1..${TransitionPlan.maxDurationSeconds}s',
      );
    }
    if (runningState.cycleCount < 0) {
      throw ArgumentError.value(
        runningState.cycleCount,
        'runningState.cycleCount',
        'cycleCount must be non-negative',
      );
    }
    if (planId.trim().isEmpty) {
      throw ArgumentError.value(planId, 'planId', 'planId must be non-empty');
    }
    if (planGeneration < 0) {
      throw ArgumentError.value(
        planGeneration,
        'planGeneration',
        'planGeneration must be non-negative',
      );
    }
    if (createdAtMs < 0) {
      throw ArgumentError.value(
        createdAtMs,
        'createdAtMs',
        'createdAtMs must be non-negative',
      );
    }
    if (firstEndMs <= createdAtMs) {
      throw ArgumentError(
        'Cannot generate a TransitionPlan for an expired running session: '
        'endTimestampMs ($firstEndMs) must be > createdAtMs ($createdAtMs)',
      );
    }
    if (sourceAggregateRevision < 0) {
      throw ArgumentError.value(
        sourceAggregateRevision,
        'sourceAggregateRevision',
        'sourceAggregateRevision must be non-negative',
      );
    }
    if (maxHorizonMs <= 0 || maxHorizonMs > TransitionPlan.maxHorizonMs) {
      throw ArgumentError.value(
        maxHorizonMs,
        'maxHorizonMs',
        'maxHorizonMs must be in 1..${TransitionPlan.maxHorizonMs}',
      );
    }
    if (maxSegments < 1 || maxSegments > TransitionPlan.maxSegments) {
      throw ArgumentError.value(
        maxSegments,
        'maxSegments',
        'maxSegments must be in 1..${TransitionPlan.maxSegments}',
      );
    }
    if (firstSpanMs > maxHorizonMs) {
      throw ArgumentError(
        'First segment span (${firstSpanMs}ms) exceeds maxHorizonMs (${maxHorizonMs}ms)',
      );
    }

    final horizonEndMs = firstStartMs + maxHorizonMs;
    final drafts = <_DraftSegment>[
      _DraftSegment(
        mode: runningState.mode,
        cycleCount: runningState.cycleCount,
        startMs: firstStartMs,
        endMs: firstEndMs,
        durationSeconds: firstDurationSeconds,
      ),
    ];

    if (autoStartNextSession) {
      while (drafts.length < maxSegments) {
        final current = drafts.last;
        final next = _nextSessionFor(current, settings);
        final nextStartMs = current.endMs;
        final nextEndMs =
            nextStartMs + next.durationSeconds * Duration.millisecondsPerSecond;

        if (nextEndMs > horizonEndMs) {
          break;
        }

        drafts.add(
          _DraftSegment(
            mode: next.mode,
            cycleCount: next.cycleCount,
            startMs: nextStartMs,
            endMs: nextEndMs,
            durationSeconds: next.durationSeconds,
          ),
        );
      }
    }

    final segments = List<TransitionSegment>.generate(
      drafts.length,
      (index) {
        final draft = drafts[index];
        return TransitionSegment(
          segmentIndex: index,
          segmentId: '$planId:$index',
          mode: draft.mode,
          cycleCount: draft.cycleCount,
          startMs: draft.startMs,
          endMs: draft.endMs,
          durationSeconds: draft.durationSeconds,
          autoStartNext: index < drafts.length - 1,
        );
      },
      growable: false,
    );

    final terminalNext = _nextSessionFor(drafts.last, settings);
    final terminalState = TerminalPausedState(
      mode: terminalNext.mode,
      cycleCount: terminalNext.cycleCount,
      remainingSeconds: terminalNext.durationSeconds,
      stopReason: autoStartNextSession
          ? TransitionPlanStopReason.planExhausted
          : TransitionPlanStopReason.autoStartDisabled,
    );

    final plan = TransitionPlan(
      schemaVersion: TransitionPlan.currentSchemaVersion,
      planId: planId,
      planGeneration: planGeneration,
      createdAtMs: createdAtMs,
      sourceAggregateRevision: sourceAggregateRevision,
      soundEnabled: settings.soundEnabled,
      segments: segments,
      terminalState: terminalState,
    );

    final validationError = TransitionPlan.validate(plan);
    if (validationError != null) {
      throw StateError('Generated invalid TransitionPlan: $validationError');
    }

    return plan;
  }

  static ({TimerMode mode, int cycleCount, int durationSeconds}) _nextSessionFor(
    _DraftSegment current,
    Settings settings,
  ) {
    final probeState = TimerState(
      mode: current.mode,
      remainingSeconds: 0,
      running: false,
      cycleCount: current.cycleCount,
    );
    final nextMode = TimerEngine.nextModeFor(probeState, settings);
    final nextCycleCount = current.mode == TimerMode.pomodoro
        ? current.cycleCount
        : current.cycleCount + 1;
    final nextDurationSeconds =
        TimerEngine.durationMinutesFor(nextMode, settings) * 60;

    return (
      mode: nextMode,
      cycleCount: nextCycleCount,
      durationSeconds: nextDurationSeconds,
    );
  }
}

final class _DraftSegment {
  const _DraftSegment({
    required this.mode,
    required this.cycleCount,
    required this.startMs,
    required this.endMs,
    required this.durationSeconds,
  });

  final TimerMode mode;
  final int cycleCount;
  final int startMs;
  final int endMs;
  final int durationSeconds;
}
