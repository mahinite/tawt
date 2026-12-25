package dev.tawt.tawt.background

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.io.IOException
import java.nio.file.Files

private class RecordingD3Reply : ChannelReply {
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

private class TestJvmFileOps : AtomicFileOps {
  override fun ensureDirectory(dir: File) {
    ensureDirectoryCommon(dir)
  }

  override fun readBytesBounded(file: File, maxBytes: Int): ByteArray? =
    readBytesBoundedCommon(file, maxBytes)

  override fun fileSizeBytes(file: File): Long = fileSizeBytesCommon(file)

  override fun writeTempAndSync(tempFile: File, bytes: ByteArray) {
    writeTempAndSyncCommon(tempFile, bytes)
  }

  override fun atomicRename(source: File, target: File) {
    if (target.exists()) target.delete()
    if (!source.renameTo(target)) {
      throw IOException("Rename failed")
    }
  }

  override fun syncDirectory(dir: File) = Unit

  override fun deleteQuietly(file: File) {
    deleteQuietlyCommon(file)
  }
}

private class FakePlatformBridge(
  var currentCapabilities: PlatformBackgroundCapabilities = PlatformBackgroundCapabilities(
    sdkInt = 34,
    notificationsEnabled = true,
    postNotificationsGranted = true,
    canScheduleExactAlarms = false,
  ),
  var exactSettingsResult: ExactAlarmSettingsResult = ExactAlarmSettingsResult(opened = true, supported = true),
  var permissionResult: NotificationPermissionResult = NotificationPermissionResult(granted = false, requested = true, supported = true),
) : BackgroundControlPlatformBridge {
  var openSettingsCalls: Int = 0
  var requestPermissionCalls: Int = 0

  override fun getCapabilities(): PlatformBackgroundCapabilities = currentCapabilities

  override fun openExactAlarmSettings(): ExactAlarmSettingsResult {
    openSettingsCalls++
    return exactSettingsResult
  }

  override fun requestNotificationPermission(): NotificationPermissionResult {
    requestPermissionCalls++
    return permissionResult
  }
}

private class FakeD3LegacyCleaner : LegacyNotificationCleaner {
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

class BackgroundControlChannelHandlerTest {
  private fun newCoordinator(dir: File): BackgroundExecutionCoordinator {
    val ops = TestJvmFileOps()
    val journalStore = NativeEventJournalStore(AtomicJournalFileIO(dir, JournalConstants.JOURNAL_FILE_NAME, ops))
    val planStore = InstalledPlanStore(AtomicJournalFileIO(dir, InstalledPlanConstants.PLAN_FILE_NAME, ops))
    return BackgroundExecutionCoordinator(journalStore, planStore)
  }

  private fun makePlanJson(planId: String, planGeneration: Long): String {
    val startMs = 1_767_268_800_000L
    val plan = TransitionPlan(
      planId = planId,
      planGeneration = planGeneration,
      createdAtMs = startMs,
      sourceAggregateRevision = 1L,
      soundEnabled = true,
      segments = listOf(
        TransitionSegment(0, "$planId:0", NativeTimerMode.POMODORO, 0, startMs, startMs + 1_500_000L, 1_500, false),
      ),
      terminalState = TerminalPausedState(NativeTimerMode.SHORT_BREAK, 0, 300, TransitionPlanStopReason.AUTO_START_DISABLED),
    )
    return TransitionPlanJsonCodec.encodePlan(plan)
  }

  private fun call(
    dispatcher: BackgroundControlChannelDispatcher,
    method: String,
    arguments: Any? = null,
  ): RecordingD3Reply {
    val reply = RecordingD3Reply()
    dispatcher.dispatch(method, arguments, reply)
    return reply
  }

  @Test
  @Suppress("UNCHECKED_CAST")
  fun installPlanCancelPlanAndStatusRoundTripThroughCoordinator() {
    val dir = Files.createTempDirectory("tawt-d3-ctrl-test-").toFile()
    try {
      val coordinator = newCoordinator(dir)
      val bridge = FakePlatformBridge()
      val cleaner = FakeD3LegacyCleaner()
      val dispatcher = BackgroundControlChannelDispatcher(coordinator, cleaner, bridge)

      val installReply = call(
        dispatcher,
        BackgroundControlChannelMethods.INSTALL_PLAN,
        mapOf("planJson" to makePlanJson("plan-1", 1L)),
      )
      assertTrue(installReply.succeeded)
      val installMap = installReply.successValue as Map<String, Any?>
      assertEquals(true, installMap["installed"])
      val installedPlan = installMap["installedPlan"] as Map<String, Any?>
      assertEquals("healthy", installedPlan["health"])
      assertEquals(true, installedPlan["active"])
      assertEquals("plan-1", installedPlan["planId"])
      assertEquals(1L, installedPlan["planGeneration"])
      assertEquals(false, installedPlan["activeAlarmArmed"])

      // Journal bounds were registered atomically with installPlan.
      assertEquals(1L, coordinator.getJournalStatus().acceptedPlanGeneration)

      val statusReply = call(dispatcher, BackgroundControlChannelMethods.GET_BACKGROUND_STATUS)
      assertTrue(statusReply.succeeded)
      val statusMap = statusReply.successValue as Map<String, Any?>
      assertEquals(34, statusMap["sdkInt"])
      assertEquals(true, statusMap["notificationsEnabled"])
      assertEquals(true, statusMap["postNotificationsGranted"])
      assertEquals(false, statusMap["canScheduleExactAlarms"])
      assertNotNull(statusMap["installedPlan"])
      assertNotNull(statusMap["journal"])

      val cancelReply = call(
        dispatcher,
        BackgroundControlChannelMethods.CANCEL_PLAN,
        mapOf("planGeneration" to 1, "reason" to "userPaused"),
      )
      assertTrue(cancelReply.succeeded)
      val cancelMap = cancelReply.successValue as Map<String, Any?>
      assertEquals(true, cancelMap["cancelled"])
      assertEquals(true, cancelMap["wasActive"])
      val afterCancel = cancelMap["installedPlan"] as Map<String, Any?>
      assertEquals(false, afterCancel["active"])
      assertNull(afterCancel["planId"])
      assertEquals(1L, afterCancel["highestPlanGeneration"])
    } finally {
      dir.deleteRecursively()
    }
  }

  @Test
  fun installPlanIsBlockedWhenPendingJournalEventsExist() {
    val dir = Files.createTempDirectory("tawt-d3-barrier-test-").toFile()
    try {
      val coordinator = newCoordinator(dir)
      coordinator.appendEvent(
        EventAppendRequest(
          eventId = "unacked-interruption",
          type = NativeEventType.INTERRUPTED_BY_REBOOT,
          occurredAtMs = 1_767_268_800_000L,
        ),
      )

      val dispatcher = BackgroundControlChannelDispatcher(
        coordinator,
        FakeD3LegacyCleaner(),
        FakePlatformBridge(),
      )
      val reply = call(
        dispatcher,
        BackgroundControlChannelMethods.INSTALL_PLAN,
        mapOf("planJson" to makePlanJson("plan-2", 2L)),
      )
      assertTrue(reply.errored)
      assertEquals(JournalErrorCode.PLAN_BLOCKED_BY_PENDING_EVENTS.code, reply.errorCode)
      assertFalse(coordinator.getInstalledPlanStatus().active)
    } finally {
      dir.deleteRecursively()
    }
  }

  @Test
  @Suppress("UNCHECKED_CAST")
  fun preservesLegacyNotificationCleanupAndPlatformBridgeMethods() {
    val dir = Files.createTempDirectory("tawt-d3-bridge-test-").toFile()
    try {
      val coordinator = newCoordinator(dir)
      val bridge = FakePlatformBridge()
      val cleaner = FakeD3LegacyCleaner()
      val dispatcher = BackgroundControlChannelDispatcher(coordinator, cleaner, bridge)

      val legacyReply = call(dispatcher, BackgroundControlChannelMethods.CANCEL_LEGACY_NOTIFICATION_1001)
      assertTrue(legacyReply.succeeded)
      assertEquals(1, cleaner.cancelCalls)
      val legacyMap = legacyReply.successValue as Map<String, Any?>
      assertEquals(1001, legacyMap["notificationId"])
      assertEquals(true, legacyMap["ok"])

      val settingsReply = call(dispatcher, BackgroundControlChannelMethods.OPEN_EXACT_ALARM_SETTINGS)
      assertTrue(settingsReply.succeeded)
      assertEquals(1, bridge.openSettingsCalls)

      val permReply = call(dispatcher, BackgroundControlChannelMethods.REQUEST_NOTIFICATION_PERMISSION)
      assertTrue(permReply.succeeded)
      assertEquals(1, bridge.requestPermissionCalls)

      val soundReply = call(
        dispatcher,
        BackgroundControlChannelMethods.PICK_SYSTEM_SOUND,
        mapOf("type" to "alarm"),
      )
      assertTrue(soundReply.errored)
      assertEquals(PlanErrorCode.SOUND_PICKER_UNAVAILABLE.code, soundReply.errorCode)
    } finally {
      dir.deleteRecursively()
    }
  }

  @Test
  fun strictlyValidatesArgumentsAndRejectsUnknownMethods() {
    val dir = Files.createTempDirectory("tawt-d3-validation-test-").toFile()
    try {
      val dispatcher = BackgroundControlChannelDispatcher(
        newCoordinator(dir),
        FakeD3LegacyCleaner(),
        FakePlatformBridge(),
      )

      assertEquals(
        PlanErrorCode.INVALID_ARGUMENT.code,
        call(dispatcher, BackgroundControlChannelMethods.INSTALL_PLAN, emptyMap<String, Any?>()).errorCode,
      )
      assertEquals(
        PlanErrorCode.INVALID_ARGUMENT.code,
        call(dispatcher, BackgroundControlChannelMethods.INSTALL_PLAN, mapOf("planJson" to "   ")).errorCode,
      )
      assertEquals(
        PlanErrorCode.INVALID_ARGUMENT.code,
        call(dispatcher, BackgroundControlChannelMethods.CANCEL_PLAN, mapOf("planGeneration" to -1, "reason" to "x")).errorCode,
      )
      assertEquals(
        PlanErrorCode.INVALID_ARGUMENT.code,
        call(dispatcher, BackgroundControlChannelMethods.CANCEL_PLAN, mapOf("planGeneration" to 1, "reason" to "  ")).errorCode,
      )
      assertEquals(
        PlanErrorCode.INVALID_ARGUMENT.code,
        call(dispatcher, BackgroundControlChannelMethods.PICK_SYSTEM_SOUND, mapOf("type" to "ringtone")).errorCode,
      )
      assertEquals(
        PlanErrorCode.INVALID_ARGUMENT.code,
        call(dispatcher, BackgroundControlChannelMethods.GET_BACKGROUND_STATUS, mapOf("extra" to 1)).errorCode,
      )
      assertTrue(call(dispatcher, "nonExistentMethod").notImplementedCalled)
    } finally {
      dir.deleteRecursively()
    }
  }
}
