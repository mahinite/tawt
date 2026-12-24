import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../features/settings/domain/settings.dart';
import '../../features/timer/domain/timer_mode.dart';
import '../background/native_event_record.dart';
import 'app_state_recovery.dart';
import 'persisted_app_state.dart';

/// Outcome classification for a single event processed by [NativeEventReplayer].
enum NativeEventDisposition {
  /// Applied to timer state, task state, and/or active-plan generation closure.
  applied,

  /// Strictly diagnostic (`transitionExecuted`); zero domain or generation
  /// mutation, applicable watermarks advanced.
  diagnosticOnly,

  /// Already consumed in both task and timer domains (`eventSeq <= both watermarks`).
  skippedAlreadyApplied,

  /// Consumed without timer/task mutation because the event was stale,
  /// cancelled, post-pause, later-segment, or mismatched on exact identity/time.
  skippedUnmatchedOrStale,

  /// Rejected without state mutation or watermark advancement due to an invalid
  /// event envelope (e.g., unsupported schema version, `eventSeq < 1`, blank
  /// `eventId`, or negative `occurredAtMs`).
  skippedInvalidEvent,
}

/// Per-event audit record emitted by [NativeEventReplayer].
@immutable
final class NativeEventReplayEntry {
  const NativeEventReplayEntry({
    required this.eventSeq,
    required this.eventId,
    required this.type,
    required this.disposition,
    required this.appliedTaskDomain,
    required this.appliedTimerDomain,
    this.cutoffMs,
    this.reason,
  });

  final int eventSeq;
  final String eventId;
  final NativeEventType type;
  final NativeEventDisposition disposition;
  final bool appliedTaskDomain;
  final bool appliedTimerDomain;
  final int? cutoffMs;
  final String? reason;
}

/// Pure result of replaying a batch of native journal events against a v3
/// [PersistedAppState].
///
/// Never performs storage I/O or native journal acknowledgement. Callers must
/// durably persist [state] before considering acknowledging through
/// [ackableEventSeq].
@immutable
final class NativeEventReplayResult {
  NativeEventReplayResult({
    required this.state,
    required this.changed,
    required this.didApplyStateEvent,
    required this.appliedConservativePause,
    required this.effectiveCutoffMs,
    required List<String> newlyExpiredTaskIds,
    required List<NativeEventRecord> diagnosticEvents,
    required List<NativeEventReplayEntry> entries,
    this.observedNativePlanGeneration,
  })  : newlyExpiredTaskIds = List<String>.unmodifiable(newlyExpiredTaskIds),
        diagnosticEvents = List<NativeEventRecord>.unmodifiable(diagnosticEvents),
        entries = List<NativeEventReplayEntry>.unmodifiable(entries);

  final PersistedAppState state;
  final bool changed;
  final bool didApplyStateEvent;
  final bool appliedConservativePause;
  final int? effectiveCutoffMs;
  final List<String> newlyExpiredTaskIds;
  final List<NativeEventRecord> diagnosticEvents;
  final List<NativeEventReplayEntry> entries;
  final int? observedNativePlanGeneration;

  /// Highest event sequence durably represented in both task and timer domains
  /// on [state]. Never acknowledge past this value.
  int get ackableEventSeq => state.ackableEventSeq;
}

/// Pure, deterministic Dart replayer for Stage B [NativeEventRecord] sequences
/// against a v3 [PersistedAppState].
///
/// Guarantees:
/// - Processes events strictly in ascending `eventSeq` order.
/// - Evaluates task (`s > lastTaskEventSeq`) and timer (`s > lastTimerEventSeq`)
///   domains independently and advances applicable watermarks for every
///   consumed event (including diagnostic, stale, unmatched, and duplicate).
/// - Treats `transitionExecuted` as strictly diagnostic-only.
/// - Applies deterministic boundaries (`boundaryReached`, `planExhausted`) only
///   under [isExactActiveSegmentBoundary] without clamping `scheduledAtMs`.
/// - Closes matching `activePlanGeneration` safely on `planExhausted` without
///   jumping the timer to a later segment's mode or cycle count.
/// - Clamps mid-segment interruption events strictly to
///   `[sessionStartMs, sessionEndMs]`, sharing one cutoff between timer and task
///   accounting.
/// - Never reads live [Settings] to invent timer transitions or durations, and
///   never acknowledges or mutates native journal state.
abstract final class NativeEventReplayer {
  /// Returns `true` iff [event] carries a complete, Stage B–valid deterministic
  /// identity (`planId`, `planGeneration`, `segmentId`, `segmentIndex`,
  /// `expectedMode`, `expectedCycleCount`, `scheduledAtMs`).
  ///
  /// Trust boundary: `PersistedAppState` v3 intentionally does not store
  /// `planId` or `finalSegmentIndex`. Dart therefore does **not** independently
  /// validate `planId` equality or `segmentIndex == finalSegmentIndex` when a
  /// `planExhausted` event arrives after segment 0 has paused. Instead, Dart
  /// enforces Stage B's structural field bounds here and relies on Stage B's
  /// append-time `AcceptedPlanState.applyEvent` guarantee
  /// (`NativeEventModels.kt:414-440`) that `planExhausted` was accepted only
  /// when `planId` matched the registered plan, `segmentIndex == finalSegmentIndex`,
  /// `lastAcceptedBoundarySegmentIndex == finalSegmentIndex`, and
  /// `planExhaustedAccepted == false`.
  static bool hasValidDeterministicIdentity(NativeEventRecord event) {
    if (!event.type.isDeterministicPlanEvent) return false;
    final planId = event.planId;
    final planGeneration = event.planGeneration;
    final segmentId = event.segmentId;
    final segmentIndex = event.segmentIndex;
    final expectedMode = event.expectedMode;
    final expectedCycleCount = event.expectedCycleCount;
    final scheduledAtMs = event.scheduledAtMs;

    if (planId == null || !_isValidId(planId)) return false;
    if (planGeneration == null || planGeneration < 0) return false;
    if (segmentId == null || !_isValidId(segmentId)) return false;
    if (segmentIndex == null ||
        segmentIndex < 0 ||
        segmentIndex > NativeJournalConstants.maxSegmentIndex) {
      return false;
    }
    if (expectedMode == null) return false;
    if (expectedCycleCount == null || expectedCycleCount < 0) return false;
    if (scheduledAtMs == null || scheduledAtMs < 0) return false;
    return true;
  }

  /// Returns `true` iff [event] provably describes the exact single running
  /// segment (`segmentIndex == 0`) currently persisted in [state].
  ///
  /// Does not clamp or tolerate timestamp drift: [event.scheduledAtMs] must
  /// equal `state.timer.sessionEndMs` verbatim.
  static bool isExactActiveSegmentBoundary(
    PersistedAppState state,
    NativeEventRecord event,
  ) {
    if (!hasValidDeterministicIdentity(event)) {
      return false;
    }

    final timer = state.timer;
    final startMs = timer.sessionStartMs;
    final endMs = timer.sessionEndMs;
    final eventGen = event.planGeneration!;
    final eventMode = event.expectedMode!;
    final eventCycleCount = event.expectedCycleCount!;
    final scheduledAtMs = event.scheduledAtMs!;

    if (!timer.isRunning ||
        startMs == null ||
        endMs == null ||
        endMs < startMs) {
      return false;
    }

    if (state.activePlanGeneration == PersistedAppState.noPlanGeneration ||
        eventGen <= state.cancelledThroughPlanGeneration ||
        eventGen != state.activePlanGeneration) {
      return false;
    }

    if (event.segmentIndex != 0) {
      return false;
    }

    return eventMode == timer.mode &&
        eventCycleCount == timer.cycleCount &&
        scheduledAtMs == endMs;
  }

  /// Replays [events] (which must be in strictly ascending `eventSeq` order)
  /// onto [baseState], returning the resulting validated v3 aggregate without
  /// modifying [baseState]'s `revision` or performing any I/O.
  ///
  /// [settings] is used strictly for `TaskTiming` (`taskTimerMode` and
  /// `autoAdvanceTask`) and is never used to compute timer transitions or
  /// session durations.
  static NativeEventReplayResult replayEvents({
    required PersistedAppState baseState,
    required List<NativeEventRecord> events,
    required Settings settings,
    int? nativeAcceptedPlanGeneration,
    bool reconcilePlanGenerationFloor = false,
    bool requireFinalPausedIfRunning = false,
    bool requireInterruptionOwnership = false,
  }) {
    final baseError = PersistedAppState.validate(baseState);
    if (baseError != null) {
      throw ArgumentError.value(
        baseState,
        'baseState',
        'Invalid base PersistedAppState: $baseError',
      );
    }

    // Enforce strictly ascending eventSeq before mutating anything.
    for (var i = 1; i < events.length; i++) {
      final prev = events[i - 1].eventSeq;
      final curr = events[i].eventSeq;
      if (curr <= prev) {
        throw ArgumentError(
          'Events must be in strictly ascending eventSeq order '
          '(index $i: $curr <= $prev)',
        );
      }
    }

    var working = baseState;
    var didApplyStateEvent = false;
    var appliedConservativePause = false;
    int? lastCutoffMs;
    final newlyExpiredTaskIds = <String>[];
    final diagnosticEvents = <NativeEventRecord>[];
    final entries = <NativeEventReplayEntry>[];
    int? observedNativeGen;

    if (nativeAcceptedPlanGeneration != null &&
        nativeAcceptedPlanGeneration >= PersistedAppState.noPlanGeneration) {
      observedNativeGen = nativeAcceptedPlanGeneration;
      if (reconcilePlanGenerationFloor &&
          nativeAcceptedPlanGeneration > working.highestKnownPlanGeneration) {
        working = working.copyWith(
          activePlanGeneration: PersistedAppState.noPlanGeneration,
          cancelledThroughPlanGeneration: nativeAcceptedPlanGeneration,
        );
      }
    }

    for (final event in events) {
      final envelopeError = _validateEnvelope(event);
      if (envelopeError != null) {
        entries.add(
          NativeEventReplayEntry(
            eventSeq: event.eventSeq,
            eventId: event.eventId,
            type: event.type,
            disposition: NativeEventDisposition.skippedInvalidEvent,
            appliedTaskDomain: false,
            appliedTimerDomain: false,
            reason: envelopeError,
          ),
        );
        continue;
      }

      final seq = event.eventSeq;
      final needTask = seq > working.lastTaskEventSeq;
      final needTimer = seq > working.lastTimerEventSeq;

      if (!needTask && !needTimer) {
        entries.add(
          NativeEventReplayEntry(
            eventSeq: seq,
            eventId: event.eventId,
            type: event.type,
            disposition: NativeEventDisposition.skippedAlreadyApplied,
            appliedTaskDomain: false,
            appliedTimerDomain: false,
            reason: 'Event sequence already consumed by both domains',
          ),
        );
        continue;
      }

      final step = _applySingleEvent(
        working: working,
        event: event,
        settings: settings,
        needTask: needTask,
        needTimer: needTimer,
        requireInterruptionOwnership: requireInterruptionOwnership,
      );

      working = step.state;
      if (step.isDiagnostic) {
        diagnosticEvents.add(event);
      }
      if (step.mutatedDomainOrGeneration) {
        didApplyStateEvent = true;
      }
      if (step.cutoffMs != null) {
        lastCutoffMs = step.cutoffMs;
      }
      if (step.newlyExpiredTaskIds.isNotEmpty) {
        newlyExpiredTaskIds.addAll(step.newlyExpiredTaskIds);
      }

      // Always advance applicable watermarks for every consumed event,
      // including diagnostic, stale, unmatched, and single-domain duplicates.
      working = working.copyWith(
        lastTaskEventSeq: needTask ? seq : working.lastTaskEventSeq,
        lastTimerEventSeq: needTimer ? seq : working.lastTimerEventSeq,
      );

      entries.add(
        NativeEventReplayEntry(
          eventSeq: seq,
          eventId: event.eventId,
          type: event.type,
          disposition: step.disposition,
          appliedTaskDomain: step.appliedTaskDomain,
          appliedTimerDomain: step.appliedTimerDomain,
          cutoffMs: step.cutoffMs,
          reason: step.reason,
        ),
      );
    }

    if (requireFinalPausedIfRunning && working.timer.isRunning) {
      final paused = AppStateRecoveryResolver.conservativePauseFromAggregate(
        aggregate: working,
        settings: settings,
        revisionOverride: working.revision,
      );
      working = paused.state;
      appliedConservativePause = true;
      if (paused.effectiveCutoffMs != null) {
        lastCutoffMs = paused.effectiveCutoffMs;
      }
      if (paused.newlyExpiredTaskIds.isNotEmpty) {
        newlyExpiredTaskIds.addAll(paused.newlyExpiredTaskIds);
      }
    }

    final resultError = PersistedAppState.validate(working);
    if (resultError != null) {
      throw StateError(
        'NativeEventReplayer produced invalid PersistedAppState: $resultError',
      );
    }

    return NativeEventReplayResult(
      state: working,
      changed: working != baseState,
      didApplyStateEvent: didApplyStateEvent,
      appliedConservativePause: appliedConservativePause,
      effectiveCutoffMs: lastCutoffMs,
      newlyExpiredTaskIds: newlyExpiredTaskIds,
      diagnosticEvents: diagnosticEvents,
      entries: entries,
      observedNativePlanGeneration: observedNativeGen,
    );
  }

  /// Convenience wrapper for replaying a pre-validated [NativePendingEventsBatch]
  /// returned by `NativeEventJournalClient.getPendingEvents()`.
  static NativeEventReplayResult replayBatch({
    required PersistedAppState baseState,
    required NativePendingEventsBatch batch,
    required Settings settings,
    int? nativeAcceptedPlanGeneration,
    bool reconcilePlanGenerationFloor = false,
    bool requireFinalPausedIfRunning = false,
    bool requireInterruptionOwnership = false,
  }) {
    return replayEvents(
      baseState: baseState,
      events: batch.events,
      settings: settings,
      nativeAcceptedPlanGeneration: nativeAcceptedPlanGeneration,
      reconcilePlanGenerationFloor: reconcilePlanGenerationFloor,
      requireFinalPausedIfRunning: requireFinalPausedIfRunning,
      requireInterruptionOwnership: requireInterruptionOwnership,
    );
  }

  static String? _validateEnvelope(NativeEventRecord event) {
    if (event.schemaVersion != NativeJournalConstants.schemaVersion) {
      return 'Unsupported event schemaVersion: ${event.schemaVersion}';
    }
    if (event.eventSeq < 1) {
      return 'eventSeq must be >= 1, got ${event.eventSeq}';
    }
    if (event.eventId.trim().isEmpty) {
      return 'eventId must be non-blank';
    }
    if (event.occurredAtMs < 0) {
      return 'occurredAtMs must be non-negative, got ${event.occurredAtMs}';
    }
    return null;
  }

  static _EventStepResult _applySingleEvent({
    required PersistedAppState working,
    required NativeEventRecord event,
    required Settings settings,
    required bool needTask,
    required bool needTimer,
    required bool requireInterruptionOwnership,
  }) {
    switch (event.type) {
      case NativeEventType.transitionExecuted:
        return _EventStepResult(
          state: working,
          disposition: NativeEventDisposition.diagnosticOnly,
          appliedTaskDomain: false,
          appliedTimerDomain: false,
          mutatedDomainOrGeneration: false,
          isDiagnostic: true,
          reason: 'transitionExecuted is diagnostic-only',
        );

      case NativeEventType.boundaryReached:
        if (!isExactActiveSegmentBoundary(working, event)) {
          final isUnprovableTaskRecovery = needTask &&
              !needTimer &&
              !working.timer.isRunning &&
              hasValidDeterministicIdentity(event) &&
              event.segmentIndex == 0 &&
              event.planGeneration == working.activePlanGeneration &&
              event.planGeneration! > working.cancelledThroughPlanGeneration;
          return _EventStepResult(
            state: working,
            disposition: NativeEventDisposition.skippedUnmatchedOrStale,
            appliedTaskDomain: false,
            appliedTimerDomain: false,
            mutatedDomainOrGeneration: false,
            reason: isUnprovableTaskRecovery
                ? 'Timer already paused without persisted session timestamps or activeInterval; task cutoff cannot be proven conservatively'
                : 'boundaryReached did not exactly match active segment 0',
          );
        }

        if (needTask && !needTimer) {
          // Unreachable from valid NativeEventReplayer transitions: applying
          // a boundary to the timer domain always pauses it and clears
          // sessionStartMs/sessionEndMs/activeInterval. If a corrupt or
          // externally skewed snapshot claims lastTimerEventSeq >= seq while
          // still running exact segment 0, fail conservatively instead of
          // mutating task time on a contradictory state.
          return _EventStepResult(
            state: working,
            disposition: NativeEventDisposition.skippedUnmatchedOrStale,
            appliedTaskDomain: false,
            appliedTimerDomain: false,
            mutatedDomainOrGeneration: false,
            reason:
                'Contradictory state: timer watermark already covers eventSeq '
                '${event.eventSeq} while exact segment 0 is still running; '
                'skipping task mutation conservatively',
          );
        }

        final endMs = working.timer.sessionEndMs!;
        final cutoffMs = endMs; // Proven == event.scheduledAtMs!
        var next = working;
        var appliedTask = false;
        var appliedTimer = false;
        var expired = const <String>[];

        if (needTask &&
            next.timer.mode == TimerMode.pomodoro &&
            next.activeInterval != null) {
          final taskRecovery = AppStateRecoveryResolver.recoverTasksUpToCutoff(
            tasks: next.tasks,
            activeInterval: next.activeInterval,
            timerMode: next.timer.mode,
            settings: settings,
            cutoffMs: cutoffMs,
          );
          next = next.copyWith(
            tasks: taskRecovery.tasks,
            activeInterval: () => null,
          );
          expired = taskRecovery.newlyExpiredTaskIds;
          appliedTask = true;
        }

        if (needTimer) {
          final remaining =
              AppStateRecoveryResolver.remainingSecondsFromMs(endMs - cutoffMs);
          next = _pauseState(next, remainingSeconds: remaining);
          appliedTimer = true;
        }

        return _EventStepResult(
          state: next,
          disposition: NativeEventDisposition.applied,
          appliedTaskDomain: appliedTask,
          appliedTimerDomain: appliedTimer,
          mutatedDomainOrGeneration: appliedTask || appliedTimer,
          cutoffMs: cutoffMs,
          newlyExpiredTaskIds: expired,
        );

      case NativeEventType.planExhausted:
        var next = working;
        var appliedTask = false;
        var appliedTimer = false;
        var closedGeneration = false;
        int? cutoffMs;
        var expired = const <String>[];

        final validIdentity = hasValidDeterministicIdentity(event);
        final matchedExactSegment0 =
            validIdentity && isExactActiveSegmentBoundary(next, event);
        final isUnprovableTaskRecovery = !matchedExactSegment0 &&
            needTask &&
            !needTimer &&
            !next.timer.isRunning &&
            validIdentity &&
            event.segmentIndex == 0 &&
            event.planGeneration == next.activePlanGeneration &&
            event.planGeneration! > next.cancelledThroughPlanGeneration;

        if (matchedExactSegment0 && needTask && !needTimer) {
          // Same contradictory-state guard as boundaryReached: a timer that
          // truly applied this terminal event must already be paused.
          return _EventStepResult(
            state: working,
            disposition: NativeEventDisposition.skippedUnmatchedOrStale,
            appliedTaskDomain: false,
            appliedTimerDomain: false,
            mutatedDomainOrGeneration: false,
            reason:
                'Contradictory state: timer watermark already covers eventSeq '
                '${event.eventSeq} while exact segment 0 is still running; '
                'skipping task mutation and generation closure conservatively',
          );
        }

        if (matchedExactSegment0) {
          final endMs = next.timer.sessionEndMs!;
          cutoffMs = endMs; // Proven == event.scheduledAtMs!

          if (needTask &&
              next.timer.mode == TimerMode.pomodoro &&
              next.activeInterval != null) {
            final taskRecovery =
                AppStateRecoveryResolver.recoverTasksUpToCutoff(
              tasks: next.tasks,
              activeInterval: next.activeInterval,
              timerMode: next.timer.mode,
              settings: settings,
              cutoffMs: cutoffMs,
            );
            next = next.copyWith(
              tasks: taskRecovery.tasks,
              activeInterval: () => null,
            );
            expired = taskRecovery.newlyExpiredTaskIds;
            appliedTask = true;
          }

          if (needTimer) {
            next = next.copyWith(
              checkpointMs: () => null,
              activeInterval: () => null,
              timer: PersistedTimerRecord(
                mode: event.expectedMode!,
                isRunning: false,
                cycleCount: event.expectedCycleCount!,
                remainingSeconds: 0,
              ),
            );
            appliedTimer = true;
          }
        }

        // Only close the matching active generation when terminal identity is
        // structurally valid and either the timer is already paused (e.g.,
        // segment 0 boundary already processed) or this event matched active
        // segment 0. Never allow an invalid or mismatched planExhausted to
        // close a running segment 0 or jump a paused segment 0 to a later
        // segment's mode/cycle.
        //
        // Trust boundary: v3 does not store `planId` or `finalSegmentIndex`,
        // so Dart does NOT independently verify `planId` equality or that
        // `event.segmentIndex == finalSegmentIndex` when the timer is already
        // paused. Closure relies on Stage B's append-time `AcceptedPlanState`
        // guarantee that `planExhausted` is accepted only at the registered
        // final segment after its final `boundaryReached`.
        final eventGen = event.planGeneration;
        final canCloseGeneration = validIdentity &&
            eventGen != null &&
            next.activePlanGeneration != PersistedAppState.noPlanGeneration &&
            eventGen == next.activePlanGeneration &&
            eventGen > next.cancelledThroughPlanGeneration &&
            (!next.timer.isRunning || matchedExactSegment0);
        if (canCloseGeneration) {
          next = next.copyWith(
            activePlanGeneration: PersistedAppState.noPlanGeneration,
            cancelledThroughPlanGeneration: math.max(
              next.cancelledThroughPlanGeneration,
              eventGen,
            ),
          );
          closedGeneration = true;
        }

        final mutated = appliedTask || appliedTimer || closedGeneration;
        return _EventStepResult(
          state: next,
          disposition: mutated
              ? NativeEventDisposition.applied
              : NativeEventDisposition.skippedUnmatchedOrStale,
          appliedTaskDomain: appliedTask,
          appliedTimerDomain: appliedTimer,
          mutatedDomainOrGeneration: mutated,
          cutoffMs: cutoffMs,
          newlyExpiredTaskIds: expired,
          reason: mutated
              ? (closedGeneration && !appliedTask && !appliedTimer
                  ? (isUnprovableTaskRecovery
                      ? 'Closed matching activePlanGeneration; task cutoff could not be proven after timer pause'
                      : 'Closed matching activePlanGeneration without mutating paused or later-segment state')
                  : null)
              : (!validIdentity
                  ? 'planExhausted had invalid deterministic terminal segment identity'
                  : (isUnprovableTaskRecovery
                      ? 'Timer already paused without persisted session timestamps or activeInterval; task cutoff cannot be proven conservatively'
                      : 'planExhausted did not match an active plan generation')),
        );

      case NativeEventType.interruptedByReboot:
      case NativeEventType.interruptedByTaskRemoved:
      case NativeEventType.alarmPermissionLost:
        final timer = working.timer;
        final startMs = timer.sessionStartMs;
        final endMs = timer.sessionEndMs;
        if (!timer.isRunning ||
            startMs == null ||
            endMs == null ||
            endMs < startMs) {
          return _EventStepResult(
            state: working,
            disposition: NativeEventDisposition.skippedUnmatchedOrStale,
            appliedTaskDomain: false,
            appliedTimerDomain: false,
            mutatedDomainOrGeneration: false,
            reason:
                '${event.type.id} ignored because timer is paused or lacks valid window',
          );
        }

        if (requireInterruptionOwnership) {
          final eventPlanId = event.planId;
          final eventPlanGen = event.planGeneration;
          final String? rejectionReason;
          if (eventPlanId == null ||
              !_isValidId(eventPlanId) ||
              eventPlanGen == null ||
              eventPlanGen < 0) {
            rejectionReason =
                '${event.type.id} rejected in live reconciliation: missing valid planId or planGeneration';
          } else if (working.activePlanGeneration ==
              PersistedAppState.noPlanGeneration) {
            rejectionReason =
                '${event.type.id} rejected in live reconciliation: no active plan generation';
          } else if (eventPlanGen <= working.cancelledThroughPlanGeneration) {
            rejectionReason =
                '${event.type.id} rejected in live reconciliation: planGeneration $eventPlanGen is cancelled or stale';
          } else if (eventPlanGen != working.activePlanGeneration) {
            rejectionReason =
                '${event.type.id} rejected in live reconciliation: planGeneration $eventPlanGen does not match active ${working.activePlanGeneration}';
          } else if (event.occurredAtMs < startMs) {
            rejectionReason =
                '${event.type.id} rejected in live reconciliation: occurredAtMs ${event.occurredAtMs} is before sessionStartMs $startMs';
          } else {
            rejectionReason = null;
          }

          if (rejectionReason != null) {
            return _EventStepResult(
              state: working,
              disposition: NativeEventDisposition.skippedUnmatchedOrStale,
              appliedTaskDomain: false,
              appliedTimerDomain: false,
              mutatedDomainOrGeneration: false,
              reason: rejectionReason,
            );
          }
        }

        // Strict session-window clamp: never below sessionStartMs, never above sessionEndMs.
        final safeCutoffMs = event.occurredAtMs.clamp(startMs, endMs);
        var next = working;
        var appliedTask = false;
        var appliedTimer = false;
        var closedGeneration = false;
        var expired = const <String>[];

        if (needTask &&
            next.timer.mode == TimerMode.pomodoro &&
            next.activeInterval != null) {
          final taskRecovery = AppStateRecoveryResolver.recoverTasksUpToCutoff(
            tasks: next.tasks,
            activeInterval: next.activeInterval,
            timerMode: next.timer.mode,
            settings: settings,
            cutoffMs: safeCutoffMs,
          );
          next = next.copyWith(tasks: taskRecovery.tasks);
          expired = taskRecovery.newlyExpiredTaskIds;
          appliedTask = true;
        }

        if (needTimer) {
          final remaining = AppStateRecoveryResolver.remainingSecondsFromMs(
            endMs - safeCutoffMs,
          );
          next = _pauseState(next, remainingSeconds: remaining);
          appliedTimer = true;
        }

        if (next.activePlanGeneration != PersistedAppState.noPlanGeneration) {
          next = next.copyWith(
            activePlanGeneration: PersistedAppState.noPlanGeneration,
            cancelledThroughPlanGeneration: math.max(
              next.cancelledThroughPlanGeneration,
              next.activePlanGeneration,
            ),
          );
          closedGeneration = true;
        }

        return _EventStepResult(
          state: next,
          disposition: NativeEventDisposition.applied,
          appliedTaskDomain: appliedTask,
          appliedTimerDomain: appliedTimer,
          mutatedDomainOrGeneration:
              appliedTask || appliedTimer || closedGeneration,
          cutoffMs: safeCutoffMs,
          newlyExpiredTaskIds: expired,
        );
    }
  }

  static bool _isValidId(String value) {
    return value.trim().isNotEmpty &&
        value == value.trim() &&
        value.length <= NativeJournalConstants.maxIdLength;
  }

  static PersistedAppState _pauseState(
    PersistedAppState state, {
    required int remainingSeconds,
  }) {
    final safeRemaining =
        remainingSeconds.clamp(0, maxPersistedRemainingSeconds);
    return state.copyWith(
      checkpointMs: () => null,
      activeInterval: () => null,
      timer: PersistedTimerRecord(
        mode: state.timer.mode,
        isRunning: false,
        cycleCount: state.timer.cycleCount,
        remainingSeconds: safeRemaining,
      ),
    );
  }
}

@immutable
final class _EventStepResult {
  const _EventStepResult({
    required this.state,
    required this.disposition,
    required this.appliedTaskDomain,
    required this.appliedTimerDomain,
    required this.mutatedDomainOrGeneration,
    this.isDiagnostic = false,
    this.cutoffMs,
    this.newlyExpiredTaskIds = const <String>[],
    this.reason,
  });

  final PersistedAppState state;
  final NativeEventDisposition disposition;
  final bool appliedTaskDomain;
  final bool appliedTimerDomain;
  final bool mutatedDomainOrGeneration;
  final bool isDiagnostic;
  final int? cutoffMs;
  final List<String> newlyExpiredTaskIds;
  final String? reason;
}
