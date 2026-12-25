package dev.tawt.tawt.background

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

private class RecordingControlReply : ChannelReply {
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

private class FakeLegacyNotificationCleaner(
  private val resultFactory: () -> LegacyNotificationCleanupResult = {
    LegacyNotificationCleanupResult(
      notificationId = BackgroundControlConstants.LEGACY_NOTIFICATION_ID,
      displayedNotificationCancelled = true,
      scheduledAlarmFound = true,
      scheduledAlarmCancelled = true,
      errors = emptyList(),
    )
  },
) : LegacyNotificationCleaner {
  var cancelCalls: Int = 0

  override fun cancelLegacyNotification1001(): LegacyNotificationCleanupResult {
    cancelCalls++
    return resultFactory()
  }
}

class LegacyNotificationChannelHandlerTest {
  private fun call(
    dispatcher: LegacyNotificationChannelDispatcher,
    method: String,
    arguments: Any? = null,
  ): RecordingControlReply {
    val reply = RecordingControlReply()
    dispatcher.dispatch(method, arguments, reply)
    return reply
  }

  @Test
  fun channelNameMatchesApprovedControlContract() {
    assertEquals("dev.tawt.tawt/background_control/v1", BackgroundControlConstants.CHANNEL_NAME)
  }

  @Test
  @Suppress("UNCHECKED_CAST")
  fun cancelLegacyNotification1001SucceedsWithNullOrEmptyMapArguments() {
    val cleaner = FakeLegacyNotificationCleaner()
    val dispatcher = LegacyNotificationChannelDispatcher(cleaner)

    val replyNull = call(
      dispatcher,
      BackgroundControlConstants.METHOD_CANCEL_LEGACY_NOTIFICATION_1001,
      null,
    )
    assertTrue(replyNull.succeeded)
    assertFalse(replyNull.errored)
    assertFalse(replyNull.notImplementedCalled)
    val payload = replyNull.successValue as Map<String, Any?>
    assertEquals(1001, payload["notificationId"])
    assertEquals(true, payload["displayedNotificationCancelled"])
    assertEquals(true, payload["scheduledAlarmFound"])
    assertEquals(true, payload["scheduledAlarmCancelled"])
    assertEquals(true, payload["ok"])
    assertEquals(emptyList<String>(), payload["errors"])

    val replyEmptyMap = call(
      dispatcher,
      BackgroundControlConstants.METHOD_CANCEL_LEGACY_NOTIFICATION_1001,
      emptyMap<String, Any?>(),
    )
    assertTrue(replyEmptyMap.succeeded)
    assertEquals(2, cleaner.cancelCalls)
  }

  @Test
  fun rejectsUnexpectedArgumentsWithoutInvokingCleaner() {
    val cleaner = FakeLegacyNotificationCleaner()
    val dispatcher = LegacyNotificationChannelDispatcher(cleaner)

    val invalidArgs: List<Any?> = listOf(
      mapOf("id" to 1001),
      mapOf("extra" to true),
      1001,
      "1001",
      listOf(1001),
    )

    for (arg in invalidArgs) {
      val reply = call(
        dispatcher,
        BackgroundControlConstants.METHOD_CANCEL_LEGACY_NOTIFICATION_1001,
        arg,
      )
      assertTrue("Expected INVALID_ARGUMENT for arg=$arg", reply.errored)
      assertEquals(BackgroundControlConstants.ERROR_INVALID_ARGUMENT, reply.errorCode)
      assertFalse(reply.succeeded)
      assertFalse(reply.notImplementedCalled)
    }

    assertEquals(0, cleaner.cancelCalls)
  }

  @Test
  fun returnsNotImplementedForUnknownAndFutureControlMethods() {
    val cleaner = FakeLegacyNotificationCleaner()
    val dispatcher = LegacyNotificationChannelDispatcher(cleaner)

    for (method in listOf(
      "unknownMethod",
      "cancelAll",
      "installPlan",
      "cancelPlan",
      "pauseTimer",
      "stopTimer",
      "getAudioStatus",
      "pickSound",
    )) {
      val reply = call(dispatcher, method)
      assertTrue("Expected notImplemented for $method", reply.notImplementedCalled)
      assertFalse(reply.succeeded)
      assertFalse(reply.errored)
    }

    assertEquals(0, cleaner.cancelCalls)
  }

  @Test
  fun sanitizesUnexpectedCleanerExceptions() {
    val cleaner = FakeLegacyNotificationCleaner {
      throw IllegalStateException("internal-secret-stack-detail")
    }
    val dispatcher = LegacyNotificationChannelDispatcher(cleaner)

    val reply = call(
      dispatcher,
      BackgroundControlConstants.METHOD_CANCEL_LEGACY_NOTIFICATION_1001,
    )
    assertTrue(reply.errored)
    assertEquals(BackgroundControlConstants.ERROR_LEGACY_CLEANUP_FAILED, reply.errorCode)
    assertNotNull(reply.errorMessage)
    assertFalse(reply.errorMessage!!.contains("internal-secret-stack-detail"))
  }
}
