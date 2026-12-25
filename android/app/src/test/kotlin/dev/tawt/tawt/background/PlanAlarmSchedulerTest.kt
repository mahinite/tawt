package dev.tawt.tawt.background

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

private class FakeAlarmGateway(
  var exactAllowed: Boolean = true,
  var throwOnExact: Exception? = null,
  var throwOnInexact: Exception? = null,
  var throwOnCancel: Exception? = null,
  var cancelReturnsFound: Boolean = true,
) : AlarmManagerGateway {
  val exactCalls = ArrayList<PlanBoundaryTrigger>()
  val inexactCalls = ArrayList<PlanBoundaryTrigger>()
  val cancelCalls = ArrayList<Pair<Long, Int>>()

  override fun canScheduleExactAlarms(): Boolean = exactAllowed

  override fun scheduleExact(trigger: PlanBoundaryTrigger) {
    throwOnExact?.let { throw it }
    exactCalls.add(trigger)
  }

  override fun scheduleInexact(trigger: PlanBoundaryTrigger) {
    throwOnInexact?.let { throw it }
    inexactCalls.add(trigger)
  }

  override fun cancel(planGeneration: Long, segmentIndex: Int): Boolean {
    throwOnCancel?.let { throw it }
    cancelCalls.add(planGeneration to segmentIndex)
    return cancelReturnsFound
  }
}

class PlanAlarmSchedulerTest {
  private fun samplePlan(
    planId: String = "plan-d4",
    planGeneration: Long = 3L,
    startMs: Long = 1_767_268_800_000L,
  ): TransitionPlan {
    val seg0End = startMs + 1_500_000L
    val seg1End = seg0End + 300_000L
    return TransitionPlan(
      planId = planId,
      planGeneration = planGeneration,
      createdAtMs = startMs,
      sourceAggregateRevision = 1L,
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

  @Test
  fun schedulesExactWhenPermittedAndOnlySingleRequestedSegment() {
    val gateway = FakeAlarmGateway(exactAllowed = true)
    val scheduler = PlanAlarmScheduler(gateway)
    val plan = samplePlan()

    val result = scheduler.scheduleSegment(plan, plan.segments[0])
    assertTrue(result is AlarmScheduleResult.Scheduled)
    val scheduled = result as AlarmScheduleResult.Scheduled
    assertEquals(AlarmScheduleMode.EXACT, scheduled.mode)
    assertEquals(3L, scheduled.planGeneration)
    assertEquals(0, scheduled.segmentIndex)
    assertEquals(plan.segments[0].endMs, scheduled.triggerAtMs)
    assertEquals(1, gateway.exactCalls.size)
    assertTrue(gateway.inexactCalls.isEmpty())
    assertEquals(plan.segments[0].endMs, gateway.exactCalls[0].scheduledAtMs)
  }

  @Test
  fun fallsBackToInexactWhenDeniedOrSecurityExceptionOnExact() {
    val deniedGateway = FakeAlarmGateway(exactAllowed = false)
    val deniedScheduler = PlanAlarmScheduler(deniedGateway)
    val plan = samplePlan()

    val deniedResult = deniedScheduler.scheduleSegment(plan, plan.segments[0]) as AlarmScheduleResult.Scheduled
    assertEquals(AlarmScheduleMode.INEXACT, deniedResult.mode)
    assertTrue(deniedGateway.exactCalls.isEmpty())
    assertEquals(1, deniedGateway.inexactCalls.size)

    val raceRevokedGateway = FakeAlarmGateway(
      exactAllowed = true,
      throwOnExact = SecurityException("revoked"),
    )
    val raceScheduler = PlanAlarmScheduler(raceRevokedGateway)
    val raceResult = raceScheduler.scheduleSegment(plan, plan.segments[0]) as AlarmScheduleResult.Scheduled
    assertEquals(AlarmScheduleMode.INEXACT, raceResult.mode)
    assertEquals(1, raceGatewayCount(raceRevokedGateway))
  }

  private fun raceGatewayCount(g: FakeAlarmGateway): Int = g.inexactCalls.size

  @Test
  fun returnsFailureWhenSchedulingOrCancellationThrows() {
    val plan = samplePlan()
    val failExact = PlanAlarmScheduler(
      FakeAlarmGateway(exactAllowed = true, throwOnExact = IllegalStateException("alarm limit")),
    )
    val exactFailure = failExact.scheduleSegment(plan, plan.segments[0])
    assertTrue(exactFailure is AlarmScheduleResult.Failure)

    val failInexact = PlanAlarmScheduler(
      FakeAlarmGateway(exactAllowed = false, throwOnInexact = SecurityException("denied")),
    )
    val inexactFailure = failInexact.scheduleSegment(plan, plan.segments[0])
    assertTrue(inexactFailure is AlarmScheduleResult.Failure)

    val failCancel = PlanAlarmScheduler(
      FakeAlarmGateway(throwOnCancel = IllegalStateException("service gone")),
    )
    val cancelFailure = failCancel.cancelSegment(3L, 0)
    assertTrue(cancelFailure is AlarmCancelResult.Failure)
  }

  @Test
  fun cancelsMatchingIdentityAndIgnoresNegativeIds() {
    val gateway = FakeAlarmGateway(cancelReturnsFound = true)
    val scheduler = PlanAlarmScheduler(gateway)

    val ignored = scheduler.cancelSegment(-1L, 0) as AlarmCancelResult.Cancelled
    assertFalse(ignored.found)
    assertTrue(gateway.cancelCalls.isEmpty())

    val cancelled = scheduler.cancelSegment(3L, 1) as AlarmCancelResult.Cancelled
    assertTrue(cancelled.found)
    assertEquals(listOf(3L to 1), gateway.cancelCalls)
  }

  @Test
  fun repeatedSchedulingUpdatesSameSegmentTrigger() {
    val gateway = FakeAlarmGateway(exactAllowed = true)
    val scheduler = PlanAlarmScheduler(gateway)
    val plan = samplePlan()

    assertTrue(scheduler.scheduleSegment(plan, plan.segments[0]) is AlarmScheduleResult.Scheduled)
    assertTrue(scheduler.scheduleSegment(plan, plan.segments[0]) is AlarmScheduleResult.Scheduled)
    assertEquals(2, gateway.exactCalls.size)
    assertEquals(gateway.exactCalls[0], gateway.exactCalls[1])
  }

  @Test
  fun boundaryUriAndDeterministicEventIdRespectBounds() {
    assertEquals("tawt://plan/7/2", PlanAlarmConstants.buildBoundaryUriString(7L, 2))

    val shortId = PlanAlarmConstants.buildDeterministicEventId("plan-1", 2L, "0:boundaryReached")
    assertEquals("plan-1:2:0:boundaryReached", shortId)

    val longPlanId = "x".repeat(128)
    val hashed1 = PlanAlarmConstants.buildDeterministicEventId(longPlanId, 99L, "interruptedByReboot")
    val hashed2 = PlanAlarmConstants.buildDeterministicEventId(longPlanId, 99L, "interruptedByReboot")
    assertEquals(hashed1, hashed2)
    assertTrue(hashed1.length <= JournalConstants.MAX_ID_LENGTH)
  }

  @Test
  fun validateBoundaryTriggerRejectsInvalidFields() {
    assertNotNull(
      PlanAlarmConstants.validateBoundaryTrigger(
        planId = "plan-1",
        planGeneration = 1L,
        segmentId = "plan-1:0",
        segmentIndex = 0,
        expectedModeId = "pomodoro",
        expectedCycleCount = 0,
        scheduledAtMs = 1_767_268_800_000L,
      ),
    )
    assertNull(
      PlanAlarmConstants.validateBoundaryTrigger(
        planId = "  ",
        planGeneration = 1L,
        segmentId = "plan-1:0",
        segmentIndex = 0,
        expectedModeId = "pomodoro",
        expectedCycleCount = 0,
        scheduledAtMs = 1_767_268_800_000L,
      ),
    )
    assertNull(
      PlanAlarmConstants.validateBoundaryTrigger(
        planId = "plan-1",
        planGeneration = -1L,
        segmentId = "plan-1:0",
        segmentIndex = 0,
        expectedModeId = "pomodoro",
        expectedCycleCount = 0,
        scheduledAtMs = 1_767_268_800_000L,
      ),
    )
    assertNull(
      PlanAlarmConstants.validateBoundaryTrigger(
        planId = "plan-1",
        planGeneration = 1L,
        segmentId = "plan-1:0",
        segmentIndex = 128,
        expectedModeId = "pomodoro",
        expectedCycleCount = 0,
        scheduledAtMs = 1_767_268_800_000L,
      ),
    )
    assertNull(
      PlanAlarmConstants.validateBoundaryTrigger(
        planId = "plan-1",
        planGeneration = 1L,
        segmentId = "plan-1:0",
        segmentIndex = 0,
        expectedModeId = "unknownMode",
        expectedCycleCount = 0,
        scheduledAtMs = 1_767_268_800_000L,
      ),
    )
  }
}
