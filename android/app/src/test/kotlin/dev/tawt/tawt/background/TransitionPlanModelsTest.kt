package dev.tawt.tawt.background

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.nio.charset.StandardCharsets

class TransitionPlanModelsTest {
  private fun sampleSingleSegmentPlan(
    planId: String = "plan-1",
    planGeneration: Long = 1L,
    startMs: Long = 1_767_268_800_000L,
    durationSeconds: Int = 1_500,
    mode: NativeTimerMode = NativeTimerMode.POMODORO,
    cycleCount: Int = 0,
    stopReason: TransitionPlanStopReason = TransitionPlanStopReason.AUTO_START_DISABLED,
  ): TransitionPlan {
    val endMs = startMs + durationSeconds * 1_000L
    val terminalMode = if (mode == NativeTimerMode.POMODORO) NativeTimerMode.SHORT_BREAK else NativeTimerMode.POMODORO
    val terminalCycle = if (mode == NativeTimerMode.POMODORO) cycleCount else cycleCount + 1
    return TransitionPlan(
      schemaVersion = 1,
      planId = planId,
      planGeneration = planGeneration,
      createdAtMs = startMs,
      sourceAggregateRevision = 3L,
      soundEnabled = true,
      segments = listOf(
        TransitionSegment(
          segmentIndex = 0,
          segmentId = "$planId:0",
          mode = mode,
          cycleCount = cycleCount,
          startMs = startMs,
          endMs = endMs,
          durationSeconds = durationSeconds,
          autoStartNext = false,
        ),
      ),
      terminalState = TerminalPausedState(
        mode = terminalMode,
        cycleCount = terminalCycle,
        remainingSeconds = 300,
        stopReason = stopReason,
      ),
    )
  }

  private fun sampleMultiSegmentPlan(
    planId: String = "plan-multi",
    planGeneration: Long = 4L,
    startMs: Long = 1_767_268_800_000L,
  ): TransitionPlan {
    val seg0End = startMs + 1_500_000L
    val seg1End = seg0End + 300_000L
    val seg2End = seg1End + 1_500_000L
    return TransitionPlan(
      schemaVersion = 1,
      planId = planId,
      planGeneration = planGeneration,
      createdAtMs = startMs,
      sourceAggregateRevision = 10L,
      soundEnabled = false,
      segments = listOf(
        TransitionSegment(0, "$planId:0", NativeTimerMode.POMODORO, 0, startMs, seg0End, 1_500, true),
        TransitionSegment(1, "$planId:1", NativeTimerMode.SHORT_BREAK, 0, seg0End, seg1End, 300, true),
        TransitionSegment(2, "$planId:2", NativeTimerMode.POMODORO, 1, seg1End, seg2End, 1_500, false),
      ),
      terminalState = TerminalPausedState(
        mode = NativeTimerMode.SHORT_BREAK,
        cycleCount = 1,
        remainingSeconds = 300,
        stopReason = TransitionPlanStopReason.PLAN_EXHAUSTED,
      ),
    )
  }

  @Test
  fun roundTripsSingleAndMultiSegmentPlans() {
    val single = sampleSingleSegmentPlan()
    assertNull(single.validate())
    assertEquals(single, TransitionPlanJsonCodec.decodePlan(TransitionPlanJsonCodec.encodePlan(single)))

    val multi = sampleMultiSegmentPlan()
    assertNull(multi.validate())
    assertEquals(multi, TransitionPlanJsonCodec.decodePlan(TransitionPlanJsonCodec.encodePlan(multi)))
  }

  @Test
  fun roundTripsActiveAndInactiveInstalledPlanSnapshots() {
    val inactive = InstalledPlanSnapshot.empty()
    assertNull(inactive.validate())
    val inactiveBytes = TransitionPlanJsonCodec.encodeSnapshotBytes(inactive)
    assertEquals(inactive, TransitionPlanJsonCodec.decodeSnapshotBytes(inactiveBytes))

    val activePlan = sampleMultiSegmentPlan()
    val active = InstalledPlanSnapshot(
      schemaVersion = 1,
      active = true,
      plan = activePlan,
      currentSegmentIndex = 1,
      highestPlanGeneration = activePlan.planGeneration,
      activeAlarmArmed = false,
    )
    assertNull(active.validate())
    val activeBytes = TransitionPlanJsonCodec.encodeSnapshotBytes(active)
    assertEquals(active, TransitionPlanJsonCodec.decodeSnapshotBytes(activeBytes))
  }

  @Test
  fun rejectsUnsupportedSchemaVersions() {
    val validJson = TransitionPlanJsonCodec.encodePlan(sampleSingleSegmentPlan())
    val badPlanJson = validJson.replaceFirst("\"schemaVersion\":1", "\"schemaVersion\":2")
    assertPlanDecodeFails(badPlanJson, PlanErrorCode.INVALID_PLAN)

    val validSnap = String(
      TransitionPlanJsonCodec.encodeSnapshotBytes(InstalledPlanSnapshot.empty()),
      StandardCharsets.UTF_8,
    )
    val badSnap = validSnap.replaceFirst("\"schemaVersion\":1", "\"schemaVersion\":99")
    assertSnapshotDecodeFails(badSnap.toByteArray(StandardCharsets.UTF_8))
  }

  @Test
  fun rejectsExtraKeysMissingKeysDuplicateKeysAndMalformedJson() {
    val base = TransitionPlanJsonCodec.encodePlan(sampleSingleSegmentPlan())
    assertPlanDecodeFails(base.dropLast(1) + ",\"extra\":true}", PlanErrorCode.INVALID_PLAN)
    assertPlanDecodeFails(base.replaceFirst("\"soundEnabled\":true,", ""), PlanErrorCode.INVALID_PLAN)
    assertPlanDecodeFails(
      base.replaceFirst("\"soundEnabled\":true", "\"soundEnabled\":true,\"soundEnabled\":false"),
      PlanErrorCode.INVALID_PLAN,
    )
    assertPlanDecodeFails(base + " trailing", PlanErrorCode.INVALID_PLAN)
    assertPlanDecodeFails(base.replaceFirst("\"planGeneration\":1", "\"planGeneration\":1.0"), PlanErrorCode.INVALID_PLAN)
    assertPlanDecodeFails(base.replaceFirst("\"planGeneration\":1", "\"planGeneration\":01"), PlanErrorCode.INVALID_PLAN)
    assertPlanDecodeFails("{not-json", PlanErrorCode.INVALID_PLAN)
  }

  @Test
  fun rejectsInvalidUtf8SnapshotBytes() {
    val invalidUtf8 = byteArrayOf(0x7B, 0x22, 0xC3.toByte(), 0x28, 0x22, 0x7D)
    assertSnapshotDecodeFails(invalidUtf8)
  }

  @Test
  fun validatesSegmentOrderingContiguityDurationAndTransitions() {
    val base = sampleMultiSegmentPlan()

    // Non-contiguous timestamps.
    val gapSegments = base.segments.toMutableList()
    gapSegments[1] = gapSegments[1].copy(startMs = gapSegments[0].endMs + 1_000L, endMs = gapSegments[1].endMs + 1_000L)
    assertNotNull(
      TransitionPlan(
        planId = base.planId,
        planGeneration = base.planGeneration,
        createdAtMs = base.createdAtMs,
        sourceAggregateRevision = base.sourceAggregateRevision,
        soundEnabled = base.soundEnabled,
        segments = gapSegments,
        terminalState = base.terminalState,
      ).validate(),
    )

    // Wrong duration vs span.
    val badSpan = listOf(base.segments[0].copy(durationSeconds = 1_499, autoStartNext = false))
    assertNotNull(
      TransitionPlan(
        planId = base.planId,
        planGeneration = base.planGeneration,
        createdAtMs = base.createdAtMs,
        sourceAggregateRevision = base.sourceAggregateRevision,
        soundEnabled = base.soundEnabled,
        segments = badSpan,
        terminalState = TerminalPausedState(NativeTimerMode.SHORT_BREAK, 0, 300, TransitionPlanStopReason.AUTO_START_DISABLED),
      ).validate(),
    )

    // autoStartDisabled with >1 segment.
    assertNotNull(
      TransitionPlan(
        planId = base.planId,
        planGeneration = base.planGeneration,
        createdAtMs = base.createdAtMs,
        sourceAggregateRevision = base.sourceAggregateRevision,
        soundEnabled = base.soundEnabled,
        segments = base.segments,
        terminalState = base.terminalState.copy(stopReason = TransitionPlanStopReason.AUTO_START_DISABLED),
      ).validate(),
    )

    // Invalid pomodoro -> pomodoro transition.
    val badMode = base.segments.toMutableList()
    badMode[1] = badMode[1].copy(mode = NativeTimerMode.POMODORO)
    assertNotNull(
      TransitionPlan(
        planId = base.planId,
        planGeneration = base.planGeneration,
        createdAtMs = base.createdAtMs,
        sourceAggregateRevision = base.sourceAggregateRevision,
        soundEnabled = base.soundEnabled,
        segments = badMode,
        terminalState = base.terminalState,
      ).validate(),
    )

    // Wrong break -> pomodoro cycleCount (must increment by 1).
    val badCycle = base.segments.toMutableList()
    badCycle[2] = badCycle[2].copy(cycleCount = 0)
    assertNotNull(
      TransitionPlan(
        planId = base.planId,
        planGeneration = base.planGeneration,
        createdAtMs = base.createdAtMs,
        sourceAggregateRevision = base.sourceAggregateRevision,
        soundEnabled = base.soundEnabled,
        segments = badCycle,
        terminalState = base.terminalState.copy(cycleCount = 0),
      ).validate(),
    )

    // Non-final segment with autoStartNext == false.
    val badAutoStart = base.segments.toMutableList()
    badAutoStart[0] = badAutoStart[0].copy(autoStartNext = false)
    assertNotNull(
      TransitionPlan(
        planId = base.planId,
        planGeneration = base.planGeneration,
        createdAtMs = base.createdAtMs,
        sourceAggregateRevision = base.sourceAggregateRevision,
        soundEnabled = base.soundEnabled,
        segments = badAutoStart,
        terminalState = base.terminalState,
      ).validate(),
    )

    // Duplicate segmentId.
    val dupId = base.segments.toMutableList()
    dupId[1] = dupId[1].copy(segmentId = dupId[0].segmentId)
    assertNotNull(
      TransitionPlan(
        planId = base.planId,
        planGeneration = base.planGeneration,
        createdAtMs = base.createdAtMs,
        sourceAggregateRevision = base.sourceAggregateRevision,
        soundEnabled = base.soundEnabled,
        segments = dupId,
        terminalState = base.terminalState,
      ).validate(),
    )
  }

  @Test
  fun rejectsHorizonExceeding24Hours() {
    val startMs = 1_767_268_800_000L
    // 17 segments * 5400s = 91800s > 86400s (24h).
    val segments = ArrayList<TransitionSegment>()
    var cursor = startMs
    var cycle = 0
    for (i in 0 until 17) {
      val mode = if (i % 2 == 0) NativeTimerMode.POMODORO else NativeTimerMode.SHORT_BREAK
      val durationSec = 5_400
      val end = cursor + durationSec * 1_000L
      segments.add(
        TransitionSegment(
          segmentIndex = i,
          segmentId = "p:$i",
          mode = mode,
          cycleCount = cycle,
          startMs = cursor,
          endMs = end,
          durationSeconds = durationSec,
          autoStartNext = i < 16,
        ),
      )
      if (mode != NativeTimerMode.POMODORO) {
        cycle++
      }
      cursor = end
    }
    val plan = TransitionPlan(
      planId = "p",
      planGeneration = 1L,
      createdAtMs = startMs,
      sourceAggregateRevision = 1L,
      soundEnabled = true,
      segments = segments,
      terminalState = TerminalPausedState(
        mode = NativeTimerMode.SHORT_BREAK,
        cycleCount = cycle,
        remainingSeconds = 300,
        stopReason = TransitionPlanStopReason.PLAN_EXHAUSTED,
      ),
    )
    assertTrue(plan.validate()!!.contains("maxHorizonMs"))
  }

  @Test
  fun rejectsInvalidInactiveAndActiveSnapshotEnvelopes() {
    val plan = sampleSingleSegmentPlan()
    assertNotNull(
      InstalledPlanSnapshot(
        active = false,
        plan = plan,
        currentSegmentIndex = -1,
        highestPlanGeneration = 1L,
        activeAlarmArmed = false,
      ).validate(),
    )
    assertNotNull(
      InstalledPlanSnapshot(
        active = false,
        plan = null,
        currentSegmentIndex = -1,
        highestPlanGeneration = 1L,
        activeAlarmArmed = true,
      ).validate(),
    )
    assertNotNull(
      InstalledPlanSnapshot(
        active = true,
        plan = plan,
        currentSegmentIndex = 1,
        highestPlanGeneration = 1L,
        activeAlarmArmed = false,
      ).validate(),
    )
    assertNotNull(
      InstalledPlanSnapshot(
        active = true,
        plan = plan,
        currentSegmentIndex = 0,
        highestPlanGeneration = 0L,
        activeAlarmArmed = false,
      ).validate(),
    )
  }

  private fun assertPlanDecodeFails(json: String, expected: PlanErrorCode) {
    try {
      TransitionPlanJsonCodec.decodePlan(json)
      fail("Expected InstalledPlanException($expected) for JSON: $json")
    } catch (e: InstalledPlanException) {
      assertEquals(expected, e.errorCode)
    }
  }

  private fun assertSnapshotDecodeFails(bytes: ByteArray) {
    try {
      TransitionPlanJsonCodec.decodeSnapshotBytes(bytes)
      fail("Expected PLAN_STORAGE_CORRUPT")
    } catch (e: InstalledPlanException) {
      assertEquals(PlanErrorCode.PLAN_STORAGE_CORRUPT, e.errorCode)
      assertEquals(InstalledPlanHealth.CORRUPT, e.health)
    }
  }
}
