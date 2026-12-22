package dev.tawt.tawt.background

import android.content.Context
import android.os.Looper
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.nio.charset.StandardCharsets
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/**
 * Android instrumentation tests for Stage B (B1–B3) exercising real
 * `noBackupFilesDir` storage, POSIX `Os.rename` / `fd.sync()` / directory
 * `fsync`, coordinator recreation (process-restart simulation), corrupt-file
 * preservation, concurrency, capacity limits, and off-main-thread
 * [BackgroundEventsChannelHandler] callbacks.
 *
 * Uses isolated subdirectories under `context.noBackupFilesDir` (and backs up /
 * restores the default journal file if present) so existing app data is never
 * permanently modified.
 */
@RunWith(AndroidJUnit4::class)
class NativeEventJournalInstrumentationTest {
  private lateinit var context: Context
  private lateinit var testDir: File

  @Before
  fun setUp() {
    context = InstrumentationRegistry.getInstrumentation().targetContext
    testDir = File(context.noBackupFilesDir, "tawt_bg_android_test_${UUID.randomUUID()}")
  }

  @After
  fun tearDown() {
    testDir.deleteRecursively()
  }

  private fun newCoordinator(dir: File = testDir): BackgroundExecutionCoordinator {
    val fileIO = AtomicJournalFileIO(
      directory = dir,
      fileName = JournalConstants.JOURNAL_FILE_NAME,
      fileOps = AndroidAtomicFileOps(),
    )
    return BackgroundExecutionCoordinator(NativeEventJournalStore(fileIO))
  }

  private fun boundaryRequest(
    planId: String = "inst-plan",
    planGeneration: Long = 1L,
    segmentIndex: Int,
    scheduledAtMs: Long = 1_767_268_800_000L + segmentIndex * 60_000L,
  ): EventAppendRequest = EventAppendRequest(
    eventId = "$planId:$planGeneration:$segmentIndex:boundaryReached",
    type = NativeEventType.BOUNDARY_REACHED,
    planId = planId,
    planGeneration = planGeneration,
    segmentId = "$planId:$segmentIndex",
    segmentIndex = segmentIndex,
    expectedMode = NativeTimerMode.POMODORO,
    expectedCycleCount = segmentIndex,
    scheduledAtMs = scheduledAtMs,
    occurredAtMs = scheduledAtMs + 25L,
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
  fun forAndroidUsesNoBackupFilesDirAndReplacesAtomicallyViaPosixOsRename() {
    val io = AtomicJournalFileIO.forAndroid(context)
    val expectedDir = File(context.noBackupFilesDir, JournalConstants.STORAGE_DIR_NAME)
    val expectedFile = File(expectedDir, JournalConstants.JOURNAL_FILE_NAME)

    assertEquals(expectedDir.absolutePath, io.directory.absolutePath)
    assertEquals(expectedFile.absolutePath, io.targetFile.absolutePath)

    // Back up any pre-existing app journal so this test leaves device state intact.
    val existedBefore = expectedFile.exists()
    val originalBytes = if (existedBefore) expectedFile.readBytes() else null
    val dirExistedBefore = expectedDir.exists()

    try {
      val v1 = StrictJsonCodec.encodeSnapshotBytes(JournalSnapshot.empty())
      io.writeAtomic(v1)
      assertTrue(expectedFile.exists())
      assertArrayEquals(v1, io.readBytes())
      assertTrue(io.listOrphanedTempFiles().isEmpty())

      val v2 = StrictJsonCodec.encodeSnapshotBytes(
        JournalSnapshot(
          lastAssignedEventSeq = 1L,
          lastAckedEventSeq = 0L,
          events = listOf(
            NativeEventRecord(
              eventSeq = 1L,
              eventId = "inst-atomic-1",
              type = NativeEventType.INTERRUPTED_BY_REBOOT,
              occurredAtMs = 1_000L,
            ),
          ),
        ),
      )
      io.writeAtomic(v2)
      assertArrayEquals(v2, io.readBytes())
      assertTrue(io.listOrphanedTempFiles().isEmpty())
    } finally {
      if (existedBefore && originalBytes != null) {
        expectedFile.writeBytes(originalBytes)
      } else {
        expectedFile.delete()
        if (!dirExistedBefore) {
          expectedDir.delete()
        }
      }
    }
  }

  @Test
  fun persistsEventsAckAndAcceptedPlanStateAcrossCoordinatorRecreation() {
    val first = newCoordinator()
    assertEquals(JournalHealth.HEALTHY, first.load().health)
    assertFalse(first.hasPendingEvents())

    first.registerPlanBounds("inst-plan", 10L, finalSegmentIndex = 1)
    val e0 = first.appendEvent(boundaryRequest(planGeneration = 10L, segmentIndex = 0))
    val e1 = first.appendEvent(boundaryRequest(planGeneration = 10L, segmentIndex = 1))
    assertEquals(1L, e0.eventSeq)
    assertEquals(2L, e1.eventSeq)

    val ack = first.acknowledgeThrough(2L)
    assertEquals(2, ack.removedCount)
    assertEquals(0, ack.remainingCount)

    // Recreate entire IO -> Store -> Coordinator stack to simulate process restart.
    val restarted = newCoordinator()
    val status = restarted.load()
    assertEquals(JournalHealth.HEALTHY, status.health)
    assertEquals(2L, status.lastAssignedEventSeq)
    assertEquals(2L, status.lastAckedEventSeq)
    assertEquals(10L, status.acceptedPlanGeneration)
    assertEquals(0, status.pendingCount)

    // Post-ack duplicate remains permanently rejected after recreation.
    assertJournalError(JournalErrorCode.DUPLICATE_EVENT) {
      restarted.appendEvent(boundaryRequest(planGeneration = 10L, segmentIndex = 1))
    }

    // Accept final exhaustion, ack, and recreate again.
    val exhausted = restarted.appendEvent(
      EventAppendRequest(
        eventId = "inst-plan:10:1:planExhausted",
        type = NativeEventType.PLAN_EXHAUSTED,
        planId = "inst-plan",
        planGeneration = 10L,
        segmentId = "inst-plan:1",
        segmentIndex = 1,
        expectedMode = NativeTimerMode.SHORT_BREAK,
        expectedCycleCount = 1,
        scheduledAtMs = 1_767_268_920_000L,
        occurredAtMs = 1_767_268_920_025L,
      ),
    )
    assertEquals(3L, exhausted.eventSeq)
    restarted.acknowledgeThrough(3L)

    val afterExhaustRestart = newCoordinator()
    assertJournalError(JournalErrorCode.PLAN_ALREADY_EXHAUSTED) {
      afterExhaustRestart.appendEvent(boundaryRequest(planGeneration = 10L, segmentIndex = 2))
    }
    assertJournalError(JournalErrorCode.DUPLICATE_EVENT) {
      afterExhaustRestart.appendEvent(
        EventAppendRequest(
          eventId = "inst-plan:10:1:planExhausted",
          type = NativeEventType.PLAN_EXHAUSTED,
          planId = "inst-plan",
          planGeneration = 10L,
          segmentId = "inst-plan:1",
          segmentIndex = 1,
          expectedMode = NativeTimerMode.SHORT_BREAK,
          expectedCycleCount = 1,
          scheduledAtMs = 1_767_268_920_000L,
          occurredAtMs = 1_767_268_920_025L,
        ),
      )
    }
    assertEquals(3L, afterExhaustRestart.getJournalStatus().lastAssignedEventSeq)
  }

  @Test
  fun ignoresOrphanedTempFilesAndPreservesCorruptJournalBytesOnDevice() {
    testDir.mkdirs()
    val orphan = File(testDir, "${JournalConstants.JOURNAL_FILE_NAME}.tmp.7.deadbeef")
    orphan.writeText("""{"should":"never-load"}""", StandardCharsets.UTF_8)

    val emptyCoordinator = newCoordinator()
    val emptyStatus = emptyCoordinator.load()
    assertEquals(JournalHealth.HEALTHY, emptyStatus.health)
    assertEquals(0, emptyStatus.pendingCount)

    // Write corrupt gapped journal directly on device storage.
    val target = File(testDir, JournalConstants.JOURNAL_FILE_NAME)
    val corruptJson =
      """{"schemaVersion":1,"lastAssignedEventSeq":5,"lastAckedEventSeq":2,"acceptedPlanState":{"planId":null,"planGeneration":-1,"finalSegmentIndex":null,"lastAcceptedBoundarySegmentIndex":-1,"planExhaustedAccepted":false,"lastAcceptedTransitionSegmentIndex":-1},"recentAcceptedInterruptionIds":[],"events":[{"schemaVersion":1,"eventSeq":3,"eventId":"e3","type":"interruptedByReboot","planId":null,"planGeneration":null,"segmentId":null,"segmentIndex":null,"expectedMode":null,"expectedCycleCount":null,"scheduledAtMs":null,"occurredAtMs":100},{"schemaVersion":1,"eventSeq":5,"eventId":"e5","type":"interruptedByReboot","planId":null,"planGeneration":null,"segmentId":null,"segmentIndex":null,"expectedMode":null,"expectedCycleCount":null,"scheduledAtMs":null,"occurredAtMs":200}]}"""
    val originalBytes = corruptJson.toByteArray(StandardCharsets.UTF_8)
    target.writeBytes(originalBytes)

    val corruptCoordinator = newCoordinator()
    val corruptStatus = corruptCoordinator.load()
    assertEquals(JournalHealth.CORRUPT, corruptStatus.health)
    assertEquals(JournalErrorCode.JOURNAL_CORRUPT, corruptStatus.errorCode)
    assertEquals(originalBytes.size.toLong(), corruptStatus.fileSizeBytes)

    assertJournalError(JournalErrorCode.JOURNAL_CORRUPT) { corruptCoordinator.readPendingEvents() }
    assertJournalError(JournalErrorCode.JOURNAL_CORRUPT) { corruptCoordinator.acknowledgeThrough(3L) }
    assertJournalError(JournalErrorCode.JOURNAL_CORRUPT) {
      corruptCoordinator.appendEvent(
        EventAppendRequest(
          eventId = "e6",
          type = NativeEventType.INTERRUPTED_BY_REBOOT,
          occurredAtMs = 300L,
        ),
      )
    }
    assertJournalError(JournalErrorCode.JOURNAL_CORRUPT) {
      corruptCoordinator.runWithClearJournalBarrier { }
    }
    assertArrayEquals(originalBytes, target.readBytes())
  }

  @Test
  fun channelHandlerRepliesOnMainThreadValidatesArgsAndHandlesLifecycle() {
    val coordinator = newCoordinator()
    coordinator.appendEvent(
      EventAppendRequest(
        eventId = "chan-1",
        type = NativeEventType.INTERRUPTED_BY_REBOOT,
        occurredAtMs = 5_000L,
      ),
    )
    val handler = BackgroundEventsChannelHandler(coordinator)
    val instrumentation = InstrumentationRegistry.getInstrumentation()

    try {
      // 1. getPendingEvents returns valid payload on main thread.
      val batchLatch = CountDownLatch(1)
      val batchValue = AtomicReference<Any?>()
      val batchOnMain = AtomicBoolean(false)

      instrumentation.runOnMainSync {
        handler.onMethodCall(
          MethodCall(BackgroundEventsChannelMethods.GET_PENDING_EVENTS, null),
          object : MethodChannel.Result {
            override fun success(result: Any?) {
              batchOnMain.set(Looper.myLooper() == Looper.getMainLooper())
              batchValue.set(result)
              batchLatch.countDown()
            }

            override fun error(code: String, message: String?, details: Any?) {
              batchLatch.countDown()
            }

            override fun notImplemented() {
              batchLatch.countDown()
            }
          },
        )
      }

      assertTrue("Timed out waiting for getPendingEvents", batchLatch.await(5, TimeUnit.SECONDS))
      assertTrue("Result must arrive on main Looper", batchOnMain.get())
      @Suppress("UNCHECKED_CAST")
      val batch = batchValue.get() as? Map<String, Any?>
      assertNotNull(batch)
      assertEquals(1L, batch!!["lastAssignedEventSeq"])
      assertEquals("healthy", batch["health"])

      // 2. Invalid acknowledgeEvents argument returns INVALID_ARGUMENT on main thread.
      val errLatch = CountDownLatch(1)
      val errCode = AtomicReference<String?>()
      val errOnMain = AtomicBoolean(false)

      instrumentation.runOnMainSync {
        handler.onMethodCall(
          MethodCall(
            BackgroundEventsChannelMethods.ACKNOWLEDGE_EVENTS,
            mapOf("throughEventSeq" to -1),
          ),
          object : MethodChannel.Result {
            override fun success(result: Any?) {
              errLatch.countDown()
            }

            override fun error(code: String, message: String?, details: Any?) {
              errOnMain.set(Looper.myLooper() == Looper.getMainLooper())
              errCode.set(code)
              errLatch.countDown()
            }

            override fun notImplemented() {
              errLatch.countDown()
            }
          },
        )
      }

      assertTrue("Timed out waiting for error reply", errLatch.await(5, TimeUnit.SECONDS))
      assertTrue("Error result must arrive on main Looper", errOnMain.get())
      assertEquals(JournalErrorCode.INVALID_ARGUMENT.code, errCode.get())

      // 3. Unknown mutating method invokes notImplemented.
      val notImplLatch = CountDownLatch(1)
      val notImplCalled = AtomicBoolean(false)

      instrumentation.runOnMainSync {
        handler.onMethodCall(
          MethodCall("appendEvent", null),
          object : MethodChannel.Result {
            override fun success(result: Any?) {
              notImplLatch.countDown()
            }

            override fun error(code: String, message: String?, details: Any?) {
              notImplLatch.countDown()
            }

            override fun notImplemented() {
              notImplCalled.set(true)
              notImplLatch.countDown()
            }
          },
        )
      }

      assertTrue("Timed out waiting for notImplemented", notImplLatch.await(5, TimeUnit.SECONDS))
      assertTrue(notImplCalled.get())

      // 4. Valid acknowledgeEvents drains the pending event and returns healthy status.
      val ackLatch = CountDownLatch(1)
      val ackResult = AtomicReference<Map<String, Any?>?>()

      instrumentation.runOnMainSync {
        handler.onMethodCall(
          MethodCall(
            BackgroundEventsChannelMethods.ACKNOWLEDGE_EVENTS,
            mapOf("throughEventSeq" to 1),
          ),
          object : MethodChannel.Result {
            @Suppress("UNCHECKED_CAST")
            override fun success(result: Any?) {
              ackResult.set(result as? Map<String, Any?>)
              ackLatch.countDown()
            }

            override fun error(code: String, message: String?, details: Any?) {
              ackLatch.countDown()
            }

            override fun notImplemented() {
              ackLatch.countDown()
            }
          },
        )
      }

      assertTrue("Timed out waiting for acknowledgeEvents", ackLatch.await(5, TimeUnit.SECONDS))
      assertNotNull(ackResult.get())
      assertEquals(1, ackResult.get()!!["removedCount"])
      assertEquals(0, ackResult.get()!!["remainingCount"])
      assertNull(coordinator.getJournalStatus().errorCode)
    } finally {
      handler.dispose()
    }
  }

  @Test
  fun handlesConcurrentOpsAndCapacityRecoveryOnRealFilesystem() {
    val coordinator = newCoordinator()
    val pool = Executors.newFixedThreadPool(4)
    val total = 40
    val seqs = ConcurrentHashMap.newKeySet<Long>()

    try {
      val futures = (1..total).map { i ->
        pool.submit {
          val rec = coordinator.appendEvent(
            EventAppendRequest(
              eventId = "dev-concurrent-$i",
              type = NativeEventType.INTERRUPTED_BY_REBOOT,
              occurredAtMs = i.toLong(),
            ),
          )
          seqs.add(rec.eventSeq)
          val batch = coordinator.readPendingEvents()
          assertEquals(
            (batch.lastAssignedEventSeq - batch.lastAckedEventSeq).toInt(),
            batch.events.size,
          )
        }
      }
      futures.forEach { it.get(15, TimeUnit.SECONDS) }
    } finally {
      pool.shutdownNow()
    }

    assertEquals((1L..total.toLong()).toSet(), seqs)
    assertJournalError(JournalErrorCode.PLAN_BLOCKED_BY_PENDING_EVENTS) {
      coordinator.runWithClearJournalBarrier { }
    }

    coordinator.acknowledgeThrough(total.toLong())
    assertFalse(coordinator.hasPendingEvents())

    // Fill to MAX_PENDING_EVENTS (512) on real storage, verify FULL, then drain via ack.
    for (i in 1..JournalConstants.MAX_PENDING_EVENTS) {
      coordinator.appendEvent(
        EventAppendRequest(
          eventId = "dev-cap-$i",
          type = NativeEventType.INTERRUPTED_BY_REBOOT,
          occurredAtMs = (total + i).toLong(),
        ),
      )
    }
    assertEquals(JournalHealth.FULL, coordinator.getJournalStatus().health)
    assertJournalError(JournalErrorCode.JOURNAL_FULL) {
      coordinator.appendEvent(
        EventAppendRequest(
          eventId = "dev-cap-overflow",
          type = NativeEventType.INTERRUPTED_BY_REBOOT,
          occurredAtMs = 9999L,
        ),
      )
    }

    val ack = coordinator.acknowledgeThrough((total + 10).toLong())
    assertEquals(10, ack.removedCount)
    assertEquals(JournalHealth.HEALTHY, ack.health)

    val io = AtomicJournalFileIO(testDir, fileOps = AndroidAtomicFileOps())
    assertTrue(io.listOrphanedTempFiles().isEmpty())
  }
}
