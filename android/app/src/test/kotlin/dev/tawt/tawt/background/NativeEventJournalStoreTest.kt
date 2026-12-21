package dev.tawt.tawt.background

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException
import java.nio.charset.StandardCharsets

class NativeEventJournalStoreTest {
  @get:Rule
  val tempFolder = TemporaryFolder()

  private fun newFixture(): Triple<File, FakeAtomicFileOps, NativeEventJournalStore> {
    val dir = File(tempFolder.root, JournalConstants.STORAGE_DIR_NAME)
    val ops = FakeAtomicFileOps()
    val io = AtomicJournalFileIO(dir, fileOps = ops)
    val store = NativeEventJournalStore(io)
    return Triple(dir, ops, store)
  }

  private fun boundaryRequest(
    planId: String = "plan-A",
    planGeneration: Long = 7L,
    segmentIndex: Int = 0,
    mode: NativeTimerMode = NativeTimerMode.POMODORO,
    cycleCount: Int = 0,
    scheduledAtMs: Long = 1_767_268_800_000L + segmentIndex * 1_500_000L,
    occurredAtMs: Long = scheduledAtMs + 10L,
    eventId: String = "$planId:$planGeneration:$segmentIndex:boundaryReached",
  ): EventAppendRequest = EventAppendRequest(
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

  private fun interruptionRequest(
    eventId: String,
    type: NativeEventType = NativeEventType.INTERRUPTED_BY_REBOOT,
    occurredAtMs: Long = 1_767_270_000_000L,
    planId: String? = null,
    planGeneration: Long? = null,
  ): EventAppendRequest = EventAppendRequest(
    eventId = eventId,
    type = type,
    planId = planId,
    planGeneration = planGeneration,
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

  @Test
  fun freshJournalLoadsHealthyAndEmpty() {
    val (_, _, store) = newFixture()
    val status = store.load()

    assertEquals(JournalHealth.HEALTHY, status.health)
    assertEquals(0, status.pendingCount)
    assertEquals(0L, status.fileSizeBytes)
    assertEquals(0L, status.lastAssignedEventSeq)
    assertEquals(0L, status.lastAckedEventSeq)
    assertEquals(-1L, status.acceptedPlanGeneration)
    assertNull(status.errorCode)
    assertFalse(store.hasPendingEvents())
    assertTrue(store.readPendingEvents().events.isEmpty())
    store.assertClearForPlanChange()
  }

  @Test
  fun appendsRetrievesAndPreservesMonotonicSequencesAcrossRestart() {
    val (dir, ops, store) = newFixture()

    store.registerPlanBounds("plan-A", 7L, finalSegmentIndex = 2)
    val e1 = store.appendEvent(boundaryRequest(segmentIndex = 0))
    val e2 = store.appendEvent(boundaryRequest(segmentIndex = 1, mode = NativeTimerMode.SHORT_BREAK))

    assertEquals(1L, e1.eventSeq)
    assertEquals(2L, e2.eventSeq)
    assertTrue(store.hasPendingEvents())

    // Acknowledge all events and prune pending queue.
    val ack = store.acknowledgeThrough(2L)
    assertEquals(2L, ack.ackedThroughEventSeq)
    assertEquals(2, ack.removedCount)
    assertEquals(0, ack.remainingCount)
    assertEquals(JournalHealth.HEALTHY, ack.health)
    assertFalse(store.hasPendingEvents())

    // Recreate store instance (simulates process restart).
    val restarted = NativeEventJournalStore(AtomicJournalFileIO(dir, fileOps = ops))
    val status = restarted.load()
    assertEquals(2L, status.lastAssignedEventSeq)
    assertEquals(2L, status.lastAckedEventSeq)
    assertEquals(7L, status.acceptedPlanGeneration)
    assertEquals(0, status.pendingCount)

    // Next appended event continues strictly at eventSeq = 3.
    val e3 = restarted.appendEvent(boundaryRequest(segmentIndex = 2))
    assertEquals(3L, e3.eventSeq)
  }

  @Test
  fun enforcesCumulativeAcknowledgementAndStaleIdempotency() {
    val (_, ops, store) = newFixture()
    store.registerPlanBounds("plan-A", 7L, finalSegmentIndex = 3)
    store.appendEvent(boundaryRequest(segmentIndex = 0))
    store.appendEvent(boundaryRequest(segmentIndex = 1))
    store.appendEvent(boundaryRequest(segmentIndex = 2))

    // Reject negative ack sequence.
    assertJournalError(JournalErrorCode.INVALID_ARGUMENT) {
      store.acknowledgeThrough(-1L)
    }

    // Reject ack beyond assigned sequence.
    assertJournalError(JournalErrorCode.INVALID_ACK_SEQUENCE) {
      store.acknowledgeThrough(4L)
    }

    val partial = store.acknowledgeThrough(2L)
    assertEquals(2L, partial.ackedThroughEventSeq)
    assertEquals(2, partial.removedCount)
    assertEquals(1, partial.remainingCount)
    assertEquals(listOf(3L), store.readPendingEvents().events.map { it.eventSeq })

    // Stale/duplicate ack performs zero disk writes.
    val writesBefore = ops.writeTempCalls
    val stale = store.acknowledgeThrough(1L)
    assertEquals(2L, stale.ackedThroughEventSeq)
    assertEquals(0, stale.removedCount)
    assertEquals(1, stale.remainingCount)
    assertEquals(writesBefore, ops.writeTempCalls)

    val exactDup = store.acknowledgeThrough(2L)
    assertEquals(0, exactDup.removedCount)
    assertEquals(writesBefore, ops.writeTempCalls)
  }

  @Test
  fun preventsDuplicateEventsBeforeAndAfterAcknowledgementAndRestart() {
    val (dir, ops, store) = newFixture()
    store.registerPlanBounds("plan-A", 7L, finalSegmentIndex = 1)
    val e0 = store.appendEvent(boundaryRequest(segmentIndex = 0))
    assertEquals(1L, e0.eventSeq)

    // Duplicate pending eventId rejected with DUPLICATE_EVENT_ID.
    assertJournalError(JournalErrorCode.DUPLICATE_EVENT_ID) {
      store.appendEvent(boundaryRequest(segmentIndex = 0))
    }

    // Different eventId for same already-accepted segment rejected with DUPLICATE_EVENT.
    assertJournalError(JournalErrorCode.DUPLICATE_EVENT) {
      store.appendEvent(boundaryRequest(segmentIndex = 0, eventId = "plan-A:7:0:retry"))
    }

    val e1 = store.appendEvent(boundaryRequest(segmentIndex = 1))
    assertEquals(2L, e1.eventSeq)
    store.acknowledgeThrough(2L)

    // Restart and confirm post-ack duplicate is still permanently rejected.
    val restarted = NativeEventJournalStore(AtomicJournalFileIO(dir, fileOps = ops))
    assertJournalError(JournalErrorCode.DUPLICATE_EVENT) {
      restarted.appendEvent(boundaryRequest(segmentIndex = 1))
    }
    assertJournalError(JournalErrorCode.DUPLICATE_EVENT) {
      restarted.appendEvent(boundaryRequest(segmentIndex = 0))
    }
    assertEquals(2L, restarted.getJournalStatus().lastAssignedEventSeq)

    // Accept planExhausted(1), ack, restart, and verify terminal + duplicate rules.
    val exhaust = restarted.appendEvent(
      EventAppendRequest(
        eventId = "plan-A:7:1:planExhausted",
        type = NativeEventType.PLAN_EXHAUSTED,
        planId = "plan-A",
        planGeneration = 7L,
        segmentId = "plan-A:1",
        segmentIndex = 1,
        expectedMode = NativeTimerMode.POMODORO,
        expectedCycleCount = 1,
        scheduledAtMs = 1_767_270_300_000L,
        occurredAtMs = 1_767_270_300_010L,
      ),
    )
    assertEquals(3L, exhaust.eventSeq)
    restarted.acknowledgeThrough(3L)

    val afterRestart = NativeEventJournalStore(AtomicJournalFileIO(dir, fileOps = ops))
    assertJournalError(JournalErrorCode.DUPLICATE_EVENT) {
      afterRestart.appendEvent(
        EventAppendRequest(
          eventId = "plan-A:7:1:planExhausted",
          type = NativeEventType.PLAN_EXHAUSTED,
          planId = "plan-A",
          planGeneration = 7L,
          segmentId = "plan-A:1",
          segmentIndex = 1,
          expectedMode = NativeTimerMode.POMODORO,
          expectedCycleCount = 1,
          scheduledAtMs = 1_767_270_300_000L,
          occurredAtMs = 1_767_270_300_010L,
        ),
      )
    }
    assertJournalError(JournalErrorCode.PLAN_ALREADY_EXHAUSTED) {
      afterRestart.appendEvent(boundaryRequest(segmentIndex = 2))
    }
  }

  @Test
  fun enforcesRecentInterruptionIdDeduplicationWithFifoCap() {
    val (_, _, store) = newFixture()
    val first = store.appendEvent(interruptionRequest("int-1"))
    assertEquals(1L, first.eventSeq)

    // Duplicate while pending.
    assertJournalError(JournalErrorCode.DUPLICATE_EVENT_ID) {
      store.appendEvent(interruptionRequest("int-1"))
    }
    store.acknowledgeThrough(1L)

    // Duplicate after acknowledgement.
    assertJournalError(JournalErrorCode.DUPLICATE_EVENT) {
      store.appendEvent(interruptionRequest("int-1"))
    }

    // Fill 64 newer unique interruption IDs so int-1 rotates out of FIFO.
    for (i in 2..65) {
      val rec = store.appendEvent(interruptionRequest("int-$i", occurredAtMs = i.toLong()))
      store.acknowledgeThrough(rec.eventSeq)
    }
    assertJournalError(JournalErrorCode.DUPLICATE_EVENT) {
      store.appendEvent(interruptionRequest("int-65"))
    }
    // Oldest rotated out after 64 newer IDs.
    val reaccepted = store.appendEvent(interruptionRequest("int-1", occurredAtMs = 99L))
    assertTrue(reaccepted.eventSeq > 65L)
  }

  @Test
  fun enforcesPlanBoundsRegistrationRestrictionsAndBarrier() {
    val (_, _, store) = newFixture()

    // Cannot append deterministic event without registered bounds.
    assertJournalError(JournalErrorCode.PLAN_BOUNDS_NOT_REGISTERED) {
      store.appendEvent(boundaryRequest(segmentIndex = 0))
    }

    store.registerPlanBounds("plan-A", 7L, finalSegmentIndex = 2)
    store.appendEvent(boundaryRequest(segmentIndex = 0))

    // Pending event blocks both barrier and new registerPlanBounds.
    assertJournalError(JournalErrorCode.PLAN_BLOCKED_BY_PENDING_EVENTS) {
      store.assertClearForPlanChange()
    }
    assertJournalError(JournalErrorCode.PLAN_BLOCKED_BY_PENDING_EVENTS) {
      store.registerPlanBounds("plan-B", 8L, finalSegmentIndex = 2)
    }

    // Ack clears queue and unblocks new generation registration.
    store.acknowledgeThrough(1L)
    store.assertClearForPlanChange()

    // Same-generation overwrite and stale generation still blocked.
    assertJournalError(JournalErrorCode.INVALID_EVENT_ORDER) {
      store.registerPlanBounds("plan-A", 7L, finalSegmentIndex = 3)
    }
    assertJournalError(JournalErrorCode.PLAN_ID_CONFLICT) {
      store.registerPlanBounds("plan-B", 7L, finalSegmentIndex = 2)
    }
    assertJournalError(JournalErrorCode.STALE_PLAN_EVENT) {
      store.registerPlanBounds("plan-old", 6L, finalSegmentIndex = 2)
    }

    // Newer generation succeeds and resets cursors cleanly.
    val gen8 = store.registerPlanBounds("plan-B", 8L, finalSegmentIndex = 1)
    assertEquals(8L, gen8.planGeneration)
    assertEquals(-1, gen8.lastAcceptedBoundarySegmentIndex)
    assertEquals(false, gen8.planExhaustedAccepted)
  }

  @Test
  fun preservesCorruptJournalBytesAndFailsClosedIncludingOnAck() {
    val (dir, ops, _) = newFixture()
    dir.mkdirs()
    val file = File(dir, JournalConstants.JOURNAL_FILE_NAME)
    // Sequence gap: header 10..13 with events [11, 13].
    val gappedJson =
      """{"schemaVersion":1,"lastAssignedEventSeq":13,"lastAckedEventSeq":10,"acceptedPlanState":{"planId":null,"planGeneration":-1,"finalSegmentIndex":null,"lastAcceptedBoundarySegmentIndex":-1,"planExhaustedAccepted":false,"lastAcceptedTransitionSegmentIndex":-1},"recentAcceptedInterruptionIds":[],"events":[{"schemaVersion":1,"eventSeq":11,"eventId":"e11","type":"interruptedByReboot","planId":null,"planGeneration":null,"segmentId":null,"segmentIndex":null,"expectedMode":null,"expectedCycleCount":null,"scheduledAtMs":null,"occurredAtMs":100},{"schemaVersion":1,"eventSeq":13,"eventId":"e13","type":"interruptedByReboot","planId":null,"planGeneration":null,"segmentId":null,"segmentIndex":null,"expectedMode":null,"expectedCycleCount":null,"scheduledAtMs":null,"occurredAtMs":200}]}"""
    val originalBytes = gappedJson.toByteArray(StandardCharsets.UTF_8)
    file.writeBytes(originalBytes)

    val store = NativeEventJournalStore(AtomicJournalFileIO(dir, fileOps = ops))
    val status = store.load()
    assertEquals(JournalHealth.CORRUPT, status.health)
    assertEquals(JournalErrorCode.JOURNAL_CORRUPT, status.errorCode)
    assertEquals(originalBytes.size.toLong(), status.fileSizeBytes)
    assertNull(status.lastAssignedEventSeq)
    assertNull(status.lastAckedEventSeq)

    assertJournalError(JournalErrorCode.JOURNAL_CORRUPT) { store.readPendingEvents() }
    assertJournalError(JournalErrorCode.JOURNAL_CORRUPT) { store.hasPendingEvents() }
    assertJournalError(JournalErrorCode.JOURNAL_CORRUPT) { store.acknowledgeThrough(11L) }
    assertJournalError(JournalErrorCode.JOURNAL_CORRUPT) { store.appendEvent(interruptionRequest("e14")) }
    assertJournalError(JournalErrorCode.JOURNAL_CORRUPT) { store.assertClearForPlanChange() }
    assertJournalError(JournalErrorCode.JOURNAL_CORRUPT) {
      store.registerPlanBounds("plan-A", 1L, finalSegmentIndex = 0)
    }

    assertEquals(0, ops.writeTempCalls)
    assertArrayEquals(originalBytes, file.readBytes())
  }

  @Test
  fun enforcesPendingEventCapacityAndAllowsAckRecovery() {
    val (_, _, store) = newFixture()

    for (i in 1..JournalConstants.MAX_PENDING_EVENTS) {
      val rec = store.appendEvent(interruptionRequest("cap-$i", occurredAtMs = i.toLong()))
      assertEquals(i.toLong(), rec.eventSeq)
    }

    assertEquals(JournalHealth.FULL, store.getJournalStatus().health)
    assertEquals(JournalConstants.MAX_PENDING_EVENTS, store.getJournalStatus().pendingCount)

    // Further append fails closed with JOURNAL_FULL without evicting existing events.
    assertJournalError(JournalErrorCode.JOURNAL_FULL) {
      store.appendEvent(interruptionRequest("cap-513", occurredAtMs = 513L))
    }
    assertEquals(JournalConstants.MAX_PENDING_EVENTS, store.readPendingEvents().events.size)
    assertJournalError(JournalErrorCode.JOURNAL_FULL) {
      store.assertClearForPlanChange()
    }

    // Ack remains allowed while FULL and restores HEALTHY.
    val ack = store.acknowledgeThrough(10L)
    assertEquals(10, ack.removedCount)
    assertEquals(JournalConstants.MAX_PENDING_EVENTS - 10, ack.remainingCount)
    assertEquals(JournalHealth.HEALTHY, ack.health)

    val next = store.appendEvent(interruptionRequest("cap-513", occurredAtMs = 513L))
    assertEquals(513L, next.eventSeq)
  }

  @Test
  fun failedCommitDoesNotMutateMemoryOrUnblockPlanReplacement() {
    val (_, ops, store) = newFixture()
    store.registerPlanBounds("plan-A", 7L, finalSegmentIndex = 1)
    store.appendEvent(boundaryRequest(segmentIndex = 0))

    // Failed append leaves prior state intact.
    ops.failRename = IOException("Simulated rename failure on append")
    assertJournalError(JournalErrorCode.JOURNAL_IO_ERROR) {
      store.appendEvent(boundaryRequest(segmentIndex = 1))
    }
    ops.failRename = null

    val afterAppendFail = store.readPendingEvents()
    assertEquals(1L, afterAppendFail.lastAssignedEventSeq)
    assertEquals(1, afterAppendFail.events.size)

    // Failed ack must NOT clear pending events or unblock plan replacement.
    ops.failWriteTemp = IOException("Simulated ENOSPC on ack")
    assertJournalError(JournalErrorCode.JOURNAL_IO_ERROR) {
      store.acknowledgeThrough(1L)
    }
    ops.failWriteTemp = null

    assertEquals(1, store.readPendingEvents().events.size)
    assertJournalError(JournalErrorCode.PLAN_BLOCKED_BY_PENDING_EVENTS) {
      store.assertClearForPlanChange()
    }

    // Retry ack succeeds once I/O recovers.
    val ack = store.acknowledgeThrough(1L)
    assertEquals(1, ack.removedCount)
    assertEquals(0, ack.remainingCount)
    store.assertClearForPlanChange()
  }

  @Test
  fun postRenameDirectorySyncFailureReloadsActualDiskSnapshot() {
    val (_, ops, store) = newFixture()
    store.registerPlanBounds("plan-A", 7L, finalSegmentIndex = 1)

    // Fail syncDirectory AFTER Os.rename succeeds.
    ops.failSyncDir = IOException("Simulated EIO on dir fsync")
    assertJournalError(JournalErrorCode.JOURNAL_IO_ERROR) {
      store.appendEvent(boundaryRequest(segmentIndex = 0))
    }
    ops.failSyncDir = null

    // Next read reloads from disk and reflects the committed event accurately.
    val batch = store.readPendingEvents()
    assertEquals(1L, batch.lastAssignedEventSeq)
    assertEquals(1, batch.events.size)
    assertEquals(0, batch.events.single().segmentIndex)
  }
}
