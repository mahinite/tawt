package dev.tawt.tawt.background

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException
import java.math.BigInteger
import java.nio.charset.StandardCharsets

private class RecordingChannelReply : ChannelReply {
  var succeeded: Boolean = false
  var successValue: Any? = null

  var errored: Boolean = false
  var errorCode: String? = null
  var errorMessage: String? = null
  var errorDetails: Map<String, Any?>? = null

  var notImplementedCalled: Boolean = false

  override fun success(result: Any?) {
    succeeded = true
    successValue = result
  }

  override fun error(code: String, message: String, details: Map<String, Any?>?) {
    errored = true
    errorCode = code
    errorMessage = message
    errorDetails = details
  }

  override fun notImplemented() {
    notImplementedCalled = true
  }
}

class BackgroundEventsChannelHandlerTest {
  @get:Rule
  val tempFolder = TemporaryFolder()

  private fun newFixture(): Triple<File, FakeAtomicFileOps, Pair<BackgroundExecutionCoordinator, BackgroundEventsChannelDispatcher>> {
    val dir = File(tempFolder.root, JournalConstants.STORAGE_DIR_NAME)
    val ops = FakeAtomicFileOps()
    val io = AtomicJournalFileIO(dir, fileOps = ops)
    val store = NativeEventJournalStore(io)
    val coordinator = BackgroundExecutionCoordinator(store)
    val dispatcher = BackgroundEventsChannelDispatcher(coordinator)
    return Triple(dir, ops, coordinator to dispatcher)
  }

  private fun call(
    dispatcher: BackgroundEventsChannelDispatcher,
    method: String,
    arguments: Any? = null,
  ): RecordingChannelReply {
    val reply = RecordingChannelReply()
    dispatcher.dispatch(method, arguments, reply)
    return reply
  }

  @Test
  fun channelNameMatchesApprovedContract() {
    assertEquals("dev.tawt.tawt/background_events/v1", JournalConstants.CHANNEL_NAME)
  }

  @Test
  fun rejectsUnknownAndMutatingMethodsWithNotImplemented() {
    val (_, _, pair) = newFixture()
    val dispatcher = pair.second

    for (method in listOf("appendEvent", "registerPlanBounds", "installPlan", "cancelPlan", "deleteJournal")) {
      val reply = call(dispatcher, method)
      assertTrue("Expected notImplemented for $method", reply.notImplementedCalled)
      assertFalse(reply.succeeded)
      assertFalse(reply.errored)
    }
  }

  @Test
  fun validatesArgumentsStrictlyAcrossAllChannelMethods() {
    val (_, _, pair) = newFixture()
    val dispatcher = pair.second

    // No-arg methods accept null and empty map, reject anything else.
    for (method in listOf(
      BackgroundEventsChannelMethods.GET_PENDING_EVENTS,
      BackgroundEventsChannelMethods.HAS_PENDING_EVENTS,
      BackgroundEventsChannelMethods.GET_JOURNAL_STATUS,
    )) {
      assertTrue(call(dispatcher, method, null).succeeded)
      assertTrue(call(dispatcher, method, emptyMap<String, Any?>()).succeeded)

      val extraArg = call(dispatcher, method, mapOf("unexpected" to 1))
      assertTrue(extraArg.errored)
      assertEquals(JournalErrorCode.INVALID_ARGUMENT.code, extraArg.errorCode)

      val scalarArg = call(dispatcher, method, "bad")
      assertTrue(scalarArg.errored)
      assertEquals(JournalErrorCode.INVALID_ARGUMENT.code, scalarArg.errorCode)
    }

    // acknowledgeEvents rejects invalid shapes, keys, types, and negatives.
    val invalidAckArgs: List<Any?> = listOf(
      null,
      1,
      "1",
      emptyMap<String, Any?>(),
      mapOf("wrongKey" to 1),
      mapOf("throughEventSeq" to 1, "extra" to true),
      mapOf(123 to 1),
      mapOf("throughEventSeq" to 1.0),
      mapOf("throughEventSeq" to true),
      mapOf("throughEventSeq" to "1"),
      mapOf("throughEventSeq" to null),
      mapOf("throughEventSeq" to BigInteger.ONE),
      mapOf("throughEventSeq" to -1),
      mapOf("throughEventSeq" to -1L),
    )
    for (bad in invalidAckArgs) {
      val reply = call(dispatcher, BackgroundEventsChannelMethods.ACKNOWLEDGE_EVENTS, bad)
      assertTrue("Expected error for ack arg=$bad", reply.errored)
      assertEquals(JournalErrorCode.INVALID_ARGUMENT.code, reply.errorCode)
    }
  }

  @Test
  @Suppress("UNCHECKED_CAST")
  fun servesPendingEventsStatusAndCumulativeAckWithStaleIdempotency() {
    val (_, ops, pair) = newFixture()
    val (coordinator, dispatcher) = pair

    val initialStatus = call(dispatcher, BackgroundEventsChannelMethods.GET_JOURNAL_STATUS)
    assertTrue(initialStatus.succeeded)
    val statusMap = initialStatus.successValue as Map<String, Any?>
    assertEquals(1, statusMap["schemaVersion"])
    assertEquals("healthy", statusMap["health"])
    assertEquals(0, statusMap["pendingCount"])
    assertEquals(0L, statusMap["lastAssignedEventSeq"])
    assertEquals(0L, statusMap["lastAckedEventSeq"])
    assertEquals(-1L, statusMap["acceptedPlanGeneration"])
    assertNull(statusMap["errorCode"])
    assertNull(statusMap["errorMessage"])

    assertEquals(false, call(dispatcher, BackgroundEventsChannelMethods.HAS_PENDING_EVENTS).successValue)

    coordinator.registerPlanBounds("plan-A", 5L, finalSegmentIndex = 1)
    coordinator.appendEvent(
      EventAppendRequest(
        eventId = "plan-A:5:0:boundaryReached",
        type = NativeEventType.BOUNDARY_REACHED,
        planId = "plan-A",
        planGeneration = 5L,
        segmentId = "plan-A:0",
        segmentIndex = 0,
        expectedMode = NativeTimerMode.POMODORO,
        expectedCycleCount = 0,
        scheduledAtMs = 1_000L,
        occurredAtMs = 1_015L,
      ),
    )
    coordinator.appendEvent(
      EventAppendRequest(
        eventId = "reboot-1",
        type = NativeEventType.INTERRUPTED_BY_REBOOT,
        occurredAtMs = 2_000L,
      ),
    )

    assertEquals(true, call(dispatcher, BackgroundEventsChannelMethods.HAS_PENDING_EVENTS).successValue)

    val batchReply = call(dispatcher, BackgroundEventsChannelMethods.GET_PENDING_EVENTS)
    assertTrue(batchReply.succeeded)
    val batch = batchReply.successValue as Map<String, Any?>
    assertEquals(1, batch["schemaVersion"])
    assertEquals(2L, batch["lastAssignedEventSeq"])
    assertEquals(0L, batch["lastAckedEventSeq"])
    assertEquals("healthy", batch["health"])

    val events = batch["events"] as List<Map<String, Any?>>
    assertEquals(2, events.size)
    assertEquals(1L, events[0]["eventSeq"])
    assertEquals("boundaryReached", events[0]["type"])
    assertEquals("pomodoro", events[0]["expectedMode"])
    assertEquals(2L, events[1]["eventSeq"])
    assertEquals("interruptedByReboot", events[1]["type"])
    assertNull(events[1]["planId"])

    // Out-of-range ack rejected with INVALID_ACK_SEQUENCE.
    val tooHigh = call(
      dispatcher,
      BackgroundEventsChannelMethods.ACKNOWLEDGE_EVENTS,
      mapOf("throughEventSeq" to 3),
    )
    assertTrue(tooHigh.errored)
    assertEquals(JournalErrorCode.INVALID_ACK_SEQUENCE.code, tooHigh.errorCode)

    // Int ack succeeds.
    val ack1 = call(
      dispatcher,
      BackgroundEventsChannelMethods.ACKNOWLEDGE_EVENTS,
      mapOf("throughEventSeq" to 1),
    )
    assertTrue(ack1.succeeded)
    val ack1Map = ack1.successValue as Map<String, Any?>
    assertEquals(1L, ack1Map["ackedThroughEventSeq"])
    assertEquals(1, ack1Map["removedCount"])
    assertEquals(1, ack1Map["remainingCount"])
    assertEquals("healthy", ack1Map["health"])

    // Stale ack is idempotent with zero disk writes.
    val writesBefore = ops.writeTempCalls
    val stale = call(
      dispatcher,
      BackgroundEventsChannelMethods.ACKNOWLEDGE_EVENTS,
      mapOf("throughEventSeq" to 1L),
    )
    assertTrue(stale.succeeded)
    val staleMap = stale.successValue as Map<String, Any?>
    assertEquals(1L, staleMap["ackedThroughEventSeq"])
    assertEquals(0, staleMap["removedCount"])
    assertEquals(1, staleMap["remainingCount"])
    assertEquals(writesBefore, ops.writeTempCalls)
  }

  @Test
  @Suppress("UNCHECKED_CAST")
  fun mapsCorruptFullAndIoErrorStatesConsistentlyWithoutLeakingExceptions() {
    // 1. CORRUPT journal
    val corruptDir = File(tempFolder.root, "corrupt_channel")
    corruptDir.mkdirs()
    val corruptFile = File(corruptDir, JournalConstants.JOURNAL_FILE_NAME)
    corruptFile.writeText("{corrupt", StandardCharsets.UTF_8)
    val corruptDispatcher = BackgroundEventsChannelDispatcher(
      BackgroundExecutionCoordinator(
        NativeEventJournalStore(AtomicJournalFileIO(corruptDir, fileOps = FakeAtomicFileOps())),
      ),
    )

    val corruptStatus = call(corruptDispatcher, BackgroundEventsChannelMethods.GET_JOURNAL_STATUS)
    assertTrue(corruptStatus.succeeded)
    val cMap = corruptStatus.successValue as Map<String, Any?>
    assertEquals("corrupt", cMap["health"])
    assertEquals("JOURNAL_CORRUPT", cMap["errorCode"])
    assertNull(cMap["lastAssignedEventSeq"])
    assertNull(cMap["acceptedPlanGeneration"])

    val corruptRead = call(corruptDispatcher, BackgroundEventsChannelMethods.GET_PENDING_EVENTS)
    assertTrue(corruptRead.errored)
    assertEquals(JournalErrorCode.JOURNAL_CORRUPT.code, corruptRead.errorCode)
    assertEquals("corrupt", corruptRead.errorDetails?.get("health"))

    // 2. FULL journal permits read + ack recovery
    val (_, _, pair) = newFixture()
    val (coordinator, dispatcher) = pair
    for (i in 1..JournalConstants.MAX_PENDING_EVENTS) {
      coordinator.appendEvent(
        EventAppendRequest(
          eventId = "full-$i",
          type = NativeEventType.INTERRUPTED_BY_REBOOT,
          occurredAtMs = i.toLong(),
        ),
      )
    }
    val fullStatus = call(dispatcher, BackgroundEventsChannelMethods.GET_JOURNAL_STATUS)
      .successValue as Map<String, Any?>
    assertEquals("full", fullStatus["health"])
    assertEquals(512, fullStatus["pendingCount"])

    val ackFull = call(
      dispatcher,
      BackgroundEventsChannelMethods.ACKNOWLEDGE_EVENTS,
      mapOf("throughEventSeq" to 5),
    )
    assertTrue(ackFull.succeeded)
    assertEquals("healthy", (ackFull.successValue as Map<String, Any?>)["health"])

    // 3. Unexpected RuntimeException is sanitized to JOURNAL_IO_ERROR.
    val ioDir = File(tempFolder.root, "boom_channel")
    ioDir.mkdirs()
    File(ioDir, JournalConstants.JOURNAL_FILE_NAME).writeText("{}", StandardCharsets.UTF_8)
    val throwingOps = object : AtomicFileOps by FakeAtomicFileOps() {
      override fun readBytesBounded(file: File, maxBytes: Int): ByteArray? {
        throw IllegalStateException("internal-secret-stack-detail")
      }
    }
    val boomDispatcher = BackgroundEventsChannelDispatcher(
      BackgroundExecutionCoordinator(
        NativeEventJournalStore(AtomicJournalFileIO(ioDir, fileOps = throwingOps)),
      ),
    )
    val boomReply = call(boomDispatcher, BackgroundEventsChannelMethods.GET_PENDING_EVENTS)
    assertTrue(boomReply.errored)
    assertEquals(JournalErrorCode.JOURNAL_IO_ERROR.code, boomReply.errorCode)
    assertNotNull(boomReply.errorMessage)
    assertFalse(boomReply.errorMessage!!.contains("internal-secret-stack-detail"))

    // 4. Genuine IOException maps to JOURNAL_IO_ERROR cleanly.
    val eioOps = FakeAtomicFileOps().apply { failRead = IOException("Disk unavailable") }
    val eioDir = File(tempFolder.root, "eio_channel")
    eioDir.mkdirs()
    File(eioDir, JournalConstants.JOURNAL_FILE_NAME).writeText("{}", StandardCharsets.UTF_8)
    val eioDispatcher = BackgroundEventsChannelDispatcher(
      BackgroundExecutionCoordinator(
        NativeEventJournalStore(AtomicJournalFileIO(eioDir, fileOps = eioOps)),
      ),
    )
    val eioReply = call(eioDispatcher, BackgroundEventsChannelMethods.GET_PENDING_EVENTS)
    assertTrue(eioReply.errored)
    assertEquals(JournalErrorCode.JOURNAL_IO_ERROR.code, eioReply.errorCode)
  }
}
