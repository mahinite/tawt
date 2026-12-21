package dev.tawt.tawt.background

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.nio.charset.StandardCharsets

class StrictJsonCodecTest {

  private fun boundaryEvent(
    seq: Long,
    planId: String = "plan-A",
    planGeneration: Long = 7L,
    segmentIndex: Int = 0,
    mode: NativeTimerMode = NativeTimerMode.POMODORO,
    cycleCount: Int = 0,
    scheduledAtMs: Long = 1_767_268_800_000L + segmentIndex * 1_500_000L,
    occurredAtMs: Long = scheduledAtMs + 25L,
    eventId: String = "$planId:$planGeneration:$segmentIndex:boundaryReached",
  ): NativeEventRecord = NativeEventRecord(
    eventSeq = seq,
    eventId = eventId,
    type = NativeEventType.BOUNDARY_REACHED,
    planId = planId,
    planGeneration = planGeneration,
    segmentId = "$planId:$segmentIndex",
    segmentIndex = segmentIndex,
    expectedMode = mode,
    expectedCycleCount = cycleCount,
    scheduledAtMs = scheduledAtMs,
    occurredAtMs = occurredAtMs,
  )

  private fun assertJournalError(expected: JournalErrorCode, block: () -> Unit) {
    try {
      block()
      fail("Expected NativeJournalException($expected), but no exception was thrown")
    } catch (e: NativeJournalException) {
      assertEquals("Unexpected error code: ${e.message}", expected, e.errorCode)
    }
  }

  private fun assertCorrupt(rawJson: String) {
    assertJournalError(JournalErrorCode.JOURNAL_CORRUPT) {
      StrictJsonCodec.decodeSnapshot(rawJson)
    }
  }

  @Test
  fun roundTripsEmptySnapshot() {
    val empty = JournalSnapshot.empty()
    val encoded = StrictJsonCodec.encodeSnapshot(empty)
    val decoded = StrictJsonCodec.decodeSnapshot(encoded)

    assertEquals(empty, decoded)
    assertEquals(0L, decoded.lastAssignedEventSeq)
    assertEquals(0L, decoded.lastAckedEventSeq)
    assertEquals(AcceptedPlanState.EMPTY, decoded.acceptedPlanState)
    assertTrue(decoded.recentAcceptedInterruptionIds.isEmpty())
    assertTrue(decoded.events.isEmpty())
    assertNull(decoded.validate())
  }

  @Test
  fun roundTripsSnapshotContainingAllSixSupportedEventTypes() {
    val events = listOf(
      boundaryEvent(seq = 1L, segmentIndex = 0),
      NativeEventRecord(
        eventSeq = 2L,
        eventId = "plan-A:7:1:transitionExecuted",
        type = NativeEventType.TRANSITION_EXECUTED,
        planId = "plan-A",
        planGeneration = 7L,
        segmentId = "plan-A:1",
        segmentIndex = 1,
        expectedMode = NativeTimerMode.SHORT_BREAK,
        expectedCycleCount = 0,
        scheduledAtMs = 1_767_270_300_000L,
        occurredAtMs = 1_767_270_300_010L,
      ),
      boundaryEvent(
        seq = 3L,
        segmentIndex = 1,
        mode = NativeTimerMode.SHORT_BREAK,
        cycleCount = 0,
      ),
      NativeEventRecord(
        eventSeq = 4L,
        eventId = "plan-A:7:1:planExhausted",
        type = NativeEventType.PLAN_EXHAUSTED,
        planId = "plan-A",
        planGeneration = 7L,
        segmentId = "plan-A:1",
        segmentIndex = 1,
        expectedMode = NativeTimerMode.POMODORO,
        expectedCycleCount = 1,
        scheduledAtMs = 1_767_270_600_000L,
        occurredAtMs = 1_767_270_600_050L,
      ),
      NativeEventRecord(
        eventSeq = 5L,
        eventId = "int-task-removed-1",
        type = NativeEventType.INTERRUPTED_BY_TASK_REMOVED,
        occurredAtMs = 1_767_270_700_000L,
      ),
      NativeEventRecord(
        eventSeq = 6L,
        eventId = "int-reboot-1",
        type = NativeEventType.INTERRUPTED_BY_REBOOT,
        planId = "plan-A",
        planGeneration = 7L,
        occurredAtMs = 1_767_270_800_000L,
      ),
      NativeEventRecord(
        eventSeq = 7L,
        eventId = "int-alarm-lost-1",
        type = NativeEventType.ALARM_PERMISSION_LOST,
        planId = "plan-A",
        planGeneration = 7L,
        segmentId = "plan-A:1",
        segmentIndex = 1,
        expectedMode = NativeTimerMode.LONG_BREAK,
        expectedCycleCount = 3,
        scheduledAtMs = 1_767_270_900_000L,
        occurredAtMs = 1_767_270_900_020L,
      ),
    )

    val snapshot = JournalSnapshot(
      lastAssignedEventSeq = 7L,
      lastAckedEventSeq = 0L,
      acceptedPlanState = AcceptedPlanState(
        planId = "plan-A",
        planGeneration = 7L,
        finalSegmentIndex = 1,
        lastAcceptedBoundarySegmentIndex = 1,
        planExhaustedAccepted = true,
        lastAcceptedTransitionSegmentIndex = 1,
      ),
      recentAcceptedInterruptionIds = listOf("prev-int-1", "prev-int-2"),
      events = events,
    )

    val decoded = StrictJsonCodec.decodeSnapshotBytes(StrictJsonCodec.encodeSnapshotBytes(snapshot))
    assertEquals(snapshot, decoded)
    assertEquals(snapshot.hashCode(), decoded.hashCode())
  }

  @Test
  fun validatesAcceptedPlanStateTransitionsAndGuards() {
    val unregistered = AcceptedPlanState.EMPTY

    // Deterministic event rejected before registerBounds.
    assertJournalError(JournalErrorCode.PLAN_BOUNDS_NOT_REGISTERED) {
      unregistered.applyEvent(boundaryEvent(seq = 1L, segmentIndex = 0))
    }

    // Register plan-A (gen 7, finalSegmentIndex = 2).
    val registered = unregistered.registerBounds("plan-A", 7L, 2)
    assertEquals(7L, registered.planGeneration)
    assertEquals(2, registered.finalSegmentIndex)
    assertEquals(-1, registered.lastAcceptedBoundarySegmentIndex)

    // Cannot overwrite already-registered bounds for same planId/generation.
    assertJournalError(JournalErrorCode.INVALID_EVENT_ORDER) {
      registered.registerBounds("plan-A", 7L, 3)
    }

    // Conflicting planId at same generation rejected.
    assertJournalError(JournalErrorCode.PLAN_ID_CONFLICT) {
      registered.registerBounds("plan-B", 7L, 2)
    }

    // Stale generation rejected.
    assertJournalError(JournalErrorCode.STALE_PLAN_EVENT) {
      registered.registerBounds("plan-old", 6L, 2)
    }

    // First boundary must be 0 (not 1).
    assertJournalError(JournalErrorCode.INVALID_EVENT_ORDER) {
      registered.applyEvent(boundaryEvent(seq = 1L, segmentIndex = 1))
    }

    // Sequential boundary 0 accepted.
    val after0 = registered.applyEvent(boundaryEvent(seq = 1L, segmentIndex = 0))
    assertEquals(0, after0.lastAcceptedBoundarySegmentIndex)

    // Skipped boundary 2 rejected.
    assertJournalError(JournalErrorCode.INVALID_EVENT_ORDER) {
      after0.applyEvent(boundaryEvent(seq = 2L, segmentIndex = 2))
    }

    // Delayed duplicate boundary 0 rejected.
    assertJournalError(JournalErrorCode.DUPLICATE_EVENT) {
      after0.applyEvent(boundaryEvent(seq = 2L, segmentIndex = 0))
    }

    // Premature planExhausted(0) on finalSegmentIndex=2 rejected.
    assertJournalError(JournalErrorCode.INVALID_EVENT_ORDER) {
      after0.applyEvent(
        NativeEventRecord(
          eventSeq = 2L,
          eventId = "plan-A:7:0:planExhausted",
          type = NativeEventType.PLAN_EXHAUSTED,
          planId = "plan-A",
          planGeneration = 7L,
          segmentId = "plan-A:0",
          segmentIndex = 0,
          expectedMode = NativeTimerMode.SHORT_BREAK,
          expectedCycleCount = 0,
          scheduledAtMs = 100L,
          occurredAtMs = 100L,
        ),
      )
    }

    // transitionExecuted uses an independent monotonic cursor (skips allowed).
    val afterTrans1 = after0.applyEvent(
      NativeEventRecord(
        eventSeq = 2L,
        eventId = "plan-A:7:1:transitionExecuted",
        type = NativeEventType.TRANSITION_EXECUTED,
        planId = "plan-A",
        planGeneration = 7L,
        segmentId = "plan-A:1",
        segmentIndex = 1,
        expectedMode = NativeTimerMode.SHORT_BREAK,
        expectedCycleCount = 0,
        scheduledAtMs = 100L,
        occurredAtMs = 100L,
      ),
    )
    assertEquals(1, afterTrans1.lastAcceptedTransitionSegmentIndex)
    assertEquals(0, afterTrans1.lastAcceptedBoundarySegmentIndex)

    val afterTrans2 = afterTrans1.applyEvent(
      NativeEventRecord(
        eventSeq = 3L,
        eventId = "plan-A:7:2:transitionExecuted",
        type = NativeEventType.TRANSITION_EXECUTED,
        planId = "plan-A",
        planGeneration = 7L,
        segmentId = "plan-A:2",
        segmentIndex = 2,
        expectedMode = NativeTimerMode.POMODORO,
        expectedCycleCount = 1,
        scheduledAtMs = 200L,
        occurredAtMs = 200L,
      ),
    )
    assertEquals(2, afterTrans2.lastAcceptedTransitionSegmentIndex)

    // Duplicate/older transitionExecuted rejected.
    assertJournalError(JournalErrorCode.DUPLICATE_EVENT) {
      afterTrans2.applyEvent(
        NativeEventRecord(
          eventSeq = 4L,
          eventId = "plan-A:7:1:transitionExecuted-dup",
          type = NativeEventType.TRANSITION_EXECUTED,
          planId = "plan-A",
          planGeneration = 7L,
          segmentId = "plan-A:1",
          segmentIndex = 1,
          expectedMode = NativeTimerMode.SHORT_BREAK,
          expectedCycleCount = 0,
          scheduledAtMs = 100L,
          occurredAtMs = 100L,
        ),
      )
    }

    // planExhausted(2) rejected until boundaryReached(2) is accepted.
    val exhaust2 = NativeEventRecord(
      eventSeq = 5L,
      eventId = "plan-A:7:2:planExhausted",
      type = NativeEventType.PLAN_EXHAUSTED,
      planId = "plan-A",
      planGeneration = 7L,
      segmentId = "plan-A:2",
      segmentIndex = 2,
      expectedMode = NativeTimerMode.SHORT_BREAK,
      expectedCycleCount = 1,
      scheduledAtMs = 300L,
      occurredAtMs = 300L,
    )
    val after1 = afterTrans2.applyEvent(boundaryEvent(seq = 4L, segmentIndex = 1))
    assertJournalError(JournalErrorCode.INVALID_EVENT_ORDER) {
      after1.applyEvent(exhaust2)
    }

    // Out-of-bounds segmentIndex rejected before exhaustion.
    assertJournalError(JournalErrorCode.INVALID_SEGMENT_INDEX) {
      after1.applyEvent(boundaryEvent(seq = 5L, segmentIndex = 3))
    }

    val after2 = after1.applyEvent(boundaryEvent(seq = 5L, segmentIndex = 2))
    val exhausted = after2.applyEvent(exhaust2)
    assertTrue(exhausted.planExhaustedAccepted)

    // Exhaustion is terminal: reject subsequent boundaryReached (even out of bounds) & transitionExecuted.
    assertJournalError(JournalErrorCode.PLAN_ALREADY_EXHAUSTED) {
      exhausted.applyEvent(boundaryEvent(seq = 6L, segmentIndex = 3))
    }
    assertJournalError(JournalErrorCode.PLAN_ALREADY_EXHAUSTED) {
      exhausted.applyEvent(boundaryEvent(seq = 6L, segmentIndex = 2))
    }
    assertJournalError(JournalErrorCode.PLAN_ALREADY_EXHAUSTED) {
      exhausted.applyEvent(
        NativeEventRecord(
          eventSeq = 6L,
          eventId = "plan-A:7:2:transition-after",
          type = NativeEventType.TRANSITION_EXECUTED,
          planId = "plan-A",
          planGeneration = 7L,
          segmentId = "plan-A:2",
          segmentIndex = 2,
          expectedMode = NativeTimerMode.POMODORO,
          expectedCycleCount = 1,
          scheduledAtMs = 400L,
          occurredAtMs = 400L,
        ),
      )
    }
    assertJournalError(JournalErrorCode.DUPLICATE_EVENT) {
      exhausted.applyEvent(exhaust2.copy(eventSeq = 6L))
    }

    // Non-plan interruption remains allowed after exhaustion and preserves exhaustion flag.
    val afterInterruption = exhausted.applyEvent(
      NativeEventRecord(
        eventSeq = 6L,
        eventId = "int-after-exhaust",
        type = NativeEventType.INTERRUPTED_BY_REBOOT,
        planId = "plan-A",
        planGeneration = 7L,
        occurredAtMs = 500L,
      ),
    )
    assertTrue(afterInterruption.planExhaustedAccepted)
    assertEquals(2, afterInterruption.lastAcceptedBoundarySegmentIndex)

    // Newer generation resets cursor and exhaustion cleanly.
    val nextPlan = exhausted.registerBounds("plan-B", 8L, 0)
    assertEquals("plan-B", nextPlan.planId)
    assertEquals(8L, nextPlan.planGeneration)
    assertEquals(-1, nextPlan.lastAcceptedBoundarySegmentIndex)
    assertEquals(-1, nextPlan.lastAcceptedTransitionSegmentIndex)
    assertEquals(false, nextPlan.planExhaustedAccepted)
    assertEquals(0, nextPlan.applyEvent(boundaryEvent(seq = 7L, planId = "plan-B", planGeneration = 8L, segmentIndex = 0)).lastAcceptedBoundarySegmentIndex)

    // Stale event from gen 7 rejected after gen 8 registered.
    assertJournalError(JournalErrorCode.STALE_PLAN_EVENT) {
      nextPlan.applyEvent(boundaryEvent(seq = 7L, planId = "plan-A", planGeneration = 7L, segmentIndex = 0))
    }
    // Same-gen conflicting planId rejected.
    assertJournalError(JournalErrorCode.PLAN_ID_CONFLICT) {
      nextPlan.applyEvent(boundaryEvent(seq = 7L, planId = "plan-C", planGeneration = 8L, segmentIndex = 0))
    }
  }

  @Test
  fun rejectsHalfPopulatedOptionalPairsForInterruptionEvents() {
    val halfPlan = NativeEventRecord(
      eventSeq = 1L,
      eventId = "half-plan",
      type = NativeEventType.INTERRUPTED_BY_TASK_REMOVED,
      planId = "plan-A",
      planGeneration = null,
      occurredAtMs = 100L,
    )
    assertNotNull(halfPlan.validate())

    val halfSeg = NativeEventRecord(
      eventSeq = 1L,
      eventId = "half-seg",
      type = NativeEventType.INTERRUPTED_BY_REBOOT,
      segmentId = "plan-A:0",
      segmentIndex = null,
      occurredAtMs = 100L,
    )
    assertNotNull(halfSeg.validate())

    val halfMode = NativeEventRecord(
      eventSeq = 1L,
      eventId = "half-mode",
      type = NativeEventType.ALARM_PERMISSION_LOST,
      expectedMode = NativeTimerMode.POMODORO,
      expectedCycleCount = null,
      occurredAtMs = 100L,
    )
    assertNotNull(halfMode.validate())

    // Deterministic event missing scheduledAtMs fails.
    val missingScheduled = boundaryEvent(seq = 1L).copy(scheduledAtMs = null)
    assertNotNull(missingScheduled.validate())
  }

  @Test
  fun rejectsDuplicateKeysAtEveryNestingLevel() {
    val dupRoot =
      """{"schemaVersion":1,"schemaVersion":1,"lastAssignedEventSeq":0,"lastAckedEventSeq":0,"acceptedPlanState":{"planId":null,"planGeneration":-1,"finalSegmentIndex":null,"lastAcceptedBoundarySegmentIndex":-1,"planExhaustedAccepted":false,"lastAcceptedTransitionSegmentIndex":-1},"recentAcceptedInterruptionIds":[],"events":[]}"""
    assertCorrupt(dupRoot)

    val dupNested =
      """{"schemaVersion":1,"lastAssignedEventSeq":0,"lastAckedEventSeq":0,"acceptedPlanState":{"planId":null,"planId":null,"planGeneration":-1,"finalSegmentIndex":null,"lastAcceptedBoundarySegmentIndex":-1,"planExhaustedAccepted":false,"lastAcceptedTransitionSegmentIndex":-1},"recentAcceptedInterruptionIds":[],"events":[]}"""
    assertCorrupt(dupNested)
  }

  @Test
  fun rejectsIncorrectJsonTypesAndNonIntegerNumbers() {
    val emptyJson = StrictJsonCodec.encodeSnapshot(JournalSnapshot.empty())

    assertCorrupt(emptyJson.replace("\"schemaVersion\":1", "\"schemaVersion\":1.0"))
    assertCorrupt(emptyJson.replace("\"schemaVersion\":1", "\"schemaVersion\":1e0"))
    assertCorrupt(emptyJson.replace("\"schemaVersion\":1", "\"schemaVersion\":\"1\""))
    assertCorrupt(emptyJson.replace("\"lastAssignedEventSeq\":0", "\"lastAssignedEventSeq\":-0"))
    assertCorrupt(emptyJson.replace("\"lastAssignedEventSeq\":0", "\"lastAssignedEventSeq\":01"))
    assertCorrupt(emptyJson.replace("\"lastAssignedEventSeq\":0", "\"lastAssignedEventSeq\":99999999999999999999999"))
    assertCorrupt(emptyJson.replace("\"planExhaustedAccepted\":false", "\"planExhaustedAccepted\":0"))
    assertCorrupt(emptyJson.replace("\"events\":[]", "\"events\":{}"))
    assertCorrupt(emptyJson.replace("\"recentAcceptedInterruptionIds\":[]", "\"recentAcceptedInterruptionIds\":[123]"))
    assertCorrupt(emptyJson.replace("\"lastAckedEventSeq\":0", "\"lastAckedEventSeq\":null"))
    assertCorrupt(emptyJson.replace("\"schemaVersion\":1", "\"schemaVersion\":2147483648"))
  }

  @Test
  fun rejectsMissingRequiredFieldsAndUnexpectedKeys() {
    val missingEvents =
      """{"schemaVersion":1,"lastAssignedEventSeq":0,"lastAckedEventSeq":0,"acceptedPlanState":{"planId":null,"planGeneration":-1,"finalSegmentIndex":null,"lastAcceptedBoundarySegmentIndex":-1,"planExhaustedAccepted":false,"lastAcceptedTransitionSegmentIndex":-1},"recentAcceptedInterruptionIds":[]}"""
    assertCorrupt(missingEvents)

    val extraRootKey =
      """{"schemaVersion":1,"extra":true,"lastAssignedEventSeq":0,"lastAckedEventSeq":0,"acceptedPlanState":{"planId":null,"planGeneration":-1,"finalSegmentIndex":null,"lastAcceptedBoundarySegmentIndex":-1,"planExhaustedAccepted":false,"lastAcceptedTransitionSegmentIndex":-1},"recentAcceptedInterruptionIds":[],"events":[]}"""
    assertCorrupt(extraRootKey)

    val missingPlanKey =
      """{"schemaVersion":1,"lastAssignedEventSeq":0,"lastAckedEventSeq":0,"acceptedPlanState":{"planId":null,"planGeneration":-1,"lastAcceptedBoundarySegmentIndex":-1,"planExhaustedAccepted":false,"lastAcceptedTransitionSegmentIndex":-1},"recentAcceptedInterruptionIds":[],"events":[]}"""
    assertCorrupt(missingPlanKey)
  }

  @Test
  fun rejectsUnknownTypesModesAndUnsupportedSchemaVersions() {
    val snapshot = JournalSnapshot(
      lastAssignedEventSeq = 1L,
      lastAckedEventSeq = 0L,
      acceptedPlanState = AcceptedPlanState(
        planId = "plan-A",
        planGeneration = 7L,
        finalSegmentIndex = 0,
        lastAcceptedBoundarySegmentIndex = 0,
      ),
      events = listOf(boundaryEvent(seq = 1L)),
    )
    val base = StrictJsonCodec.encodeSnapshot(snapshot)

    assertCorrupt(base.replace("\"schemaVersion\":1", "\"schemaVersion\":2"))
    assertCorrupt(base.replaceFirst("\"type\":\"boundaryReached\"", "\"type\":\"unknownEvent\""))
    assertCorrupt(base.replaceFirst("\"expectedMode\":\"pomodoro\"", "\"expectedMode\":\"focus\""))
    // Unsupported nested event schemaVersion (leave root schemaVersion == 1).
    val rootChanged = base.replace("\"schemaVersion\":1", "\"schemaVersion\":2")
    assertCorrupt(rootChanged.replaceFirst("\"schemaVersion\":2", "\"schemaVersion\":1"))
  }

  @Test
  fun rejectsMalformedJsonTrailingGarbageAndInvalidUtf8() {
    assertCorrupt("")
    assertCorrupt("   ")
    assertCorrupt("[]")
    assertCorrupt("{")
    assertCorrupt("""{"a":1,}""")
    assertCorrupt(StrictJsonCodec.encodeSnapshot(JournalSnapshot.empty()) + " trailing")
    assertCorrupt(StrictJsonCodec.encodeSnapshot(JournalSnapshot.empty()) + "{}")
    assertCorrupt("""{"schemaVersion":1,"bad":"\x"}""")
    assertCorrupt("{\"schemaVersion\":1,\"bad\":\"line\nbreak\"}")
    assertCorrupt("[[[[[[[[[[0]]]]]]]]]]")

    // Invalid UTF-8 continuation byte.
    assertJournalError(JournalErrorCode.JOURNAL_CORRUPT) {
      StrictJsonCodec.decodeSnapshotBytes(byteArrayOf(0xC3.toByte(), 0x28.toByte()))
    }
  }

  @Test
  fun rejectsInvalidAcceptedPlanStateInvariants() {
    assertNotNull(AcceptedPlanState(planGeneration = -2L).validate())
    assertNotNull(AcceptedPlanState(planId = "x", planGeneration = -1L).validate())
    assertNotNull(AcceptedPlanState(planGeneration = -1L, finalSegmentIndex = 0).validate())
    assertNotNull(AcceptedPlanState(planGeneration = -1L, planExhaustedAccepted = true).validate())
    assertNotNull(AcceptedPlanState(planId = null, planGeneration = 0L).validate())
    assertNotNull(AcceptedPlanState(planId = "plan-A", planGeneration = 0L, finalSegmentIndex = 128).validate())
    assertNotNull(
      AcceptedPlanState(
        planId = "plan-A",
        planGeneration = 0L,
        finalSegmentIndex = null,
        lastAcceptedBoundarySegmentIndex = 0,
      ).validate(),
    )
    assertNotNull(
      AcceptedPlanState(
        planId = "plan-A",
        planGeneration = 0L,
        finalSegmentIndex = 3,
        lastAcceptedBoundarySegmentIndex = 4,
      ).validate(),
    )
    assertNotNull(
      AcceptedPlanState(
        planId = "plan-A",
        planGeneration = 0L,
        finalSegmentIndex = 3,
        lastAcceptedBoundarySegmentIndex = 2,
        planExhaustedAccepted = true,
      ).validate(),
    )
  }

  @Test
  fun rejectsSequenceGapsDuplicatesAndOutOfOrderEvents() {
    // Missing intermediate sequence: header 10..13, events [11, 13].
    val gap = JournalSnapshot(
      lastAssignedEventSeq = 13L,
      lastAckedEventSeq = 10L,
      events = listOf(boundaryEvent(seq = 11L, segmentIndex = 0), boundaryEvent(seq = 13L, segmentIndex = 1)),
    )
    assertNotNull(gap.validate())

    // Missing trailing sequence: header 10..13, events [11, 12].
    val missingTrailing = JournalSnapshot(
      lastAssignedEventSeq = 13L,
      lastAckedEventSeq = 10L,
      events = listOf(boundaryEvent(seq = 11L, segmentIndex = 0), boundaryEvent(seq = 12L, segmentIndex = 1)),
    )
    assertNotNull(missingTrailing.validate())

    // Duplicate sequence: header 10..12, events [11, 11].
    val dupSeq = JournalSnapshot(
      lastAssignedEventSeq = 12L,
      lastAckedEventSeq = 10L,
      events = listOf(boundaryEvent(seq = 11L, segmentIndex = 0), boundaryEvent(seq = 11L, segmentIndex = 1)),
    )
    assertNotNull(dupSeq.validate())

    // Out-of-order: header 10..12, events [12, 11].
    val outOfOrder = JournalSnapshot(
      lastAssignedEventSeq = 12L,
      lastAckedEventSeq = 10L,
      events = listOf(boundaryEvent(seq = 12L, segmentIndex = 1), boundaryEvent(seq = 11L, segmentIndex = 0)),
    )
    assertNotNull(outOfOrder.validate())

    // Non-empty events when lastAcked == lastAssigned.
    val nonEmptyAtZeroPending = JournalSnapshot(
      lastAssignedEventSeq = 10L,
      lastAckedEventSeq = 10L,
      events = listOf(boundaryEvent(seq = 11L, segmentIndex = 0)),
    )
    assertNotNull(nonEmptyAtZeroPending.validate())

    // Encoded gap must be rejected by StrictJsonCodec.
    assertJournalError(JournalErrorCode.JOURNAL_CORRUPT) {
      StrictJsonCodec.encodeSnapshot(gap)
    }
  }

  @Test
  fun rejectsDuplicatePendingEventIdsAndInvalidInterruptionIds() {
    val dupEventId = JournalSnapshot(
      lastAssignedEventSeq = 2L,
      lastAckedEventSeq = 0L,
      events = listOf(
        boundaryEvent(seq = 1L, segmentIndex = 0, eventId = "same-id"),
        boundaryEvent(seq = 2L, segmentIndex = 1, eventId = "same-id"),
      ),
    )
    assertNotNull(dupEventId.validate())

    val dupInterruptionId = JournalSnapshot(
      recentAcceptedInterruptionIds = listOf("int-1", "int-1"),
    )
    assertNotNull(dupInterruptionId.validate())

    val blankInterruptionId = JournalSnapshot(
      recentAcceptedInterruptionIds = listOf("   "),
    )
    assertNotNull(blankInterruptionId.validate())

    val oversizedId = "a".repeat(JournalConstants.MAX_ID_LENGTH + 1)
    assertNotNull(JournalSnapshot(recentAcceptedInterruptionIds = listOf(oversizedId)).validate())
  }

  @Test
  fun enforcesPendingEventInterruptionAndSerializedByteLimits() {
    // 512 events is structurally valid; 513 is rejected.
    val events512 = (1..JournalConstants.MAX_PENDING_EVENTS).map { i ->
      NativeEventRecord(
        eventSeq = i.toLong(),
        eventId = "e$i",
        type = NativeEventType.INTERRUPTED_BY_REBOOT,
        occurredAtMs = i.toLong(),
      )
    }
    val snap512 = JournalSnapshot(
      lastAssignedEventSeq = JournalConstants.MAX_PENDING_EVENTS.toLong(),
      lastAckedEventSeq = 0L,
      events = events512,
    )
    assertNull(snap512.validate())
    val encoded512 = StrictJsonCodec.encodeSnapshot(snap512)
    assertEquals(snap512, StrictJsonCodec.decodeSnapshot(encoded512))

    val snap513 = JournalSnapshot(
      lastAssignedEventSeq = (JournalConstants.MAX_PENDING_EVENTS + 1).toLong(),
      lastAckedEventSeq = 0L,
      events = events512 + NativeEventRecord(
        eventSeq = 513L,
        eventId = "e513",
        type = NativeEventType.INTERRUPTED_BY_REBOOT,
        occurredAtMs = 513L,
      ),
    )
    assertNotNull(snap513.validate())

    // 64 interruption IDs valid; 65 rejected.
    val ids64 = (1..JournalConstants.MAX_RECENT_INTERRUPTION_IDS).map { "i$it" }
    assertNull(JournalSnapshot(recentAcceptedInterruptionIds = ids64).validate())
    assertNotNull(JournalSnapshot(recentAcceptedInterruptionIds = ids64 + "i65").validate())

    // Serialized UTF-8 byte limit > 524,288 rejected on decode.
    val oversizedBytes = ByteArray(JournalConstants.MAX_SERIALIZED_BYTES + 1) { ' '.code.toByte() }
    assertJournalError(JournalErrorCode.JOURNAL_CORRUPT) {
      StrictJsonCodec.decodeSnapshotBytes(oversizedBytes)
    }
    val oversizedJson = " ".repeat(JournalConstants.MAX_SERIALIZED_BYTES + 1)
    assertTrue(oversizedJson.toByteArray(StandardCharsets.UTF_8).size > JournalConstants.MAX_SERIALIZED_BYTES)
    assertJournalError(JournalErrorCode.JOURNAL_CORRUPT) {
      StrictJsonCodec.decodeSnapshot(oversizedJson)
    }

    // Structurally valid 512-event snapshot whose JSON-escaped UTF-8 payload exceeds 524,288 bytes.
    val escapedChunk = "\\".repeat(JournalConstants.MAX_ID_LENGTH - 4)
    val heavyEvents = (1..JournalConstants.MAX_PENDING_EVENTS).map { i ->
      NativeEventRecord(
        eventSeq = i.toLong(),
        eventId = "$escapedChunk${i.toString().padStart(4, '0')}",
        type = NativeEventType.BOUNDARY_REACHED,
        planId = "a" + "\u0001".repeat(JournalConstants.MAX_ID_LENGTH - 2) + "z",
        planGeneration = 1L,
        segmentId = "a" + "\u0002".repeat(JournalConstants.MAX_ID_LENGTH - 2) + "z",
        segmentIndex = 0,
        expectedMode = NativeTimerMode.POMODORO,
        expectedCycleCount = 0,
        scheduledAtMs = 1_000L,
        occurredAtMs = 1_000L,
      )
    }
    val heavySnap = JournalSnapshot(
      lastAssignedEventSeq = JournalConstants.MAX_PENDING_EVENTS.toLong(),
      lastAckedEventSeq = 0L,
      events = heavyEvents,
    )
    assertNull(heavySnap.validate())
    assertJournalError(JournalErrorCode.JOURNAL_FULL) {
      StrictJsonCodec.encodeSnapshot(heavySnap)
    }
  }

  @Test
  fun snapshotCollectionsAreDefensivelyCopiedAndUnmodifiable() {
    val mutableIds = mutableListOf("int-1")
    val mutableEvents = mutableListOf(boundaryEvent(seq = 1L))
    val snapshot = JournalSnapshot(
      lastAssignedEventSeq = 1L,
      lastAckedEventSeq = 0L,
      recentAcceptedInterruptionIds = mutableIds,
      events = mutableEvents,
    )

    mutableIds.clear()
    mutableEvents.clear()

    assertEquals(1, snapshot.recentAcceptedInterruptionIds.size)
    assertEquals(1, snapshot.events.size)

    try {
      (snapshot.events as MutableList<NativeEventRecord>).clear()
      fail("Expected UnsupportedOperationException when mutating snapshot.events")
    } catch (_: UnsupportedOperationException) {
      // Expected
    }
    try {
      (snapshot.recentAcceptedInterruptionIds as MutableList<String>).clear()
      fail("Expected UnsupportedOperationException when mutating snapshot.recentAcceptedInterruptionIds")
    } catch (_: UnsupportedOperationException) {
      // Expected
    }
  }
}
