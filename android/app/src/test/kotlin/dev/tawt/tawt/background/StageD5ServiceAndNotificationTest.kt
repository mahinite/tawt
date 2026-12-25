package dev.tawt.tawt.background

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.io.IOException
import java.nio.charset.StandardCharsets
import java.nio.file.Files

private class D5JvmFileOps : AtomicFileOps {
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

private class D5FakeAlarmGateway : AlarmManagerGateway {
  val exactScheduled = ArrayList<PlanBoundaryTrigger>()
  val cancelled = ArrayList<Pair<Long, Int>>()

  override fun canScheduleExactAlarms(): Boolean = true
  override fun scheduleExact(trigger: PlanBoundaryTrigger) {
    exactScheduled.add(trigger)
  }
  override fun scheduleInexact(trigger: PlanBoundaryTrigger) {
    exactScheduled.add(trigger)
  }
  override fun cancel(planGeneration: Long, segmentIndex: Int): Boolean {
    cancelled.add(planGeneration to segmentIndex)
    return true
  }
}

private class D5FakeLegacyCleaner : LegacyNotificationCleaner {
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

private class D5FakeServiceController(
  var failWith: TimerServiceStartResult.Failure? = null,
) : TimerServiceController {
  val startedContents = ArrayList<OngoingNotificationContent>()
  var stopCalls: Int = 0
  var activeContent: OngoingNotificationContent? = null

  override fun startOrUpdate(content: OngoingNotificationContent): TimerServiceStartResult {
    failWith?.let { return it }
    startedContents.add(content)
    activeContent = content
    return TimerServiceStartResult.Started
  }

  override fun stop() {
    stopCalls++
    activeContent = null
  }
}

class StageD5ServiceAndNotificationTest {
  private val baseStartMs = 1_767_268_800_000L

  private data class Harness(
    val coordinator: BackgroundExecutionCoordinator,
    val alarms: D5FakeAlarmGateway,
    val legacyCleaner: D5FakeLegacyCleaner,
    val service: D5FakeServiceController,
  )

  private fun newHarness(
    dir: File,
    includeAlarmScheduler: Boolean = true,
    serviceFailWith: TimerServiceStartResult.Failure? = null,
  ): Harness {
    val ops = D5JvmFileOps()
    val journalStore = NativeEventJournalStore(AtomicJournalFileIO(dir, JournalConstants.JOURNAL_FILE_NAME, ops))
    val planStore = InstalledPlanStore(AtomicJournalFileIO(dir, InstalledPlanConstants.PLAN_FILE_NAME, ops))
    val alarms = D5FakeAlarmGateway()
    val legacyCleaner = D5FakeLegacyCleaner()
    val service = D5FakeServiceController(failWith = serviceFailWith)
    val coordinator = BackgroundExecutionCoordinator(
      store = journalStore,
      planStore = planStore,
      alarmScheduler = if (includeAlarmScheduler) PlanAlarmScheduler(alarms) else null,
      legacyCleaner = legacyCleaner,
      serviceController = service,
    )
    return Harness(coordinator, alarms, legacyCleaner, service)
  }

  private fun threeSegmentPlan(
    planId: String = "plan-d5",
    planGeneration: Long = 1L,
    startMs: Long = baseStartMs,
  ): TransitionPlan {
    val s0End = startMs + 1_500_000L
    val s1End = s0End + 300_000L
    val s2End = s1End + 1_500_000L
    return TransitionPlan(
      planId = planId,
      planGeneration = planGeneration,
      createdAtMs = startMs,
      sourceAggregateRevision = 1L,
      soundEnabled = true,
      segments = listOf(
        TransitionSegment(0, "$planId:0", NativeTimerMode.POMODORO, 0, startMs, s0End, 1_500, true),
        TransitionSegment(1, "$planId:1", NativeTimerMode.SHORT_BREAK, 0, s0End, s1End, 300, true),
        TransitionSegment(2, "$planId:2", NativeTimerMode.POMODORO, 1, s1End, s2End, 1_500, false),
      ),
      terminalState = TerminalPausedState(
        mode = NativeTimerMode.SHORT_BREAK,
        cycleCount = 1,
        remainingSeconds = 300,
        stopReason = TransitionPlanStopReason.PLAN_EXHAUSTED,
      ),
    )
  }

  private fun longBreakPlan(
    planId: String = "plan-d5-long",
    planGeneration: Long = 2L,
    startMs: Long = baseStartMs,
  ): TransitionPlan {
    val s0End = startMs + 1_500_000L
    val s1End = s0End + 900_000L
    return TransitionPlan(
      planId = planId,
      planGeneration = planGeneration,
      createdAtMs = startMs,
      sourceAggregateRevision = 1L,
      soundEnabled = true,
      segments = listOf(
        TransitionSegment(0, "$planId:0", NativeTimerMode.POMODORO, 0, startMs, s0End, 1_500, true),
        TransitionSegment(1, "$planId:1", NativeTimerMode.LONG_BREAK, 0, s0End, s1End, 900, false),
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
  fun notificationMapperCoversAllModesNextLabelsAndChronometerFields() {
    val plan = threeSegmentPlan()
    assertNull(plan.validate())

    val seg0 = OngoingNotificationMapper.fromPlan(plan, 0)
    assertNotNull(seg0)
    assertEquals(TimerNotificationConstants.ONGOING_NOTIFICATION_ID, seg0!!.notificationId)
    assertEquals(TimerNotificationConstants.CHANNEL_ONGOING_ID, seg0.channelId)
    assertEquals("Focus", seg0.title)
    assertEquals("Next: Short Break", seg0.contentText)
    assertEquals(plan.segments[0].endMs, seg0.whenMs)
    assertTrue(seg0.usesChronometer)
    assertTrue(seg0.chronometerCountDown)
    assertTrue(seg0.ongoing)
    assertTrue(seg0.onlyAlertOnce)
    assertTrue(seg0.silent)
    assertTrue(seg0.publicVisibility)
    assertTrue(seg0.progressCategory)
    assertEquals(listOf(NotificationAction.PAUSE, NotificationAction.STOP), seg0.actions)
    assertFalse(seg0.actions.contains(NotificationAction.SKIP))
    assertFalse(seg0.actions.contains(NotificationAction.DISMISS_ALARM))

    val seg1 = OngoingNotificationMapper.fromPlan(plan, 1)!!
    assertEquals("Short Break", seg1.title)
    assertEquals("Next: Focus", seg1.contentText)
    assertEquals(plan.segments[1].endMs, seg1.whenMs)

    val seg2 = OngoingNotificationMapper.fromPlan(plan, 2)!!
    assertEquals("Focus", seg2.title)
    assertEquals("Next: Short Break (paused)", seg2.contentText)
    assertEquals(plan.segments[2].endMs, seg2.whenMs)

    val longPlan = longBreakPlan()
    assertNull(longPlan.validate())
    val longSeg0 = OngoingNotificationMapper.fromPlan(longPlan, 0)!!
    assertEquals("Focus", longSeg0.title)
    assertEquals("Next: Long Break", longSeg0.contentText)
    assertEquals(longPlan.segments[0].endMs, longSeg0.whenMs)
    val longSeg1 = OngoingNotificationMapper.fromPlan(longPlan, 1)!!
    assertEquals("Long Break", longSeg1.title)
    assertEquals("Next: Focus (paused)", longSeg1.contentText)
    assertEquals(longPlan.segments[1].endMs, longSeg1.whenMs)

    assertNull(OngoingNotificationMapper.fromPlan(plan, -1))
    assertNull(OngoingNotificationMapper.fromPlan(plan, 3))
    assertNull(
      OngoingNotificationMapper.fromSnapshot(
        InstalledPlanSnapshot(
          active = false,
          plan = null,
          currentSegmentIndex = InstalledPlanConstants.NO_SEGMENT_INDEX,
          highestPlanGeneration = 1L,
          activeAlarmArmed = false,
        ),
      ),
    )
  }

  @Test
  fun notificationActionRouterValidatesAndPreservesReservedSkip() {
    val validPause = NotificationActionRouter.validate(NotificationAction.PAUSE, "plan-1", 3L, 0)
    assertNotNull(validPause)
    assertEquals(NotificationAction.PAUSE, validPause!!.action)
    assertEquals("tawt://action/pause/3/0", NotificationAction.buildActionUriString(NotificationAction.PAUSE, 3L, 0))

    val validStop = NotificationActionRouter.validate(NotificationAction.STOP, "plan-1", 3L, 1)
    assertNotNull(validStop)
    assertTrue(NotificationAction.PAUSE.isImplementedInD5)
    assertTrue(NotificationAction.STOP.isImplementedInD5)
    assertFalse(NotificationAction.DISMISS_ALARM.isImplementedInD5)
    assertFalse(NotificationAction.SKIP.isImplementedInD5)

    // Reserved/deferred IDs still route cleanly through the extensible validator.
    assertNotNull(NotificationActionRouter.validate(NotificationAction.SKIP, "plan-1", 3L, 0))
    assertNotNull(NotificationActionRouter.validate(NotificationAction.DISMISS_ALARM, "plan-1", 3L, 0))

    // Malformed payloads are rejected per validateId / plan bounds contracts.
    assertNull(NotificationActionRouter.validate(NotificationAction.PAUSE, "", 1L, 0))
    assertNull(NotificationActionRouter.validate(NotificationAction.PAUSE, "   ", 1L, 0))
    assertNull(NotificationActionRouter.validate(NotificationAction.PAUSE, " plan-1", 1L, 0))
    assertNull(NotificationActionRouter.validate(NotificationAction.PAUSE, "plan-1 ", 1L, 0))
    assertNull(
      NotificationActionRouter.validate(
        NotificationAction.PAUSE,
        "a".repeat(InstalledPlanConstants.MAX_ID_LENGTH + 1),
        1L,
        0,
      ),
    )
    assertNull(NotificationActionRouter.validate(NotificationAction.PAUSE, "plan-1", -1L, 0))
    assertNull(NotificationActionRouter.validate(NotificationAction.PAUSE, "plan-1", 1L, -1))
    assertNull(
      NotificationActionRouter.validate(
        NotificationAction.PAUSE,
        "plan-1",
        1L,
        InstalledPlanConstants.MAX_SEGMENT_INDEX + 1,
      ),
    )
  }

  @Test
  fun serviceLifecycleFollowsInstallReplaceAdvanceExhaustCancelAndBoot() {
    val dir = Files.createTempDirectory("tawt-d5-lifecycle-").toFile()
    try {
      val harness = newHarness(dir)
      val p1 = threeSegmentPlan("plan-1", 1L)
      harness.coordinator.installPlan(TransitionPlanJsonCodec.encodePlan(p1))
      assertEquals(1, harness.service.startedContents.size)
      assertEquals("Focus", harness.service.activeContent?.title)
      assertEquals(0, harness.service.activeContent?.segmentIndex)
      assertNull(harness.coordinator.getLastServiceStartError())

      // Replacing with a newer plan updates ID 2001 in place (single active notification).
      val p2 = threeSegmentPlan("plan-2", 2L)
      harness.coordinator.installPlan(TransitionPlanJsonCodec.encodePlan(p2))
      assertEquals(2, harness.service.startedContents.size)
      assertEquals("plan-2", harness.service.activeContent?.planId)
      assertEquals(2L, harness.service.activeContent?.planGeneration)

      // Advancing segment 0 -> 1 updates ongoing notification to Short Break.
      val adv1 = harness.coordinator.handleBoundary(triggerFor(p2, 0), p2.segments[0].endMs)
      assertEquals(BoundaryHandlingOutcome.ADVANCED, adv1.outcome)
      assertEquals("Short Break", harness.service.activeContent?.title)
      assertEquals("Next: Focus", harness.service.activeContent?.contentText)
      assertEquals(p2.segments[1].endMs, harness.service.activeContent?.whenMs)

      // Advancing segment 1 -> 2 updates ongoing notification to Focus (paused Short Break terminal).
      val adv2 = harness.coordinator.handleBoundary(triggerFor(p2, 1), p2.segments[1].endMs)
      assertEquals(BoundaryHandlingOutcome.ADVANCED, adv2.outcome)
      assertEquals("Focus", harness.service.activeContent?.title)
      assertEquals("Next: Short Break (paused)", harness.service.activeContent?.contentText)

      // Exhausting final segment stops FGS and removes ID 2001.
      val exhausted = harness.coordinator.handleBoundary(triggerFor(p2, 2), p2.segments[2].endMs)
      assertEquals(BoundaryHandlingOutcome.EXHAUSTED, exhausted.outcome)
      assertNull(harness.service.activeContent)
      assertEquals(1, harness.service.stopCalls)

      // Acknowledge drained events, install plan 3, then cancel -> stops service.
      val pending = harness.coordinator.readPendingEvents().events
      harness.coordinator.acknowledgeThrough(pending.last().eventSeq)
      val p3 = threeSegmentPlan("plan-3", 3L)
      harness.coordinator.installPlan(TransitionPlanJsonCodec.encodePlan(p3))
      assertNotNull(harness.service.activeContent)

      val cancelled = harness.coordinator.cancelPlan(3L, "userCancelled")
      assertTrue(cancelled.wasActive)
      assertNull(harness.service.activeContent)
      assertEquals(2, harness.service.stopCalls)

      // Install plan 4, then simulate boot recovery -> stops service, cleans legacy 1001 separately.
      val p4 = threeSegmentPlan("plan-4", 4L)
      harness.coordinator.installPlan(TransitionPlanJsonCodec.encodePlan(p4))
      assertNotNull(harness.service.activeContent)

      val boot = harness.coordinator.handleBootRecovery(baseStartMs + 60_000L)
      assertEquals(BootRecoveryOutcome.INTERRUPTED_ACTIVE_PLAN, boot.outcome)
      assertNull(harness.service.activeContent)
      assertEquals(1, harness.legacyCleaner.cancelCalls)
      assertEquals(3, harness.service.stopCalls)

      // Inactive boot also ensures ongoing notification 2001 is stopped.
      val bootInactive = harness.coordinator.handleBootRecovery(baseStartMs + 120_000L)
      assertEquals(BootRecoveryOutcome.NO_ACTIVE_PLAN, bootInactive.outcome)
      assertEquals(4, harness.service.stopCalls)
      assertEquals(2, harness.legacyCleaner.cancelCalls)
    } finally {
      dir.deleteRecursively()
    }
  }

  @Test
  fun serviceStartFailureIsRecordedHonestlyAndClearedOnRecoveryOrStop() {
    val dir = Files.createTempDirectory("tawt-d5-fgs-fail-").toFile()
    try {
      val failure = TimerServiceStartResult.Failure(
        errorCode = "FGS_START_NOT_ALLOWED",
        message = "Background start restricted",
      )
      val harness = newHarness(dir, serviceFailWith = failure)
      val p1 = threeSegmentPlan("plan-fgs-fail", 1L)
      val res = harness.coordinator.installPlan(TransitionPlanJsonCodec.encodePlan(p1))

      // Plan remains installed & alarm armed, but service failure is exposed honestly.
      assertTrue(res.installed)
      assertTrue(res.status.activeAlarmArmed)
      assertEquals(failure, harness.coordinator.getLastServiceStartError())
      assertNull(harness.service.activeContent)

      // Once start succeeds on next segment transition, recorded error clears.
      harness.service.failWith = null
      val adv = harness.coordinator.handleBoundary(triggerFor(p1, 0), p1.segments[0].endMs)
      assertEquals(BoundaryHandlingOutcome.ADVANCED, adv.outcome)
      assertNull(harness.coordinator.getLastServiceStartError())
      assertEquals("Short Break", harness.service.activeContent?.title)

      // Re-inject failure on plan replacement, then cancel -> clears error.
      harness.service.failWith = failure
      val pending = harness.coordinator.readPendingEvents().events
      harness.coordinator.acknowledgeThrough(pending.last().eventSeq)
      harness.coordinator.installPlan(TransitionPlanJsonCodec.encodePlan(threeSegmentPlan("plan-fgs-fail-2", 2L)))
      assertEquals(failure, harness.coordinator.getLastServiceStartError())

      harness.coordinator.cancelPlan(2L, "userPaused")
      assertNull(harness.coordinator.getLastServiceStartError())
    } finally {
      dir.deleteRecursively()
    }
  }

  @Test
  fun pauseAndStopShareConservativePausedContractAndIgnoreStaleOrDeferredActions() {
    val dirPause = Files.createTempDirectory("tawt-d5-pause-").toFile()
    val dirStop = Files.createTempDirectory("tawt-d5-stop-").toFile()
    try {
      // PAUSE path
      val hPause = newHarness(dirPause)
      val p1 = threeSegmentPlan("plan-p", 5L)
      hPause.coordinator.installPlan(TransitionPlanJsonCodec.encodePlan(p1))

      // Reserved action (SKIP) stays deferred and mutates nothing.
      val skipRes = hPause.coordinator.handleNotificationAction(
        NotificationAction.SKIP,
        p1.planId,
        p1.planGeneration,
        baseStartMs + 10_000L,
      )
      assertEquals(NotificationActionOutcome.IGNORED_DEFERRED, skipRes.outcome)
      // Stage D6 activates DISMISS_ALARM; with no alarm playing it safely ignores without mutating p1.
      val dismissRes = hPause.coordinator.handleNotificationAction(
        NotificationAction.DISMISS_ALARM,
        p1.planId,
        p1.planGeneration,
        baseStartMs + 10_000L,
      )
      assertEquals(NotificationActionOutcome.IGNORED_INACTIVE, dismissRes.outcome)
      assertTrue(hPause.coordinator.getInstalledPlanStatus().active)
      assertNotNull(hPause.service.activeContent)
      assertFalse(hPause.coordinator.hasPendingEvents())

      // Stale action targeting wrong plan/generation is ignored safely.
      val staleRes = hPause.coordinator.handleNotificationAction(
        NotificationAction.PAUSE,
        "other-plan",
        4L,
        baseStartMs + 15_000L,
      )
      assertEquals(NotificationActionOutcome.IGNORED_STALE_PLAN, staleRes.outcome)
      assertTrue(hPause.coordinator.getInstalledPlanStatus().active)
      assertNotNull(hPause.service.activeContent)
      assertFalse(hPause.coordinator.hasPendingEvents())

      // Matching PAUSE cancels alarm, deactivates plan preserving generation, stops FGS, journals owned interruption.
      val pauseAt = baseStartMs + 20_000L
      val pauseRes = hPause.coordinator.handleNotificationAction(
        NotificationAction.PAUSE,
        p1.planId,
        p1.planGeneration,
        pauseAt,
      )
      assertEquals(NotificationActionOutcome.APPLIED_PAUSED, pauseRes.outcome)
      assertFalse(hPause.coordinator.getInstalledPlanStatus().active)
      assertEquals(5L, hPause.coordinator.getInstalledPlanStatus().highestPlanGeneration)
      assertTrue(hPause.alarms.cancelled.contains(5L to 0))
      assertNull(hPause.service.activeContent)
      val pauseEvents = hPause.coordinator.readPendingEvents().events
      assertEquals(1, pauseEvents.size)
      assertEquals(NativeEventType.INTERRUPTED_BY_TASK_REMOVED, pauseEvents[0].type)
      assertEquals("plan-p", pauseEvents[0].planId)
      assertEquals(5L, pauseEvents[0].planGeneration)
      assertEquals(pauseAt, pauseEvents[0].occurredAtMs)
      assertEquals(
        PlanAlarmConstants.buildDeterministicEventId("plan-p", 5L, "notifPause"),
        pauseEvents[0].eventId,
      )

      // Duplicate PAUSE after deactivation is ignored cleanly.
      val dupPause = hPause.coordinator.handleNotificationAction(
        NotificationAction.PAUSE,
        p1.planId,
        p1.planGeneration,
        pauseAt + 500L,
      )
      assertEquals(NotificationActionOutcome.IGNORED_INACTIVE, dupPause.outcome)
      assertEquals(1, hPause.coordinator.readPendingEvents().events.size)

      // STOP path — identical conservative paused outcome (never resets or skips).
      val hStop = newHarness(dirStop)
      val p2 = threeSegmentPlan("plan-s", 9L)
      hStop.coordinator.installPlan(TransitionPlanJsonCodec.encodePlan(p2))
      val stopAt = baseStartMs + 30_000L
      val stopRes = hStop.coordinator.handleNotificationAction(
        NotificationAction.STOP,
        p2.planId,
        p2.planGeneration,
        stopAt,
      )
      assertEquals(NotificationActionOutcome.APPLIED_PAUSED, stopRes.outcome)
      assertFalse(hStop.coordinator.getInstalledPlanStatus().active)
      assertEquals(9L, hStop.coordinator.getInstalledPlanStatus().highestPlanGeneration)
      assertTrue(hStop.alarms.cancelled.contains(9L to 0))
      assertNull(hStop.service.activeContent)
      val stopEvents = hStop.coordinator.readPendingEvents().events
      assertEquals(1, stopEvents.size)
      assertEquals(NativeEventType.INTERRUPTED_BY_TASK_REMOVED, stopEvents[0].type)
      assertEquals("plan-s", stopEvents[0].planId)
      assertEquals(9L, stopEvents[0].planGeneration)
      assertEquals(stopAt, stopEvents[0].occurredAtMs)
      assertEquals(
        PlanAlarmConstants.buildDeterministicEventId("plan-s", 9L, "notifStop"),
        stopEvents[0].eventId,
      )
    } finally {
      dirPause.deleteRecursively()
      dirStop.deleteRecursively()
    }
  }

  @Test
  fun taskRemovedJournalsOwnedInterruptionOnlyWhenActiveAndHandlesCorruptStore() {
    val dirActive = Files.createTempDirectory("tawt-d5-task-active-").toFile()
    val dirCorrupt = Files.createTempDirectory("tawt-d5-task-corrupt-").toFile()
    try {
      val hActive = newHarness(dirActive)
      val plan = threeSegmentPlan("plan-tr", 12L)
      hActive.coordinator.installPlan(TransitionPlanJsonCodec.encodePlan(plan))

      val removedAt = baseStartMs + 40_000L
      val res = hActive.coordinator.handleTaskRemoved(removedAt)
      assertEquals(TaskRemovedOutcome.INTERRUPTED_ACTIVE_PLAN, res.outcome)
      assertEquals("plan-tr", res.planId)
      assertEquals(12L, res.planGeneration)
      assertFalse(hActive.coordinator.getInstalledPlanStatus().active)
      assertEquals(12L, hActive.coordinator.getInstalledPlanStatus().highestPlanGeneration)
      assertTrue(hActive.alarms.cancelled.contains(12L to 0))
      assertNull(hActive.service.activeContent)

      val events = hActive.coordinator.readPendingEvents().events
      assertEquals(1, events.size)
      assertEquals(NativeEventType.INTERRUPTED_BY_TASK_REMOVED, events[0].type)
      assertEquals("plan-tr", events[0].planId)
      assertEquals(12L, events[0].planGeneration)
      assertEquals(removedAt, events[0].occurredAtMs)

      // Calling again when inactive emits no extra event.
      val second = hActive.coordinator.handleTaskRemoved(removedAt + 1_000L)
      assertEquals(TaskRemovedOutcome.NO_ACTIVE_PLAN, second.outcome)
      assertEquals(1, hActive.coordinator.readPendingEvents().events.size)

      // Corrupt store: untouched, stops service, emits NO unowned event.
      val corruptFile = File(dirCorrupt, InstalledPlanConstants.PLAN_FILE_NAME)
      val raw = "{corrupt-d5"
      corruptFile.writeText(raw, StandardCharsets.UTF_8)
      val hCorrupt = newHarness(dirCorrupt)
      val corruptRes = hCorrupt.coordinator.handleTaskRemoved(removedAt)
      assertEquals(TaskRemovedOutcome.STORAGE_UNAVAILABLE, corruptRes.outcome)
      assertEquals(raw, corruptFile.readText(StandardCharsets.UTF_8))
      assertEquals(1, hCorrupt.service.stopCalls)
      assertFalse(hCorrupt.coordinator.hasPendingEvents())
    } finally {
      dirActive.deleteRecursively()
      dirCorrupt.deleteRecursively()
    }
  }

  @Test
  fun installPlanStartsServiceEvenWhenAlarmSchedulerIsNotConfigured() {
    val dir = Files.createTempDirectory("tawt-d5-no-alarm-").toFile()
    try {
      val harness = newHarness(dir, includeAlarmScheduler = false)
      val plan = threeSegmentPlan("plan-no-alarm", 1L)
      val res = harness.coordinator.installPlan(TransitionPlanJsonCodec.encodePlan(plan))
      assertTrue(res.installed)
      assertFalse(res.status.activeAlarmArmed)
      assertEquals(1, harness.service.startedContents.size)
      assertEquals("Focus", harness.service.activeContent?.title)
    } finally {
      dir.deleteRecursively()
    }
  }
}
