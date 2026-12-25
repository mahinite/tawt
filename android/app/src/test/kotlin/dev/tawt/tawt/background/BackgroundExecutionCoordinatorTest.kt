package dev.tawt.tawt.background

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException
import java.nio.charset.StandardCharsets
import java.util.concurrent.Callable
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

class BackgroundExecutionCoordinatorTest {
  @get:Rule
  val tempFolder = TemporaryFolder()

  private fun newFixture(): Triple<File, FakeAtomicFileOps, BackgroundExecutionCoordinator> {
    val dir = File(tempFolder.root, JournalConstants.STORAGE_DIR_NAME)
    val ops = FakeAtomicFileOps()
    val io = AtomicJournalFileIO(dir, fileOps = ops)
    val store = NativeEventJournalStore(io)
    val coordinator = BackgroundExecutionCoordinator(store)
    return Triple(dir, ops, coordinator)
  }

  private fun interruptionRequest(
    eventId: String,
    occurredAtMs: Long = 1_767_270_000_000L,
  ): EventAppendRequest = EventAppendRequest(
    eventId = eventId,
    type = NativeEventType.INTERRUPTED_BY_REBOOT,
    occurredAtMs = occurredAtMs,
  )

  private fun assertJournalError(expected: JournalErrorCode, block: () -> Unit) {
    try {
      block()
      fail("Expected NativeJournalException($expected), but nothing was thrown")
    } catch (e: NativeJournalException) {
      assertEquals("Unexpected error code: ${e.message}", expected, e.errorCode)
    }
  }

  @Test
  fun serializesConcurrentAppendsReadsAndAcksWithContiguousSequences() {
    val (_, _, coordinator) = newFixture()
    val pool = Executors.newFixedThreadPool(6)
    val totalEvents = 60
    val appendedSeqs = java.util.concurrent.ConcurrentHashMap.newKeySet<Long>()
    val ackedCount = AtomicInteger(0)

    try {
      val appendFutures = (1..totalEvents).map { i ->
        pool.submit {
          val rec = coordinator.appendEvent(
            interruptionRequest(eventId = "concurrent-$i", occurredAtMs = i.toLong()),
          )
          appendedSeqs.add(rec.eventSeq)
          // Interleave concurrent reads and progressive acks.
          val batch = coordinator.readPendingEvents()
          assertEquals(
            (batch.lastAssignedEventSeq - batch.lastAckedEventSeq).toInt(),
            batch.events.size,
          )
          if (i % 10 == 0) {
            val targetAck = batch.lastAssignedEventSeq
            if (targetAck > 0L) {
              coordinator.acknowledgeThrough(targetAck)
              ackedCount.incrementAndGet()
            }
          }
        }
      }
      appendFutures.forEach { it.get(10, TimeUnit.SECONDS) }
    } finally {
      pool.shutdownNow()
    }

    assertEquals(totalEvents, appendedSeqs.size)
    assertEquals((1L..totalEvents.toLong()).toSet(), appendedSeqs)
    assertTrue(ackedCount.get() > 0)

    val finalBatch = coordinator.readPendingEvents()
    assertEquals(totalEvents.toLong(), finalBatch.lastAssignedEventSeq)
    // Verify exact contiguity on remaining unacknowledged entries.
    finalBatch.events.forEachIndexed { idx, record ->
      assertEquals(finalBatch.lastAckedEventSeq + 1L + idx.toLong(), record.eventSeq)
    }
    coordinator.acknowledgeThrough(finalBatch.lastAssignedEventSeq)
    assertFalse(coordinator.hasPendingEvents())
  }

  @Test
  fun clearJournalBarrierBlocksConcurrentAppendsUntilPlanOperationCompletes() {
    val (_, _, coordinator) = newFixture()
    val barrierEntered = CountDownLatch(1)
    val releaseBarrier = CountDownLatch(1)
    val appendFinishedWhileBarrierHeld = AtomicBoolean(false)
    val pool = Executors.newFixedThreadPool(2)

    try {
      val barrierFuture = pool.submit {
        coordinator.runWithClearJournalBarrier {
          assertTrue(coordinator.isHeldByCurrentThread())
          barrierEntered.countDown()
          assertTrue(releaseBarrier.await(5, TimeUnit.SECONDS))
          // Reentrant registration inside the same barrier must succeed without deadlock.
          coordinator.registerPlanBounds("plan-gen-1", 1L, finalSegmentIndex = 2)
        }
      }

      assertTrue(barrierEntered.await(5, TimeUnit.SECONDS))

      val appendFuture = pool.submit(Callable<NativeEventRecord> {
        val rec = coordinator.appendEvent(
          EventAppendRequest(
            eventId = "plan-gen-1:1:0:boundaryReached",
            type = NativeEventType.BOUNDARY_REACHED,
            planId = "plan-gen-1",
            planGeneration = 1L,
            segmentId = "plan-gen-1:0",
            segmentIndex = 0,
            expectedMode = NativeTimerMode.POMODORO,
            expectedCycleCount = 0,
            scheduledAtMs = 1_000L,
            occurredAtMs = 1_010L,
          ),
        )
        if (releaseBarrier.count > 0L) {
          appendFinishedWhileBarrierHeld.set(true)
        }
        rec
      })

      // Give append thread time to contend on the fair ReentrantLock.
      Thread.sleep(150L)
      assertFalse(appendFuture.isDone)

      releaseBarrier.countDown()
      barrierFuture.get(5, TimeUnit.SECONDS)

      val appended = appendFuture.get(5, TimeUnit.SECONDS)
      assertFalse(appendFinishedWhileBarrierHeld.get())
      assertEquals(1L, appended.eventSeq)
      assertEquals(1L, coordinator.getJournalStatus().acceptedPlanGeneration)
    } finally {
      pool.shutdownNow()
    }
  }

  @Test
  fun barrierBlocksPendingFullCorruptAndIoErrorStates() {
    // 1. Pending event blocks barrier and registerPlanBounds.
    val (dir, ops, coordinator) = newFixture()
    coordinator.appendEvent(interruptionRequest("pending-1"))

    var ran = false
    assertJournalError(JournalErrorCode.PLAN_BLOCKED_BY_PENDING_EVENTS) {
      coordinator.runWithClearJournalBarrier { ran = true }
    }
    assertFalse(ran)
    assertJournalError(JournalErrorCode.PLAN_BLOCKED_BY_PENDING_EVENTS) {
      coordinator.registerPlanBounds("plan-A", 1L, finalSegmentIndex = 0)
    }

    // 2. Failed ack keeps pending event recoverable and keeps barrier blocked.
    ops.failWriteTemp = IOException("Simulated ENOSPC")
    assertJournalError(JournalErrorCode.JOURNAL_IO_ERROR) {
      coordinator.acknowledgeThrough(1L)
    }
    ops.failWriteTemp = null

    assertTrue(coordinator.hasPendingEvents())
    assertJournalError(JournalErrorCode.PLAN_BLOCKED_BY_PENDING_EVENTS) {
      coordinator.runWithClearJournalBarrier { ran = true }
    }
    assertFalse(ran)

    // 3. Successful ack clears barrier and allows plan registration.
    coordinator.acknowledgeThrough(1L)
    val state = coordinator.registerPlanBounds("plan-A", 1L, finalSegmentIndex = 0)
    assertEquals(1L, state.planGeneration)

    // 4. FULL journal blocks barrier with JOURNAL_FULL.
    for (i in 1..JournalConstants.MAX_PENDING_EVENTS) {
      coordinator.appendEvent(interruptionRequest("full-$i", occurredAtMs = i.toLong()))
    }
    assertEquals(JournalHealth.FULL, coordinator.getJournalStatus().health)
    assertJournalError(JournalErrorCode.JOURNAL_FULL) {
      coordinator.runWithClearJournalBarrier { ran = true }
    }
    assertFalse(ran)

    // 5. CORRUPT journal fails closed and preserves bytes untouched.
    val corruptDir = File(tempFolder.root, "corrupt_bg")
    corruptDir.mkdirs()
    val corruptFile = File(corruptDir, JournalConstants.JOURNAL_FILE_NAME)
    val badBytes = "{not-valid-json".toByteArray(StandardCharsets.UTF_8)
    corruptFile.writeBytes(badBytes)
    val corruptCoordinator = BackgroundExecutionCoordinator(
      NativeEventJournalStore(AtomicJournalFileIO(corruptDir, fileOps = FakeAtomicFileOps())),
    )
    assertJournalError(JournalErrorCode.JOURNAL_CORRUPT) {
      corruptCoordinator.runWithClearJournalBarrier { ran = true }
    }
    assertFalse(ran)
    assertEquals("{not-valid-json", corruptFile.readText(StandardCharsets.UTF_8))

    // 6. IO_ERROR fails closed on load/read failure.
    val ioDir = File(tempFolder.root, "io_bg")
    ioDir.mkdirs()
    File(ioDir, JournalConstants.JOURNAL_FILE_NAME).writeText("{}", StandardCharsets.UTF_8)
    val ioOps = FakeAtomicFileOps().apply { failRead = IOException("Simulated EIO") }
    val ioCoordinator = BackgroundExecutionCoordinator(
      NativeEventJournalStore(AtomicJournalFileIO(ioDir, fileOps = ioOps)),
    )
    assertEquals(JournalHealth.IO_ERROR, ioCoordinator.load().health)
    assertJournalError(JournalErrorCode.JOURNAL_IO_ERROR) {
      ioCoordinator.runWithClearJournalBarrier { ran = true }
    }
    assertFalse(ran)

    // Sanity check dir exists from fixture.
    assertTrue(dir.exists())
  }
}
