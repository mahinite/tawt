package dev.tawt.tawt.background

import android.content.Context
import java.io.File
import java.util.concurrent.locks.ReentrantLock

/**
 * Single process-wide serialization boundary around [NativeEventJournalStore]
 * and [InstalledPlanStore].
 *
 * Owns the shared fair [ReentrantLock] so all journal mutations, reads,
 * acknowledgements, bounds registrations, plan install/cancel operations,
 * boundary handling, boot recovery, and D5 service/action coordination
 * cannot race with one another.
 *
 * Intentionally does NOT implement timer math or task accounting.
 */
class BackgroundExecutionCoordinator(
  private val store: NativeEventJournalStore,
  private val planStore: InstalledPlanStore? = null,
  private val alarmScheduler: PlanAlarmScheduler? = null,
  private val legacyCleaner: LegacyNotificationCleaner? = null,
  private val serviceController: TimerServiceController? = null,
  private val audioController: AlarmAudioController? = null,
  private val notificationGateway: TimerNotificationGateway? = null,
  private val soundPreferences: SoundPreferencesStore? = null,
) {
  private val lock = ReentrantLock(true)

  @Volatile
  private var lastServiceStartError: TimerServiceStartResult.Failure? = null

  init {
    audioController?.setOnAlarmStoppedListener { reason, _, _, _ ->
      when (reason) {
        AlarmStopReason.SAFETY_TIMEOUT -> {
          notificationGateway?.cancelAlarmAlert()
          if (!hasActivePlanQuietly()) {
            stopServiceAndClearError()
          }
          notificationGateway?.showQuietComplete(CompletionNotificationMapper.fromQuietComplete())
        }
        AlarmStopReason.USER_DISMISSED,
        AlarmStopReason.INTERRUPTED -> {
          notificationGateway?.cancelAlarmAlert()
        }
        AlarmStopReason.PLAYBACK_ERROR -> {
          // Keep visual completion alert (ID 2003) visible when audio fails.
        }
      }
    }
  }

  /** Returns the most recent foreground-service start failure, or `null` if healthy/stopped. */
  fun getLastServiceStartError(): TimerServiceStartResult.Failure? = lastServiceStartError

  /** Forces a fresh disk load and validation under the shared lock. */
  fun load(): JournalStatus = withLock {
    store.load()
  }

  /** Returns current journal health, sequence headers, and diagnostics. */
  fun getJournalStatus(): JournalStatus = withLock {
    store.getJournalStatus()
  }

  /** Returns all unacknowledged pending events in contiguous `eventSeq` order. */
  fun readPendingEvents(): PendingEventsBatch = withLock {
    store.readPendingEvents()
  }

  /** Returns `true` when at least one unacknowledged event remains pending. */
  fun hasPendingEvents(): Boolean = withLock {
    store.hasPendingEvents()
  }

  /**
   * Appends a single validated event atomically with its `acceptedPlanState`
   * / `recentAcceptedInterruptionIds` update.
   */
  fun appendEvent(request: EventAppendRequest): NativeEventRecord = withLock {
    store.appendEvent(request)
  }

  /**
   * Cumulatively acknowledges and prunes events through [throughEventSeq].
   * Remains permitted while [JournalHealth.FULL] so capacity can recover.
   */
  fun acknowledgeThrough(throughEventSeq: Long): AcknowledgeEventsResult = withLock {
    store.acknowledgeThrough(throughEventSeq)
  }

  /**
   * Verifies the journal is `HEALTHY` and empty without executing a callback.
   */
  fun assertClearForPlanChange() = withLock {
    store.assertClearForPlanChange()
  }

  /**
   * Executes [operation] while holding the shared fair lock ONLY after proving
   * the journal is `HEALTHY` and has zero pending events.
   *
   * Future Stage D plan install/cancel operations run inside this barrier so
   * `appendEvent` cannot interleave between the empty-journal check and the
   * plan mutation.
   */
  fun <T> runWithClearJournalBarrier(operation: () -> T): T = withLock {
    store.assertClearForPlanChange()
    operation()
  }

  /**
   * Atomically registers `(planId, planGeneration, finalSegmentIndex)` inside
   * the clear-journal barrier.
   */
  fun registerPlanBounds(
    planId: String,
    planGeneration: Long,
    finalSegmentIndex: Int,
  ): AcceptedPlanState = runWithClearJournalBarrier {
    store.registerPlanBounds(
      planId = planId,
      planGeneration = planGeneration,
      finalSegmentIndex = finalSegmentIndex,
    )
  }

  /** Forces a fresh disk load and validation of `installed_plan.v1.json` under the shared lock. */
  fun loadInstalledPlan(): InstalledPlanStatus = withLock {
    requirePlanStore().load()
  }

  /** Returns current installed-plan status under the shared lock. */
  fun getInstalledPlanStatus(): InstalledPlanStatus = withLock {
    requirePlanStore().getStatus()
  }

  /** Returns the validated [InstalledPlanSnapshot] under the shared lock. */
  fun getInstalledPlanSnapshot(): InstalledPlanSnapshot = withLock {
    requirePlanStore().getSnapshot()
  }

  /**
   * Strictly validates and installs [planJson] under the shared fair lock and
   * clear-journal barrier:
   * 1. Proves the event journal is `HEALTHY` and empty.
   * 2. Proves `installed_plan.v1.json` is healthy and writable.
   * 3. Strictly decodes and validates [planJson].
   * 4. Rejects stale/conflicting generations via [InstalledPlanStore.validateInstall].
   * 5. Registers `(planId, planGeneration, lastSegmentIndex)` in the journal header.
   * 6. Atomically writes `installed_plan.v1.json` (`activeAlarmArmed = false`).
   * 7. If [alarmScheduler] is configured, cancels any previous plan alarm and arms
   *    ONLY segment 0's boundary (`setExactAndAllowWhileIdle` or inexact fallback),
   *    setting `activeAlarmArmed = true` only if scheduling actually succeeded.
   *
   * Note: if step 6 encounters an I/O error after step 5 commits journal bounds,
   * `installed_plan.v1.json` remains untouched and callers must allocate a higher
   * `planGeneration` on retry. If step 7 fails, `activeAlarmArmed` stays `false`
   * on disk and in the returned status so callers are never misled.
   */
  fun installPlan(planJson: String): InstallPlanResult = runWithClearJournalBarrier {
    val activePlanStore = requirePlanStore()
    activePlanStore.assertReady()
    val previousSnapshot = activePlanStore.getSnapshot()
    val plan = TransitionPlanJsonCodec.decodePlan(planJson)
    activePlanStore.validateInstall(plan)
    store.registerPlanBounds(
      planId = plan.planId,
      planGeneration = plan.planGeneration,
      finalSegmentIndex = plan.segments.lastIndex,
    )
    val installResult = activePlanStore.installValidatedPlan(plan)

    val scheduler = alarmScheduler
    if (scheduler != null) {
      if (previousSnapshot.active && previousSnapshot.plan != null) {
        scheduler.cancelSegment(
          planGeneration = previousSnapshot.plan.planGeneration,
          segmentIndex = previousSnapshot.currentSegmentIndex,
        )
      }

      val scheduleResult = scheduler.scheduleSegment(plan = plan, segment = plan.segments[0])
      if (scheduleResult is AlarmScheduleResult.Scheduled) {
        activePlanStore.setActiveAlarmArmed(
          expectedPlanId = plan.planId,
          expectedPlanGeneration = plan.planGeneration,
          expectedSegmentIndex = 0,
          armed = true,
        )
      }
    }

    audioController?.stopForInterruption()
    notificationGateway?.cancelAlarmAlert()
    startOrUpdateServiceForPlan(plan, 0)

    if (scheduler == null) {
      return@runWithClearJournalBarrier installResult
    }
    InstallPlanResult(
      installed = true,
      status = activePlanStore.getStatus(),
    )
  }

  /**
   * Cancels the active plan (or advances the inactive cancellation tombstone)
   * inside the shared fair lock and clear-journal barrier, cancelling any armed
   * boundary alarm and stopping the foreground service for the previously active plan.
   */
  fun cancelPlan(planGeneration: Long, reason: String): CancelPlanResult = runWithClearJournalBarrier {
    val activePlanStore = requirePlanStore()
    activePlanStore.assertReady()
    val previousSnapshot = activePlanStore.getSnapshot()
    val cancelResult = activePlanStore.cancelPlan(planGeneration = planGeneration, reason = reason)
    if (cancelResult.wasActive && previousSnapshot.plan != null) {
      alarmScheduler?.cancelSegment(
        planGeneration = previousSnapshot.plan.planGeneration,
        segmentIndex = previousSnapshot.currentSegmentIndex,
      )
      audioController?.stopForInterruption()
      notificationGateway?.cancelAlarmAlert()
      stopServiceAndClearError()
    }
    cancelResult
  }

  /**
   * Arms (or re-arms) the alarm for the currently active segment and persists
   * the resulting `activeAlarmArmed` flag inside the shared fair lock.
   */
  fun scheduleActivePlanAlarm(): AlarmScheduleResult = withLock {
    val activePlanStore = requirePlanStore()
    val scheduler = alarmScheduler ?: return@withLock AlarmScheduleResult.Failure(
      errorCode = "ALARM_SCHEDULER_UNAVAILABLE",
      message = "Alarm scheduler is not configured",
    )
    activePlanStore.assertReady()
    val snapshot = activePlanStore.getSnapshot()
    if (!snapshot.active || snapshot.plan == null) {
      return@withLock AlarmScheduleResult.Failure(
        errorCode = "NO_ACTIVE_PLAN",
        message = "No active installed plan to schedule",
      )
    }
    val plan = snapshot.plan
    val segmentIndex = snapshot.currentSegmentIndex
    val segment = plan.segments[segmentIndex]
    val scheduleResult = scheduler.scheduleSegment(plan = plan, segment = segment)
    val armed = scheduleResult is AlarmScheduleResult.Scheduled
    activePlanStore.setActiveAlarmArmed(
      expectedPlanId = plan.planId,
      expectedPlanGeneration = plan.planGeneration,
      expectedSegmentIndex = segmentIndex,
      armed = armed,
    )
    scheduleResult
  }

  /**
   * Processes a delivered [PlanBoundaryTrigger] under the shared fair lock
   * without requiring a running Flutter isolate.
   *
   * Strictly validates `(planId, planGeneration, segmentId, segmentIndex, mode,
   * cycleCount, scheduledAtMs)` against the authoritative [InstalledPlanStore]
   * snapshot, journals `BOUNDARY_REACHED` followed by either
   * `TRANSITION_EXECUTED` (and next single-segment alarm) or `PLAN_EXHAUSTED`
   * (and plan deactivation).
   */
  fun handleBoundary(
    trigger: PlanBoundaryTrigger,
    nowMs: Long,
  ): BoundaryHandlingResult = withLock {
    val activePlanStore = planStore ?: return@withLock BoundaryHandlingResult(
      outcome = BoundaryHandlingOutcome.FAILED_STORAGE,
      message = "Installed plan store is not configured",
    )

    val status = try {
      activePlanStore.load()
    } catch (e: Exception) {
      return@withLock BoundaryHandlingResult(
        outcome = BoundaryHandlingOutcome.FAILED_STORAGE,
        message = e.message ?: "Failed to load installed plan store",
      )
    }
    if (status.health != InstalledPlanHealth.HEALTHY) {
      return@withLock BoundaryHandlingResult(
        outcome = BoundaryHandlingOutcome.FAILED_STORAGE,
        message = status.errorMessage ?: "Installed plan store is ${status.health.id}",
      )
    }

    val snapshot = try {
      activePlanStore.getSnapshot()
    } catch (e: Exception) {
      return@withLock BoundaryHandlingResult(
        outcome = BoundaryHandlingOutcome.FAILED_STORAGE,
        message = e.message ?: "Failed to read installed plan snapshot",
      )
    }

    if (!snapshot.active || snapshot.plan == null) {
      return@withLock BoundaryHandlingResult(
        outcome = BoundaryHandlingOutcome.IGNORED_INACTIVE,
        planId = trigger.planId,
        planGeneration = trigger.planGeneration,
        segmentIndex = trigger.segmentIndex,
      )
    }

    val plan = snapshot.plan
    if (plan.planId != trigger.planId || plan.planGeneration != trigger.planGeneration) {
      return@withLock BoundaryHandlingResult(
        outcome = BoundaryHandlingOutcome.IGNORED_STALE_PLAN,
        planId = trigger.planId,
        planGeneration = trigger.planGeneration,
        segmentIndex = trigger.segmentIndex,
      )
    }
    if (trigger.segmentIndex !in plan.segments.indices) {
      return@withLock BoundaryHandlingResult(
        outcome = BoundaryHandlingOutcome.IGNORED_INVALID_SEGMENT,
        planId = plan.planId,
        planGeneration = plan.planGeneration,
        segmentIndex = trigger.segmentIndex,
      )
    }

    val segment = plan.segments[trigger.segmentIndex]
    if (segment.segmentId != trigger.segmentId ||
      segment.mode != trigger.expectedMode ||
      segment.cycleCount != trigger.expectedCycleCount ||
      segment.endMs != trigger.scheduledAtMs
    ) {
      return@withLock BoundaryHandlingResult(
        outcome = BoundaryHandlingOutcome.IGNORED_SEGMENT_MISMATCH,
        planId = plan.planId,
        planGeneration = plan.planGeneration,
        segmentIndex = trigger.segmentIndex,
      )
    }

    if (trigger.segmentIndex < snapshot.currentSegmentIndex) {
      return@withLock BoundaryHandlingResult(
        outcome = BoundaryHandlingOutcome.IGNORED_DUPLICATE,
        planId = plan.planId,
        planGeneration = plan.planGeneration,
        segmentIndex = trigger.segmentIndex,
      )
    }
    if (trigger.segmentIndex > snapshot.currentSegmentIndex) {
      return@withLock BoundaryHandlingResult(
        outcome = BoundaryHandlingOutcome.IGNORED_OUT_OF_ORDER,
        planId = plan.planId,
        planGeneration = plan.planGeneration,
        segmentIndex = trigger.segmentIndex,
      )
    }

    val safeNowMs = maxOf(0L, nowMs)
    var boundaryAlreadyRecorded = false
    val boundaryEventId = PlanAlarmConstants.buildDeterministicEventId(
      planId = plan.planId,
      planGeneration = plan.planGeneration,
      suffix = "${segment.segmentIndex}:boundaryReached",
    )
    try {
      store.appendEvent(
        EventAppendRequest(
          eventId = boundaryEventId,
          type = NativeEventType.BOUNDARY_REACHED,
          planId = plan.planId,
          planGeneration = plan.planGeneration,
          segmentId = segment.segmentId,
          segmentIndex = segment.segmentIndex,
          expectedMode = segment.mode,
          expectedCycleCount = segment.cycleCount,
          scheduledAtMs = segment.endMs,
          occurredAtMs = safeNowMs,
        ),
      )
    } catch (e: NativeJournalException) {
      when (e.errorCode) {
        JournalErrorCode.PLAN_ALREADY_EXHAUSTED -> {
          alarmScheduler?.cancelSegment(plan.planGeneration, segment.segmentIndex)
          tryDeactivateQuietly(activePlanStore, plan.planId, plan.planGeneration)
          audioController?.stopForInterruption()
          notificationGateway?.cancelAlarmAlert()
          stopServiceAndClearError()
          return@withLock BoundaryHandlingResult(
            outcome = BoundaryHandlingOutcome.IGNORED_DUPLICATE,
            planId = plan.planId,
            planGeneration = plan.planGeneration,
            segmentIndex = segment.segmentIndex,
          )
        }
        JournalErrorCode.DUPLICATE_EVENT,
        JournalErrorCode.DUPLICATE_EVENT_ID -> {
          // Crash-recovery path: boundaryReached was already committed before a previous
          // process death; continue to finish advancing or exhausting without replaying audio.
          boundaryAlreadyRecorded = true
        }
        else -> {
          return@withLock BoundaryHandlingResult(
            outcome = BoundaryHandlingOutcome.FAILED_JOURNAL,
            planId = plan.planId,
            planGeneration = plan.planGeneration,
            segmentIndex = segment.segmentIndex,
            message = e.message,
          )
        }
      }
    }

    if (segment.autoStartNext) {
      val nextIndex = segment.segmentIndex + 1
      if (nextIndex !in plan.segments.indices) {
        return@withLock BoundaryHandlingResult(
          outcome = BoundaryHandlingOutcome.IGNORED_INVALID_SEGMENT,
          planId = plan.planId,
          planGeneration = plan.planGeneration,
          segmentIndex = segment.segmentIndex,
          message = "autoStartNext is true but segment $nextIndex does not exist",
        )
      }
      val nextSegment = plan.segments[nextIndex]
      var transitionAlreadyRecorded = false
      val transitionEventId = PlanAlarmConstants.buildDeterministicEventId(
        planId = plan.planId,
        planGeneration = plan.planGeneration,
        suffix = "${nextSegment.segmentIndex}:transitionExecuted",
      )
      try {
        store.appendEvent(
          EventAppendRequest(
            eventId = transitionEventId,
            type = NativeEventType.TRANSITION_EXECUTED,
            planId = plan.planId,
            planGeneration = plan.planGeneration,
            segmentId = nextSegment.segmentId,
            segmentIndex = nextSegment.segmentIndex,
            expectedMode = nextSegment.mode,
            expectedCycleCount = nextSegment.cycleCount,
            scheduledAtMs = nextSegment.startMs,
            occurredAtMs = safeNowMs,
          ),
        )
      } catch (e: NativeJournalException) {
        if (e.errorCode == JournalErrorCode.DUPLICATE_EVENT ||
          e.errorCode == JournalErrorCode.DUPLICATE_EVENT_ID
        ) {
          transitionAlreadyRecorded = true
        } else {
          return@withLock BoundaryHandlingResult(
            outcome = BoundaryHandlingOutcome.FAILED_JOURNAL,
            planId = plan.planId,
            planGeneration = plan.planGeneration,
            segmentIndex = segment.segmentIndex,
            message = e.message,
          )
        }
      }

      try {
        activePlanStore.advanceToSegment(
          expectedPlanId = plan.planId,
          expectedPlanGeneration = plan.planGeneration,
          fromSegmentIndex = segment.segmentIndex,
          toSegmentIndex = nextIndex,
        )
      } catch (e: Exception) {
        return@withLock BoundaryHandlingResult(
          outcome = BoundaryHandlingOutcome.FAILED_STORAGE,
          planId = plan.planId,
          planGeneration = plan.planGeneration,
          segmentIndex = segment.segmentIndex,
          message = e.message ?: "Failed to advance installed plan cursor",
        )
      }

      alarmScheduler?.cancelSegment(plan.planGeneration, segment.segmentIndex)
      audioController?.stopForInterruption()
      notificationGateway?.cancelAlarmAlert()
      startOrUpdateServiceForPlan(plan, nextIndex)
      if (!boundaryAlreadyRecorded && !transitionAlreadyRecorded &&
        (audioController?.tryClaimBoundaryAudioSlot(
          plan.planId,
          plan.planGeneration,
          segment.segmentIndex,
        ) ?: true)
      ) {
        val audioKind = CompletionAudioPolicy.classify(
          plan = plan,
          segmentIndex = segment.segmentIndex,
          isLateRecovery = false,
        )
        if (audioKind == CompletionAudioKind.TRANSITION_ONCE) {
          notificationGateway?.showTransitionAlert(
            content = CompletionNotificationMapper.fromTransition(
              completedMode = segment.mode,
              nextMode = nextSegment.mode,
              soundEnabled = plan.soundEnabled,
            ),
            soundUri = soundPreferences?.getNotificationSoundUri(),
          )
        }
      }

      val scheduler = alarmScheduler
      if (scheduler == null) {
        return@withLock BoundaryHandlingResult(
          outcome = BoundaryHandlingOutcome.ADVANCED_SCHEDULE_FAILED,
          planId = plan.planId,
          planGeneration = plan.planGeneration,
          segmentIndex = segment.segmentIndex,
          nextSegmentIndex = nextIndex,
          message = "Alarm scheduler is not configured",
        )
      }

      return@withLock when (val scheduleResult = scheduler.scheduleSegment(plan, nextSegment)) {
        is AlarmScheduleResult.Scheduled -> {
          try {
            activePlanStore.setActiveAlarmArmed(
              expectedPlanId = plan.planId,
              expectedPlanGeneration = plan.planGeneration,
              expectedSegmentIndex = nextIndex,
              armed = true,
            )
          } catch (_: Exception) {
            // Next alarm is armed; surface storage issue honestly on next load.
          }
          BoundaryHandlingResult(
            outcome = BoundaryHandlingOutcome.ADVANCED,
            planId = plan.planId,
            planGeneration = plan.planGeneration,
            segmentIndex = segment.segmentIndex,
            nextSegmentIndex = nextIndex,
            scheduleMode = scheduleResult.mode,
          )
        }
        is AlarmScheduleResult.Failure -> {
          BoundaryHandlingResult(
            outcome = BoundaryHandlingOutcome.ADVANCED_SCHEDULE_FAILED,
            planId = plan.planId,
            planGeneration = plan.planGeneration,
            segmentIndex = segment.segmentIndex,
            nextSegmentIndex = nextIndex,
            message = scheduleResult.message,
          )
        }
      }
    }

    var exhaustedAlreadyRecorded = false
    val exhaustedEventId = PlanAlarmConstants.buildDeterministicEventId(
      planId = plan.planId,
      planGeneration = plan.planGeneration,
      suffix = "${segment.segmentIndex}:planExhausted",
    )
    try {
      store.appendEvent(
        EventAppendRequest(
          eventId = exhaustedEventId,
          type = NativeEventType.PLAN_EXHAUSTED,
          planId = plan.planId,
          planGeneration = plan.planGeneration,
          segmentId = segment.segmentId,
          segmentIndex = segment.segmentIndex,
          expectedMode = segment.mode,
          expectedCycleCount = segment.cycleCount,
          scheduledAtMs = segment.endMs,
          occurredAtMs = safeNowMs,
        ),
      )
    } catch (e: NativeJournalException) {
      if (e.errorCode == JournalErrorCode.DUPLICATE_EVENT ||
        e.errorCode == JournalErrorCode.DUPLICATE_EVENT_ID
      ) {
        exhaustedAlreadyRecorded = true
      } else {
        return@withLock BoundaryHandlingResult(
          outcome = BoundaryHandlingOutcome.FAILED_JOURNAL,
          planId = plan.planId,
          planGeneration = plan.planGeneration,
          segmentIndex = segment.segmentIndex,
          message = e.message,
        )
      }
    }

    alarmScheduler?.cancelSegment(plan.planGeneration, segment.segmentIndex)
    try {
      activePlanStore.deactivatePlanIfMatching(plan.planId, plan.planGeneration)
    } catch (e: Exception) {
      audioController?.stopForInterruption()
      notificationGateway?.cancelAlarmAlert()
      stopServiceAndClearError()
      return@withLock BoundaryHandlingResult(
        outcome = BoundaryHandlingOutcome.FAILED_STORAGE,
        planId = plan.planId,
        planGeneration = plan.planGeneration,
        segmentIndex = segment.segmentIndex,
        message = e.message ?: "Failed to deactivate exhausted plan",
      )
    }
    stopServiceAndClearError()

    if (!boundaryAlreadyRecorded && !exhaustedAlreadyRecorded) {
      when (
        CompletionAudioPolicy.classify(
          plan = plan,
          segmentIndex = segment.segmentIndex,
          isLateRecovery = false,
        )
      ) {
        CompletionAudioKind.PERSISTENT_ALARM -> {
          audioController?.startPersistentAlarm(
            planId = plan.planId,
            planGeneration = plan.planGeneration,
            segmentIndex = segment.segmentIndex,
            soundEnabled = plan.soundEnabled,
          )
          CompletionNotificationMapper.fromAlarmCompletion(plan, segment.segmentIndex)?.let {
            notificationGateway?.showAlarmAlert(it)
          }
        }
        CompletionAudioKind.COMPLETION_ONCE -> {
          if (audioController?.tryClaimBoundaryAudioSlot(
              plan.planId,
              plan.planGeneration,
              segment.segmentIndex,
            ) ?: true
          ) {
            notificationGateway?.showTransitionAlert(
              content = CompletionNotificationMapper.fromPlanExhausted(segment.mode, plan.soundEnabled),
              soundUri = soundPreferences?.getNotificationSoundUri(),
            )
          }
        }
        CompletionAudioKind.NONE -> {
          notificationGateway?.showQuietComplete(
            CompletionNotificationMapper.fromPlanExhausted(segment.mode, false),
          )
        }
        CompletionAudioKind.TRANSITION_ONCE -> Unit
      }
    }

    BoundaryHandlingResult(
      outcome = BoundaryHandlingOutcome.EXHAUSTED,
      planId = plan.planId,
      planGeneration = plan.planGeneration,
      segmentIndex = segment.segmentIndex,
      stopReason = plan.terminalState.stopReason,
    )
  }

  /**
   * Conservative Stage D4 reboot/update recovery:
   * - Unconditionally cancels legacy notification ID `1001` (preserving D2 cleanup).
   * - Never resumes a timer or schedules future alarms after reboot.
   * - When an active plan exists (whether its deadline is future or already elapsed),
   *   cancels any leftover boundary alarm, marks the plan inactive preserving
   *   `highestPlanGeneration`, and records `interruptedByReboot` tagged with the
   *   exact `(planId, planGeneration)`.
   * - When missing, inactive, cancelled, completed, or corrupt/unreadable, emits
   *   NO unowned interruption event.
   */
  fun handleBootRecovery(nowMs: Long): BootRecoveryResult = withLock {
    val legacyCleanupOk = try {
      legacyCleaner?.cancelLegacyNotification1001()?.ok ?: true
    } catch (_: Exception) {
      false
    }

    val activePlanStore = planStore ?: return@withLock BootRecoveryResult(
      outcome = BootRecoveryOutcome.STORAGE_UNAVAILABLE,
      legacyCleanupOk = legacyCleanupOk,
      message = "Installed plan store is not configured",
    )

    val status = try {
      activePlanStore.load()
    } catch (e: Exception) {
      return@withLock BootRecoveryResult(
        outcome = BootRecoveryOutcome.STORAGE_UNAVAILABLE,
        legacyCleanupOk = legacyCleanupOk,
        message = e.message ?: "Failed to load installed plan store",
      )
    }
    if (status.health != InstalledPlanHealth.HEALTHY) {
      return@withLock BootRecoveryResult(
        outcome = BootRecoveryOutcome.STORAGE_UNAVAILABLE,
        legacyCleanupOk = legacyCleanupOk,
        message = status.errorMessage ?: "Installed plan store is ${status.health.id}",
      )
    }

    val snapshot = try {
      activePlanStore.getSnapshot()
    } catch (e: Exception) {
      return@withLock BootRecoveryResult(
        outcome = BootRecoveryOutcome.STORAGE_UNAVAILABLE,
        legacyCleanupOk = legacyCleanupOk,
        message = e.message ?: "Failed to read installed plan snapshot",
      )
    }

    if (!snapshot.active || snapshot.plan == null) {
      audioController?.stopForInterruption()
      notificationGateway?.cancelAlarmAlert()
      stopServiceAndClearError()
      return@withLock BootRecoveryResult(
        outcome = BootRecoveryOutcome.NO_ACTIVE_PLAN,
        legacyCleanupOk = legacyCleanupOk,
      )
    }

    val plan = snapshot.plan
    val currentIndex = snapshot.currentSegmentIndex
    val safeNowMs = maxOf(0L, nowMs)
    val hadElapsedBoundary = plan.segments[currentIndex].endMs <= safeNowMs

    alarmScheduler?.cancelSegment(plan.planGeneration, currentIndex)
    audioController?.stopForInterruption()
    notificationGateway?.cancelAlarmAlert()
    stopServiceAndClearError()
    try {
      activePlanStore.deactivatePlanIfMatching(plan.planId, plan.planGeneration)
    } catch (e: Exception) {
      return@withLock BootRecoveryResult(
        outcome = BootRecoveryOutcome.STORAGE_UNAVAILABLE,
        planId = plan.planId,
        planGeneration = plan.planGeneration,
        hadElapsedBoundary = hadElapsedBoundary,
        legacyCleanupOk = legacyCleanupOk,
        message = e.message ?: "Failed to deactivate plan on boot",
      )
    }

    val rebootEventId = PlanAlarmConstants.buildDeterministicEventId(
      planId = plan.planId,
      planGeneration = plan.planGeneration,
      suffix = "interruptedByReboot",
    )
    try {
      store.appendEvent(
        EventAppendRequest(
          eventId = rebootEventId,
          type = NativeEventType.INTERRUPTED_BY_REBOOT,
          planId = plan.planId,
          planGeneration = plan.planGeneration,
          occurredAtMs = safeNowMs,
        ),
      )
    } catch (e: NativeJournalException) {
      if (e.errorCode != JournalErrorCode.DUPLICATE_EVENT &&
        e.errorCode != JournalErrorCode.DUPLICATE_EVENT_ID
      ) {
        return@withLock BootRecoveryResult(
          outcome = BootRecoveryOutcome.JOURNAL_FAILED,
          planId = plan.planId,
          planGeneration = plan.planGeneration,
          hadElapsedBoundary = hadElapsedBoundary,
          legacyCleanupOk = legacyCleanupOk,
          message = e.message,
        )
      }
    }

    BootRecoveryResult(
      outcome = BootRecoveryOutcome.INTERRUPTED_ACTIVE_PLAN,
      planId = plan.planId,
      planGeneration = plan.planGeneration,
      hadElapsedBoundary = hadElapsedBoundary,
      legacyCleanupOk = legacyCleanupOk,
    )
  }

  /**
   * Handles API 31+ `ACTION_SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED`.
   *
   * When revoked mid-plan, emits `alarmPermissionLost` tagged with the active
   * `(planId, planGeneration)` and re-schedules the current segment via the
   * inexact `setAndAllowWhileIdle` fallback. When granted mid-plan, upgrades
   * the active boundary alarm to `setExactAndAllowWhileIdle`.
   */
  fun handleExactAlarmPermissionChanged(nowMs: Long): ExactAlarmPermissionResult = withLock {
    val activePlanStore = planStore ?: return@withLock ExactAlarmPermissionResult(
      outcome = ExactAlarmPermissionOutcome.STORAGE_UNAVAILABLE,
      message = "Installed plan store is not configured",
    )
    val scheduler = alarmScheduler ?: return@withLock ExactAlarmPermissionResult(
      outcome = ExactAlarmPermissionOutcome.NO_ACTIVE_PLAN,
      message = "Alarm scheduler is not configured",
    )

    val status = try {
      activePlanStore.load()
    } catch (e: Exception) {
      return@withLock ExactAlarmPermissionResult(
        outcome = ExactAlarmPermissionOutcome.STORAGE_UNAVAILABLE,
        message = e.message ?: "Failed to load installed plan store",
      )
    }
    if (status.health != InstalledPlanHealth.HEALTHY) {
      return@withLock ExactAlarmPermissionResult(
        outcome = ExactAlarmPermissionOutcome.STORAGE_UNAVAILABLE,
        message = status.errorMessage ?: "Installed plan store is ${status.health.id}",
      )
    }

    val snapshot = try {
      activePlanStore.getSnapshot()
    } catch (e: Exception) {
      return@withLock ExactAlarmPermissionResult(
        outcome = ExactAlarmPermissionOutcome.STORAGE_UNAVAILABLE,
        message = e.message ?: "Failed to read installed plan snapshot",
      )
    }

    if (!snapshot.active || snapshot.plan == null) {
      return@withLock ExactAlarmPermissionResult(
        outcome = ExactAlarmPermissionOutcome.NO_ACTIVE_PLAN,
      )
    }

    val plan = snapshot.plan
    val currentIndex = snapshot.currentSegmentIndex
    val segment = plan.segments[currentIndex]
    val canExact = scheduler.canScheduleExactAlarms()
    var eventRecorded = false

    if (!canExact) {
      val eventId = PlanAlarmConstants.buildDeterministicEventId(
        planId = plan.planId,
        planGeneration = plan.planGeneration,
        suffix = "alarmPermissionLost",
      )
      try {
        store.appendEvent(
          EventAppendRequest(
            eventId = eventId,
            type = NativeEventType.ALARM_PERMISSION_LOST,
            planId = plan.planId,
            planGeneration = plan.planGeneration,
            occurredAtMs = maxOf(0L, nowMs),
          ),
        )
        eventRecorded = true
      } catch (_: NativeJournalException) {
        // Proceed to keep the fallback alarm accurate even if duplicate/full.
      }
    }

    when (val scheduleResult = scheduler.scheduleSegment(plan, segment)) {
      is AlarmScheduleResult.Scheduled -> {
        try {
          activePlanStore.setActiveAlarmArmed(
            expectedPlanId = plan.planId,
            expectedPlanGeneration = plan.planGeneration,
            expectedSegmentIndex = currentIndex,
            armed = true,
          )
        } catch (_: Exception) {
          // Leave next load authoritative.
        }
        ExactAlarmPermissionResult(
          outcome = if (scheduleResult.mode == AlarmScheduleMode.EXACT) {
            ExactAlarmPermissionOutcome.REARMED_EXACT
          } else {
            ExactAlarmPermissionOutcome.DEGRADED_TO_INEXACT
          },
          planId = plan.planId,
          planGeneration = plan.planGeneration,
          eventRecorded = eventRecorded,
          scheduleMode = scheduleResult.mode,
        )
      }
      is AlarmScheduleResult.Failure -> {
        try {
          activePlanStore.setActiveAlarmArmed(
            expectedPlanId = plan.planId,
            expectedPlanGeneration = plan.planGeneration,
            expectedSegmentIndex = currentIndex,
            armed = false,
          )
        } catch (_: Exception) {
          // Leave next load authoritative.
        }
        ExactAlarmPermissionResult(
          outcome = ExactAlarmPermissionOutcome.SCHEDULE_FAILED,
          planId = plan.planId,
          planGeneration = plan.planGeneration,
          eventRecorded = eventRecorded,
          message = scheduleResult.message,
        )
      }
    }
  }

  /**
   * Handles best-effort Recents swipe-away (`TimerForegroundService.onTaskRemoved`).
   *
   * - Stops the foreground service and clears ongoing notification ID `2001`.
   * - When an active plan exists, cancels its armed alarm, deactivates the plan
   *   preserving `highestPlanGeneration`, and appends `INTERRUPTED_BY_TASK_REMOVED`
   *   tagged with the exact `(planId, planGeneration)`.
   * - When storage is unavailable/corrupt or no active plan exists, emits NO
   *   unowned interruption event.
   */
  fun handleTaskRemoved(nowMs: Long): TaskRemovedResult = withLock {
    audioController?.stopForInterruption()
    notificationGateway?.cancelAlarmAlert()
    val activePlanStore = planStore ?: run {
      stopServiceAndClearError()
      return@withLock TaskRemovedResult(
        outcome = TaskRemovedOutcome.STORAGE_UNAVAILABLE,
        message = "Installed plan store is not configured",
      )
    }

    val status = try {
      activePlanStore.load()
    } catch (e: Exception) {
      stopServiceAndClearError()
      return@withLock TaskRemovedResult(
        outcome = TaskRemovedOutcome.STORAGE_UNAVAILABLE,
        message = e.message ?: "Failed to load installed plan store",
      )
    }
    if (status.health != InstalledPlanHealth.HEALTHY) {
      stopServiceAndClearError()
      return@withLock TaskRemovedResult(
        outcome = TaskRemovedOutcome.STORAGE_UNAVAILABLE,
        message = status.errorMessage ?: "Installed plan store is ${status.health.id}",
      )
    }

    val snapshot = try {
      activePlanStore.getSnapshot()
    } catch (e: Exception) {
      stopServiceAndClearError()
      return@withLock TaskRemovedResult(
        outcome = TaskRemovedOutcome.STORAGE_UNAVAILABLE,
        message = e.message ?: "Failed to read installed plan snapshot",
      )
    }

    if (!snapshot.active || snapshot.plan == null) {
      stopServiceAndClearError()
      return@withLock TaskRemovedResult(outcome = TaskRemovedOutcome.NO_ACTIVE_PLAN)
    }

    val plan = snapshot.plan
    val currentIndex = snapshot.currentSegmentIndex
    alarmScheduler?.cancelSegment(plan.planGeneration, currentIndex)
    stopServiceAndClearError()

    try {
      activePlanStore.deactivatePlanIfMatching(plan.planId, plan.planGeneration)
    } catch (e: Exception) {
      return@withLock TaskRemovedResult(
        outcome = TaskRemovedOutcome.STORAGE_UNAVAILABLE,
        planId = plan.planId,
        planGeneration = plan.planGeneration,
        message = e.message ?: "Failed to deactivate plan on task removal",
      )
    }

    val eventId = PlanAlarmConstants.buildDeterministicEventId(
      planId = plan.planId,
      planGeneration = plan.planGeneration,
      suffix = "taskRemoved",
    )
    try {
      store.appendEvent(
        EventAppendRequest(
          eventId = eventId,
          type = NativeEventType.INTERRUPTED_BY_TASK_REMOVED,
          planId = plan.planId,
          planGeneration = plan.planGeneration,
          occurredAtMs = maxOf(0L, nowMs),
        ),
      )
    } catch (e: NativeJournalException) {
      if (e.errorCode != JournalErrorCode.DUPLICATE_EVENT &&
        e.errorCode != JournalErrorCode.DUPLICATE_EVENT_ID
      ) {
        return@withLock TaskRemovedResult(
          outcome = TaskRemovedOutcome.JOURNAL_FAILED,
          planId = plan.planId,
          planGeneration = plan.planGeneration,
          message = e.message,
        )
      }
    }

    TaskRemovedResult(
      outcome = TaskRemovedOutcome.INTERRUPTED_ACTIVE_PLAN,
      planId = plan.planId,
      planGeneration = plan.planGeneration,
    )
  }

  /**
   * Handles a notification shade action delivered by [NotificationActionReceiver].
   *
   * - `SKIP` (reserved) returns `IGNORED_DEFERRED` without mutating plans, alarms,
   *   service state, audio, or the journal.
   * - `DISMISS_ALARM` (Stage D6) stops any matching active persistent alarm and
   *   clears alarm notification ID `2003` without resuming, advancing, or mutating
   *   the journal. Stale actions targeting a different alarm return
   *   `IGNORED_STALE_PLAN` with zero side effects.
   * - `PAUSE` and `STOP` both share the conservative non-resetting, non-skipping
   *   paused contract: stop any alarm, cancel boundary alarm, deactivate matching
   *   plan preserving `highestPlanGeneration`, stop the service (removing ID `2001`),
   *   and journal `INTERRUPTED_BY_TASK_REMOVED` tagged with the exact
   *   `(planId, planGeneration)`.
   * - Stale actions targeting a replaced/different plan return `IGNORED_STALE_PLAN`
   *   with zero side effects.
   */
  fun handleNotificationAction(
    action: NotificationAction,
    expectedPlanId: String,
    expectedPlanGeneration: Long,
    nowMs: Long,
  ): NotificationActionResult = withLock {
    if (action == NotificationAction.SKIP) {
      return@withLock NotificationActionResult(
        outcome = NotificationActionOutcome.IGNORED_DEFERRED,
        action = action,
        planId = expectedPlanId,
        planGeneration = expectedPlanGeneration,
      )
    }

    if (action == NotificationAction.DISMISS_ALARM) {
      val dismissOutcome = audioController?.dismissAlarm(
        expectedPlanId = expectedPlanId,
        expectedPlanGeneration = expectedPlanGeneration,
      ) ?: AlarmDismissOutcome.NOT_PLAYING
      return@withLock when (dismissOutcome) {
        AlarmDismissOutcome.DISMISSED -> {
          notificationGateway?.cancelAlarmAlert()
          if (!hasActivePlanQuietly()) {
            stopServiceAndClearError()
          }
          NotificationActionResult(
            outcome = NotificationActionOutcome.DISMISSED_ALARM,
            action = action,
            planId = expectedPlanId,
            planGeneration = expectedPlanGeneration,
          )
        }
        AlarmDismissOutcome.IGNORED_STALE_ALARM -> {
          NotificationActionResult(
            outcome = NotificationActionOutcome.IGNORED_STALE_PLAN,
            action = action,
            planId = expectedPlanId,
            planGeneration = expectedPlanGeneration,
          )
        }
        AlarmDismissOutcome.NOT_PLAYING -> {
          if (!hasActivePlanQuietly()) {
            notificationGateway?.cancelAlarmAlert()
          }
          NotificationActionResult(
            outcome = NotificationActionOutcome.IGNORED_INACTIVE,
            action = action,
            planId = expectedPlanId,
            planGeneration = expectedPlanGeneration,
          )
        }
      }
    }

    if (!action.isImplementedInD5) {
      return@withLock NotificationActionResult(
        outcome = NotificationActionOutcome.IGNORED_DEFERRED,
        action = action,
        planId = expectedPlanId,
        planGeneration = expectedPlanGeneration,
      )
    }

    val activePlanStore = planStore ?: return@withLock NotificationActionResult(
      outcome = NotificationActionOutcome.FAILED_STORAGE,
      action = action,
      planId = expectedPlanId,
      planGeneration = expectedPlanGeneration,
      message = "Installed plan store is not configured",
    )

    val status = try {
      activePlanStore.load()
    } catch (e: Exception) {
      return@withLock NotificationActionResult(
        outcome = NotificationActionOutcome.FAILED_STORAGE,
        action = action,
        planId = expectedPlanId,
        planGeneration = expectedPlanGeneration,
        message = e.message ?: "Failed to load installed plan store",
      )
    }
    if (status.health != InstalledPlanHealth.HEALTHY) {
      return@withLock NotificationActionResult(
        outcome = NotificationActionOutcome.FAILED_STORAGE,
        action = action,
        planId = expectedPlanId,
        planGeneration = expectedPlanGeneration,
        message = status.errorMessage ?: "Installed plan store is ${status.health.id}",
      )
    }

    val snapshot = try {
      activePlanStore.getSnapshot()
    } catch (e: Exception) {
      return@withLock NotificationActionResult(
        outcome = NotificationActionOutcome.FAILED_STORAGE,
        action = action,
        planId = expectedPlanId,
        planGeneration = expectedPlanGeneration,
        message = e.message ?: "Failed to read installed plan snapshot",
      )
    }

    if (!snapshot.active || snapshot.plan == null) {
      audioController?.stopForInterruption()
      notificationGateway?.cancelAlarmAlert()
      stopServiceAndClearError()
      return@withLock NotificationActionResult(
        outcome = NotificationActionOutcome.IGNORED_INACTIVE,
        action = action,
        planId = expectedPlanId,
        planGeneration = expectedPlanGeneration,
      )
    }

    val plan = snapshot.plan
    if (plan.planId != expectedPlanId || plan.planGeneration != expectedPlanGeneration) {
      return@withLock NotificationActionResult(
        outcome = NotificationActionOutcome.IGNORED_STALE_PLAN,
        action = action,
        planId = expectedPlanId,
        planGeneration = expectedPlanGeneration,
      )
    }

    alarmScheduler?.cancelSegment(plan.planGeneration, snapshot.currentSegmentIndex)
    audioController?.stopForInterruption()
    notificationGateway?.cancelAlarmAlert()
    stopServiceAndClearError()

    try {
      activePlanStore.deactivatePlanIfMatching(plan.planId, plan.planGeneration)
    } catch (e: Exception) {
      return@withLock NotificationActionResult(
        outcome = NotificationActionOutcome.FAILED_STORAGE,
        action = action,
        planId = plan.planId,
        planGeneration = plan.planGeneration,
        message = e.message ?: "Failed to deactivate plan for notification action",
      )
    }

    val suffix = when (action) {
      NotificationAction.PAUSE -> "notifPause"
      NotificationAction.STOP -> "notifStop"
      else -> error("Unsupported D5 notification action: $action")
    }
    val eventId = PlanAlarmConstants.buildDeterministicEventId(
      planId = plan.planId,
      planGeneration = plan.planGeneration,
      suffix = suffix,
    )
    try {
      store.appendEvent(
        EventAppendRequest(
          eventId = eventId,
          type = NativeEventType.INTERRUPTED_BY_TASK_REMOVED,
          planId = plan.planId,
          planGeneration = plan.planGeneration,
          occurredAtMs = maxOf(0L, nowMs),
        ),
      )
    } catch (e: NativeJournalException) {
      if (e.errorCode != JournalErrorCode.DUPLICATE_EVENT &&
        e.errorCode != JournalErrorCode.DUPLICATE_EVENT_ID
      ) {
        return@withLock NotificationActionResult(
          outcome = NotificationActionOutcome.FAILED_JOURNAL,
          action = action,
          planId = plan.planId,
          planGeneration = plan.planGeneration,
          message = e.message,
        )
      }
    }

    NotificationActionResult(
      outcome = NotificationActionOutcome.APPLIED_PAUSED,
      action = action,
      planId = plan.planId,
      planGeneration = plan.planGeneration,
    )
  }

  private fun startOrUpdateServiceForPlan(plan: TransitionPlan, segmentIndex: Int) {
    val controller = serviceController ?: return
    val content = OngoingNotificationMapper.fromPlan(plan, segmentIndex) ?: return
    lastServiceStartError = when (val result = controller.startOrUpdate(content)) {
      is TimerServiceStartResult.Started -> null
      is TimerServiceStartResult.Failure -> result
    }
  }

  private fun stopServiceAndClearError() {
    serviceController?.stop()
    lastServiceStartError = null
  }

  private fun hasActivePlanQuietly(): Boolean {
    val activePlanStore = planStore ?: return false
    return try {
      activePlanStore.getSnapshot().active
    } catch (_: Exception) {
      false
    }
  }

  private fun tryDeactivateQuietly(
    activePlanStore: InstalledPlanStore,
    planId: String,
    planGeneration: Long,
  ) {
    try {
      activePlanStore.deactivatePlanIfMatching(planId, planGeneration)
    } catch (_: Exception) {
      // Best-effort cleanup only.
    }
  }

  private fun requirePlanStore(): InstalledPlanStore {
    return planStore ?: throw InstalledPlanException(
      PlanErrorCode.PLAN_STORAGE_IO_ERROR,
      "Installed plan store is not configured",
      health = InstalledPlanHealth.IO_ERROR,
    )
  }

  private inline fun <T> withLock(block: () -> T): T {
    lock.lock()
    try {
      return block()
    } finally {
      lock.unlock()
    }
  }

  internal fun isHeldByCurrentThread(): Boolean = lock.isHeldByCurrentThread

  companion object {
    @Volatile
    private var sharedInstance: BackgroundExecutionCoordinator? = null

    /**
     * Returns the process-wide [BackgroundExecutionCoordinator] backed by
     * `context.applicationContext.noBackupFilesDir/tawt_bg/{event_journal.v1.json, installed_plan.v1.json}`.
     *
     * Always uses `applicationContext` so no `Activity` reference is retained.
     */
    fun getInstance(context: Context): BackgroundExecutionCoordinator {
      sharedInstance?.let { return it }
      return synchronized(this) {
        sharedInstance ?: run {
          val appContext = context.applicationContext
          val journalFileIO = AtomicJournalFileIO.forAndroid(appContext)
          val store = NativeEventJournalStore(journalFileIO)
          val bgDir = File(appContext.noBackupFilesDir, InstalledPlanConstants.STORAGE_DIR_NAME)
          val planFileIO = AtomicJournalFileIO(
            directory = bgDir,
            fileName = InstalledPlanConstants.PLAN_FILE_NAME,
            fileOps = AndroidAtomicFileOps(),
          )
          val planStore = InstalledPlanStore(planFileIO)
          val alarmScheduler = PlanAlarmScheduler(AndroidAlarmManagerGateway(appContext))
          val legacyCleaner = AndroidLegacyNotificationCleanup(appContext)
          val serviceController = AndroidTimerServiceController(appContext)
          val soundPreferences = AndroidSoundPreferencesStore(appContext)
          val notificationGateway = AndroidTimerNotificationManager(appContext)
          val audioController = AlarmAudioController(
            soundPreferences = soundPreferences,
            playbackGateway = AndroidAlarmPlaybackGateway(appContext),
          )
          BackgroundExecutionCoordinator(
            store = store,
            planStore = planStore,
            alarmScheduler = alarmScheduler,
            legacyCleaner = legacyCleaner,
            serviceController = serviceController,
            audioController = audioController,
            notificationGateway = notificationGateway,
            soundPreferences = soundPreferences,
          ).also { sharedInstance = it }
        }
      }
    }
  }
}

/** Outcome returned by [BackgroundExecutionCoordinator.handleBoundary]. */
enum class BoundaryHandlingOutcome {
  ADVANCED,
  ADVANCED_SCHEDULE_FAILED,
  EXHAUSTED,
  IGNORED_INACTIVE,
  IGNORED_STALE_PLAN,
  IGNORED_INVALID_SEGMENT,
  IGNORED_SEGMENT_MISMATCH,
  IGNORED_OUT_OF_ORDER,
  IGNORED_DUPLICATE,
  FAILED_STORAGE,
  FAILED_JOURNAL,
}

data class BoundaryHandlingResult(
  val outcome: BoundaryHandlingOutcome,
  val planId: String? = null,
  val planGeneration: Long? = null,
  val segmentIndex: Int? = null,
  val nextSegmentIndex: Int? = null,
  val scheduleMode: AlarmScheduleMode? = null,
  val stopReason: TransitionPlanStopReason? = null,
  val message: String? = null,
)

/** Outcome returned by [BackgroundExecutionCoordinator.handleBootRecovery]. */
enum class BootRecoveryOutcome {
  NO_ACTIVE_PLAN,
  INTERRUPTED_ACTIVE_PLAN,
  STORAGE_UNAVAILABLE,
  JOURNAL_FAILED,
}

data class BootRecoveryResult(
  val outcome: BootRecoveryOutcome,
  val planId: String? = null,
  val planGeneration: Long? = null,
  val hadElapsedBoundary: Boolean = false,
  val legacyCleanupOk: Boolean = true,
  val message: String? = null,
)

/** Outcome returned by [BackgroundExecutionCoordinator.handleExactAlarmPermissionChanged]. */
enum class ExactAlarmPermissionOutcome {
  NO_ACTIVE_PLAN,
  REARMED_EXACT,
  DEGRADED_TO_INEXACT,
  SCHEDULE_FAILED,
  STORAGE_UNAVAILABLE,
}

data class ExactAlarmPermissionResult(
  val outcome: ExactAlarmPermissionOutcome,
  val planId: String? = null,
  val planGeneration: Long? = null,
  val eventRecorded: Boolean = false,
  val scheduleMode: AlarmScheduleMode? = null,
  val message: String? = null,
)

/** Outcome returned by [BackgroundExecutionCoordinator.handleTaskRemoved]. */
enum class TaskRemovedOutcome {
  NO_ACTIVE_PLAN,
  INTERRUPTED_ACTIVE_PLAN,
  STORAGE_UNAVAILABLE,
  JOURNAL_FAILED,
}

data class TaskRemovedResult(
  val outcome: TaskRemovedOutcome,
  val planId: String? = null,
  val planGeneration: Long? = null,
  val message: String? = null,
)

/** Outcome returned by [BackgroundExecutionCoordinator.handleNotificationAction]. */
enum class NotificationActionOutcome {
  APPLIED_PAUSED,
  DISMISSED_ALARM,
  IGNORED_DEFERRED,
  IGNORED_INACTIVE,
  IGNORED_STALE_PLAN,
  FAILED_STORAGE,
  FAILED_JOURNAL,
}

data class NotificationActionResult(
  val outcome: NotificationActionOutcome,
  val action: NotificationAction,
  val planId: String? = null,
  val planGeneration: Long? = null,
  val message: String? = null,
)
