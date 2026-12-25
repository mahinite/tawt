package dev.tawt.tawt.background

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.io.IOException
import java.nio.charset.StandardCharsets
import java.nio.file.Files

private class D4JvmFileOps : AtomicFileOps {
  override fun ensureDirectory(dir: File) = ensureDirectoryCommon(dir)
  override fun readBytesBounded(file: File, maxBytes: Int): ByteArray? =
    readBytesBoundedCommon(file, maxBytes)
  override fun fileSizeBytes(file: File): Long = fileSizeBytesCommon(file)
  override fun writeTempAndSync(tempFile: File, bytes: ByteArray) =
    writeTempAndSyncCommon(tempFile, bytes)
  override fun atomicRename(source: File, target: File) {
    if (target.exists()) target.delete()
    if (!source.renameTo(target)) throw IOException("rename failed")
  }
  override fun syncDirectory(dir: File) = Unit
  override fun deleteQuietly(file: File) = deleteQuietlyCommon(file)
}

private class D4FakeAlarmGateway(
  var exactAllowed: Boolean = true,
  var failSchedule: Boolean = false,
) : AlarmManagerGateway {
  val exactScheduled = ArrayList<PlanBoundaryTrigger>()
  val inexactScheduled = ArrayList<PlanBoundaryTrigger>()
  val cancelled = ArrayList<Pair<Long, Int>>()

  override fun canScheduleExactAlarms(): Boolean = exactAllowed

  override fun scheduleExact(trigger: PlanBoundaryTrigger) {
    if (failSchedule) throw IllegalStateException("schedule failed")
    exactScheduled.add(trigger)
  }

  override fun scheduleInexact(trigger: PlanBoundaryTrigger) {
    if (failSchedule) throw IllegalStateException("schedule failed")
    inexactScheduled.add(trigger)
  }

  override fun cancel(planGeneration: Long, segmentIndex: Int): Boolean {
    cancelled.add(planGeneration to segmentIndex)
    return true
  }
}

private class D4FakeLegacyCleaner : LegacyNotificationCleaner {
  var cancelCalls: Int = 0
  override fun cancelLegacyNotification1001(): LegacyNotificationCleanupResult {
    cancelCalls++
    return LegacyNotificationCleanupResult(
      notificationId = 1001,
      displayedNotificationCancelled = true,
      scheduledAlarmFound = false,
      scheduledAlarmCancelled = false,
      errors = emptyList(),
    )
  }
}

class StageD4ExecutionTest {
  private val baseStartMs = 1_767_268_800_000L

  private fun newHarness(
    dir: File,
    exactAllowed: Boolean = true,
    failSchedule: Boolean = false,
  ): Triple<BackgroundExecutionCoordinator, D4FakeAlarmGateway, D4FakeLegacyCleaner> {
    val ops = D4JvmFileOps()
    val journalStore = NativeEventJournalStore(AtomicJournalFileIO(dir, JournalConstants.JOURNAL_FILE_NAME, ops))
    val planStore = InstalledPlanStore(AtomicJournalFileIO(dir, InstalledPlanConstants.PLAN_FILE_NAME, ops))
    val gateway = D4FakeAlarmGateway(exactAllowed = exactAllowed, failSchedule = failSchedule)
    val cleaner = D4FakeLegacyCleaner()
    val coordinator = BackgroundExecutionCoordinator(
      store = journalStore,
      planStore = planStore,
      alarmScheduler = PlanAlarmScheduler(gateway),
      legacyCleaner = cleaner,
    )
    return Triple(coordinator, gateway, cleaner)
  }

  private fun singleSegmentPlan(
    planId: String = "plan-1",
    planGeneration: Long = 1L,
    startMs: Long = baseStartMs,
  ): TransitionPlan = TransitionPlan(
    planId = planId,
    planGeneration = planGeneration,
    createdAtMs = startMs,
    sourceAggregateRevision = 1L,
    soundEnabled = true,
    segments = listOf(
      TransitionSegment(0, "$planId:0", NativeTimerMode.POMODORO, 0, startMs, startMs + 1_500_000L, 1_500, false),
    ),
    terminalState = TerminalPausedState(
      mode = NativeTimerMode.SHORT_BREAK,
      cycleCount = 0,
      remainingSeconds = 300,
      stopReason = TransitionPlanStopReason.AUTO_START_DISABLED,
    ),
  )

  private fun multiSegmentPlan(
    planId: String = "plan-multi",
    planGeneration: Long = 2L,
    startMs: Long = baseStartMs,
  ): TransitionPlan {
    val seg0End = startMs + 1_500_000L
    val seg1End = seg0End + 300_000L
    return TransitionPlan(
      planId = planId,
      planGeneration = planGeneration,
      createdAtMs = startMs,
      sourceAggregateRevision = 2L,
      soundEnabled = true,
      segments = listOf(
        TransitionSegment(0, "$planId:0", NativeTimerMode.POMODORO, 0, startMs, seg0End, 1_500, true),
        TransitionSegment(1, "$planId:1", NativeTimerMode.SHORT_BREAK, 0, seg0End, seg1End, 300, false),
      ),
      terminalState = TerminalPausedState(
        mode = NativeTimerMode.POMODORO,
        cycleCount = 1,
        remainingSeconds = 1_500,
        stopReason = TransitionPlanStopReason.PLAN_EXHAUSTED,
      ),
    )
  }

  private fun triggerFor(plan: TransitionPlan, segmentIndex: Int): PlanBoundaryTrigger {
    val seg = plan.segments[segmentIndex]
    return PlanBoundaryTrigger(
      planId = plan.planId,
      planGeneration = plan.planGeneration,
      segmentId = seg.segmentId,
      segmentIndex = seg.segmentIndex,
      expectedMode = seg.mode,
      expectedCycleCount = seg.cycleCount,
      scheduledAtMs = seg.endMs,
    )
  }

  @Test
  fun installReplaceAndCancelManageAlarmsAndStoredArmedState() {
    val dir = Files.createTempDirectory("tawt-d4-install-").toFile()
    try {
      val (coordinator, gateway, _) = newHarness(dir)
      val p1 = singleSegmentPlan("plan-A", 1L)
      val r1 = coordinator.installPlan(TransitionPlanJsonCodec.encodePlan(p1))
      assertTrue(r1.installed)
      assertTrue(r1.status.active)
      assertTrue(r1.status.activeAlarmArmed)
      assertEquals(1, gateway.exactScheduled.size)
      assertEquals(1L, gateway.exactScheduled[0].planGeneration)

      // Replace plan A with plan B: cancels A(1,0), schedules B(2,0).
      val p2 = multiSegmentPlan("plan-B", 2L)
      val r2 = coordinator.installPlan(TransitionPlanJsonCodec.encodePlan(p2))
      assertTrue(r2.status.active)
      assertEquals("plan-B", r2.status.planId)
      assertTrue(r2.status.activeAlarmArmed)
      assertTrue(gateway.cancelled.contains(1L to 0))
      assertEquals(2L, gateway.exactScheduled.last().planGeneration)

      // Old boundary for replaced plan A is ignored with zero events.
      val staleResult = coordinator.handleBoundary(triggerFor(p1, 0), p1.segments[0].endMs + 100L)
      assertEquals(BoundaryHandlingOutcome.IGNORED_STALE_PLAN, staleResult.outcome)
      assertFalse(coordinator.hasPendingEvents())

      // Cancel plan B before boundary: cancels B(2,0), marks inactive.
      val cancel = coordinator.cancelPlan(2L, "userPaused")
      assertTrue(cancel.wasActive)
      assertFalse(cancel.status.active)
      assertFalse(cancel.status.activeAlarmArmed)
      assertTrue(gateway.cancelled.contains(2L to 0))

      // Boundary delivered after cancel is ignored cleanly.
      val afterCancel = coordinator.handleBoundary(triggerFor(p2, 0), p2.segments[0].endMs + 100L)
      assertEquals(BoundaryHandlingOutcome.IGNORED_INACTIVE, afterCancel.outcome)
      assertFalse(coordinator.hasPendingEvents())
    } finally {
      dir.deleteRecursively()
    }
  }

  @Test
  fun schedulingFailureOnInstallAndRearmPersistsActiveAlarmArmedFalse() {
    val dir = Files.createTempDirectory("tawt-d4-sched-fail-").toFile()
    try {
      val (coordinator, gateway, _) = newHarness(dir, failSchedule = true)
      val p1 = singleSegmentPlan("plan-fail", 1L)
      val r1 = coordinator.installPlan(TransitionPlanJsonCodec.encodePlan(p1))
      assertTrue(r1.installed)
      assertTrue(r1.status.active)
      assertFalse(r1.status.activeAlarmArmed)

      // Re-arm once OS scheduling succeeds again.
      gateway.failSchedule = false
      val rearm = coordinator.scheduleActivePlanAlarm()
      assertTrue(rearm is AlarmScheduleResult.Scheduled)
      assertTrue(coordinator.getInstalledPlanStatus().activeAlarmArmed)
    } finally {
      dir.deleteRecursively()
    }
  }

  @Test
  fun multiSegmentBoundaryAdvancesThenExhaustsWithDelayedAndDuplicateHandling() {
    val dir = Files.createTempDirectory("tawt-d4-boundary-").toFile()
    try {
      val (coordinator, gateway, _) = newHarness(dir)
      val plan = multiSegmentPlan("plan-m", 5L)
      coordinator.installPlan(TransitionPlanJsonCodec.encodePlan(plan))

      // Out-of-order future segment 1 ignored.
      val earlySeg1 = coordinator.handleBoundary(triggerFor(plan, 1), plan.segments[0].endMs)
      assertEquals(BoundaryHandlingOutcome.IGNORED_OUT_OF_ORDER, earlySeg1.outcome)
      assertFalse(coordinator.hasPendingEvents())

      // Delayed boundary for segment 0 (arrived 45s late).
      val lateTime = plan.segments[0].endMs + 45_000L
      val adv = coordinator.handleBoundary(triggerFor(plan, 0), lateTime)
      assertEquals(BoundaryHandlingOutcome.ADVANCED, adv.outcome)
      assertEquals(1, adv.nextSegmentIndex)
      assertEquals(AlarmScheduleMode.EXACT, adv.scheduleMode)

      val snapAfterAdv = coordinator.getInstalledPlanSnapshot()
      assertTrue(snapAfterAdv.active)
      assertEquals(1, snapAfterAdv.currentSegmentIndex)
      assertTrue(snapAfterAdv.activeAlarmArmed)
      assertEquals(1, gateway.exactScheduled.last().segmentIndex)

      // Duplicate delivery of segment 0 ignored safely.
      val dupSeg0 = coordinator.handleBoundary(triggerFor(plan, 0), lateTime + 500L)
      assertEquals(BoundaryHandlingOutcome.IGNORED_DUPLICATE, dupSeg0.outcome)

      // Verify exact journal events so far: BOUNDARY_REACHED(0) with original scheduledAtMs, TRANSITION_EXECUTED(1).
      val eventsAfterSeg0 = coordinator.readPendingEvents().events
      assertEquals(2, eventsAfterSeg0.size)
      assertEquals(NativeEventType.BOUNDARY_REACHED, eventsAfterSeg0[0].type)
      assertEquals(plan.segments[0].endMs, eventsAfterSeg0[0].scheduledAtMs)
      assertEquals(lateTime, eventsAfterSeg0[0].occurredAtMs)
      assertEquals(NativeEventType.TRANSITION_EXECUTED, eventsAfterSeg0[1].type)
      assertEquals(plan.segments[1].startMs, eventsAfterSeg0[1].scheduledAtMs)

      // Final segment 1 completes -> PLAN_EXHAUSTED, alarm cancelled, plan deactivated.
      val seg1Done = coordinator.handleBoundary(triggerFor(plan, 1), plan.segments[1].endMs + 200L)
      assertEquals(BoundaryHandlingOutcome.EXHAUSTED, seg1Done.outcome)
      assertEquals(TransitionPlanStopReason.PLAN_EXHAUSTED, seg1Done.stopReason)

      val finalStatus = coordinator.getInstalledPlanStatus()
      assertFalse(finalStatus.active)
      assertFalse(finalStatus.activeAlarmArmed)
      assertEquals(5L, finalStatus.highestPlanGeneration)
      assertTrue(gateway.cancelled.contains(5L to 1))

      // Duplicate delivery after exhaustion ignored safely.
      val dupSeg1 = coordinator.handleBoundary(triggerFor(plan, 1), plan.segments[1].endMs + 1_000L)
      assertEquals(BoundaryHandlingOutcome.IGNORED_INACTIVE, dupSeg1.outcome)

      val allEvents = coordinator.readPendingEvents().events
      assertEquals(4, allEvents.size)
      assertEquals(NativeEventType.BOUNDARY_REACHED, allEvents[2].type)
      assertEquals(NativeEventType.PLAN_EXHAUSTED, allEvents[3].type)
    } finally {
      dir.deleteRecursively()
    }
  }

  @Test
  fun nextSegmentScheduleFailureLeavesActiveAlarmArmedFalse() {
    val dir = Files.createTempDirectory("tawt-d4-adv-fail-").toFile()
    try {
      val (coordinator, gateway, _) = newHarness(dir)
      val plan = multiSegmentPlan("plan-af", 6L)
      coordinator.installPlan(TransitionPlanJsonCodec.encodePlan(plan))

      gateway.failSchedule = true
      val res = coordinator.handleBoundary(triggerFor(plan, 0), plan.segments[0].endMs)
      assertEquals(BoundaryHandlingOutcome.ADVANCED_SCHEDULE_FAILED, res.outcome)
      assertEquals(1, coordinator.getInstalledPlanSnapshot().currentSegmentIndex)
      assertFalse(coordinator.getInstalledPlanStatus().activeAlarmArmed)
    } finally {
      dir.deleteRecursively()
    }
  }

  @Test
  fun segmentMismatchIsIgnoredWithoutEventsOrCursorChange() {
    val dir = Files.createTempDirectory("tawt-d4-mismatch-").toFile()
    try {
      val (coordinator, _, _) = newHarness(dir)
      val plan = singleSegmentPlan("plan-mm", 1L)
      coordinator.installPlan(TransitionPlanJsonCodec.encodePlan(plan))

      val wrongTrigger = triggerFor(plan, 0).copy(expectedCycleCount = 99)
      val res = coordinator.handleBoundary(wrongTrigger, plan.segments[0].endMs)
      assertEquals(BoundaryHandlingOutcome.IGNORED_SEGMENT_MISMATCH, res.outcome)
      assertTrue(coordinator.getInstalledPlanStatus().active)
      assertFalse(coordinator.hasPendingEvents())
    } finally {
      dir.deleteRecursively()
    }
  }

  @Test
  fun bootRecoveryCoversMissingInactiveFutureElapsedCompletedAndCorruptPlans() {
    val dirMissing = Files.createTempDirectory("tawt-d4-boot-missing-").toFile()
    val dirActiveFuture = Files.createTempDirectory("tawt-d4-boot-future-").toFile()
    val dirActiveElapsed = Files.createTempDirectory("tawt-d4-boot-elapsed-").toFile()
    val dirCorrupt = Files.createTempDirectory("tawt-d4-boot-corrupt-").toFile()
    try {
      // 1. Missing plan -> no event, legacy 1001 cancelled.
      val (cMissing, gMissing, clMissing) = newHarness(dirMissing)
      val rMissing = cMissing.handleBootRecovery(baseStartMs)
      assertEquals(BootRecoveryOutcome.NO_ACTIVE_PLAN, rMissing.outcome)
      assertEquals(1, clMissing.cancelCalls)
      assertTrue(gMissing.exactScheduled.isEmpty())
      assertFalse(cMissing.hasPendingEvents())

      // 2. Active plan with future deadline -> cancel alarm, deactivate, emit owned interruptedByReboot, NO resume.
      val (cFuture, gFuture, clFuture) = newHarness(dirActiveFuture)
      val pFuture = multiSegmentPlan("plan-boot-f", 10L)
      cFuture.installPlan(TransitionPlanJsonCodec.encodePlan(pFuture))
      val scheduledBeforeBoot = gFuture.exactScheduled.size

      val rFuture = cFuture.handleBootRecovery(pFuture.segments[0].startMs + 60_000L)
      assertEquals(BootRecoveryOutcome.INTERRUPTED_ACTIVE_PLAN, rFuture.outcome)
      assertFalse(rFuture.hadElapsedBoundary)
      assertEquals(1, clFuture.cancelCalls)
      assertFalse(cFuture.getInstalledPlanStatus().active)
      assertEquals(10L, cFuture.getInstalledPlanStatus().highestPlanGeneration)
      assertEquals(scheduledBeforeBoot, gFuture.exactScheduled.size)
      assertTrue(gFuture.cancelled.contains(10L to 0))
      val bootEventsF = cFuture.readPendingEvents().events
      assertEquals(1, bootEventsF.size)
      assertEquals(NativeEventType.INTERRUPTED_BY_REBOOT, bootEventsF[0].type)
      assertEquals("plan-boot-f", bootEventsF[0].planId)
      assertEquals(10L, bootEventsF[0].planGeneration)

      // Repeated boot after deactivation -> NO_ACTIVE_PLAN, no extra event.
      val rRepeat = cFuture.handleBootRecovery(pFuture.segments[0].startMs + 120_000L)
      assertEquals(BootRecoveryOutcome.NO_ACTIVE_PLAN, rRepeat.outcome)
      assertEquals(1, cFuture.readPendingEvents().events.size)

      // 3. Active plan with elapsed deadline -> conservative interruptedByReboot (hadElapsedBoundary = true), no synthetic boundary.
      val (cElapsed, gElapsed, _) = newHarness(dirActiveElapsed)
      val pElapsed = multiSegmentPlan("plan-boot-e", 11L)
      cElapsed.installPlan(TransitionPlanJsonCodec.encodePlan(pElapsed))
      val rElapsed = cElapsed.handleBootRecovery(pElapsed.segments[1].endMs + 10_000L)
      assertEquals(BootRecoveryOutcome.INTERRUPTED_ACTIVE_PLAN, rElapsed.outcome)
      assertTrue(rElapsed.hadElapsedBoundary)
      assertFalse(cElapsed.getInstalledPlanStatus().active)
      assertTrue(gElapsed.cancelled.contains(11L to 0))
      val bootEventsE = cElapsed.readPendingEvents().events
      assertEquals(1, bootEventsE.size)
      assertEquals(NativeEventType.INTERRUPTED_BY_REBOOT, bootEventsE[0].type)
      assertEquals(11L, bootEventsE[0].planGeneration)

      // 4. Corrupt stored plan -> untouched, STORAGE_UNAVAILABLE, no unowned event, legacy 1001 cleaned.
      val corruptFile = File(dirCorrupt, InstalledPlanConstants.PLAN_FILE_NAME)
      val corruptText = "{broken-plan-json"
      corruptFile.writeText(corruptText, StandardCharsets.UTF_8)
      val (cCorrupt, _, clCorrupt) = newHarness(dirCorrupt)
      val rCorrupt = cCorrupt.handleBootRecovery(baseStartMs)
      assertEquals(BootRecoveryOutcome.STORAGE_UNAVAILABLE, rCorrupt.outcome)
      assertEquals(1, clCorrupt.cancelCalls)
      assertEquals(corruptText, corruptFile.readText(StandardCharsets.UTF_8))
      assertFalse(cCorrupt.hasPendingEvents())
    } finally {
      dirMissing.deleteRecursively()
      dirActiveFuture.deleteRecursively()
      dirActiveElapsed.deleteRecursively()
      dirCorrupt.deleteRecursively()
    }
  }

  @Test
  fun exactAlarmPermissionRevokedDegradesToInexactAndJournalsEvent() {
    val dir = Files.createTempDirectory("tawt-d4-perm-").toFile()
    try {
      val (coordinator, gateway, _) = newHarness(dir, exactAllowed = true)
      val plan = singleSegmentPlan("plan-perm", 8L)
      coordinator.installPlan(TransitionPlanJsonCodec.encodePlan(plan))
      assertEquals(1, gateway.exactScheduled.size)

      // Revoke mid-plan.
      gateway.exactAllowed = false
      val revoked = coordinator.handleExactAlarmPermissionChanged(baseStartMs + 5_000L)
      assertEquals(ExactAlarmPermissionOutcome.DEGRADED_TO_INEXACT, revoked.outcome)
      assertTrue(revoked.eventRecorded)
      assertEquals(AlarmScheduleMode.INEXACT, revoked.scheduleMode)
      assertEquals(1, gateway.inexactScheduled.size)
      assertTrue(coordinator.getInstalledPlanStatus().activeAlarmArmed)

      val events = coordinator.readPendingEvents().events
      assertEquals(1, events.size)
      assertEquals(NativeEventType.ALARM_PERMISSION_LOST, events[0].type)
      assertEquals("plan-perm", events[0].planId)
      assertEquals(8L, events[0].planGeneration)

      // Re-grant mid-plan -> upgrades back to exact without emitting another loss event.
      gateway.exactAllowed = true
      val granted = coordinator.handleExactAlarmPermissionChanged(baseStartMs + 10_000L)
      assertEquals(ExactAlarmPermissionOutcome.REARMED_EXACT, granted.outcome)
      assertFalse(granted.eventRecorded)
      assertEquals(2, gateway.exactScheduled.size)
      assertEquals(1, coordinator.readPendingEvents().events.size)
    } finally {
      dir.deleteRecursively()
    }
  }

  @Test
  fun singleSegmentAutoStartDisabledReachesTerminalExhaustedStateCleanly() {
    val dir = Files.createTempDirectory("tawt-d4-single-").toFile()
    try {
      val (coordinator, gateway, _) = newHarness(dir)
      val plan = singleSegmentPlan("plan-s", 1L)
      coordinator.installPlan(TransitionPlanJsonCodec.encodePlan(plan))

      val res = coordinator.handleBoundary(triggerFor(plan, 0), plan.segments[0].endMs)
      assertEquals(BoundaryHandlingOutcome.EXHAUSTED, res.outcome)
      assertEquals(TransitionPlanStopReason.AUTO_START_DISABLED, res.stopReason)
      assertFalse(coordinator.getInstalledPlanStatus().active)
      assertNull(coordinator.getInstalledPlanStatus().planId)
      assertTrue(gateway.cancelled.contains(1L to 0))
    } finally {
      dir.deleteRecursively()
    }
  }
}
