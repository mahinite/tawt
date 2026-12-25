package dev.tawt.tawt.background

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.io.IOException
import java.nio.file.Files

private class D6JvmFileOps : AtomicFileOps {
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

private class D6FakeSoundPreferences(
  private var notificationUri: String? = null,
  private var alarmUri: String? = null,
) : SoundPreferencesStore {
  override fun getNotificationSoundUri(): String? = notificationUri
  override fun setNotificationSoundUri(uri: String?) {
    notificationUri = uri
  }
  override fun getAlarmSoundUri(): String? = alarmUri
  override fun setAlarmSoundUri(uri: String?) {
    alarmUri = uri
  }
}

private class D6FakePlaybackGateway : AlarmPlaybackGateway {
  var startCalls: Int = 0
  var stopCalls: Int = 0
  var lastPreferredUri: String? = null
  var shouldStart: Boolean = true
  var throwOnStart: RuntimeException? = null
  private var errorCallback: ((String) -> Unit)? = null

  override fun startLoopingAlarm(preferredUri: String?, onPlaybackError: (String) -> Unit): Boolean {
    startCalls++
    lastPreferredUri = preferredUri
    throwOnStart?.let { throw it }
    if (!shouldStart) return false
    errorCallback = onPlaybackError
    return true
  }

  override fun stopAndRelease() {
    stopCalls++
    errorCallback = null
  }

  fun simulatePlaybackError(message: String) {
    errorCallback?.invoke(message)
  }
}

private class D6FakeTimeoutScheduler : AlarmTimeoutScheduler {
  data class ScheduledTimeout(
    val delayMs: Long,
    val callback: () -> Unit,
    var cancelled: Boolean = false,
  )

  val scheduled = ArrayList<ScheduledTimeout>()

  override fun schedule(delayMs: Long, onTimeout: () -> Unit): TimeoutHandle {
    val entry = ScheduledTimeout(delayMs = delayMs, callback = onTimeout)
    scheduled.add(entry)
    return object : TimeoutHandle {
      override fun cancel() {
        entry.cancelled = true
      }
    }
  }

  fun fireLatest() {
    val latest = scheduled.lastOrNull() ?: error("No timeout scheduled")
    if (!latest.cancelled) {
      latest.callback()
    }
  }
}

private class D6FakeNotificationGateway : TimerNotificationGateway {
  val ongoingShown = ArrayList<OngoingNotificationContent>()
  val transitionAlerts = ArrayList<Pair<TransitionNotificationContent, String?>>()
  val quietCompletes = ArrayList<TransitionNotificationContent>()
  val alarmAlerts = ArrayList<AlarmNotificationContent>()
  var cancelOngoingCalls: Int = 0
  var cancelAlarmCalls: Int = 0

  override fun ensureOngoingChannel() = Unit

  override fun showOrUpdate(content: OngoingNotificationContent) {
    ongoingShown.add(content)
  }

  override fun cancelOngoing() {
    cancelOngoingCalls++
  }

  override fun showTransitionAlert(content: TransitionNotificationContent, soundUri: String?) {
    transitionAlerts.add(content to soundUri)
  }

  override fun showQuietComplete(content: TransitionNotificationContent) {
    quietCompletes.add(content)
  }

  override fun showAlarmAlert(content: AlarmNotificationContent) {
    alarmAlerts.add(content)
  }

  override fun cancelAlarmAlert() {
    cancelAlarmCalls++
  }
}

private class D6FakeAlarmGateway : AlarmManagerGateway {
  val scheduled = ArrayList<PlanBoundaryTrigger>()
  val cancelled = ArrayList<Pair<Long, Int>>()

  override fun canScheduleExactAlarms(): Boolean = true
  override fun scheduleExact(trigger: PlanBoundaryTrigger) {
    scheduled.add(trigger)
  }
  override fun scheduleInexact(trigger: PlanBoundaryTrigger) {
    scheduled.add(trigger)
  }
  override fun cancel(planGeneration: Long, segmentIndex: Int): Boolean {
    cancelled.add(planGeneration to segmentIndex)
    return true
  }
}

private class D6FakeLegacyCleaner : LegacyNotificationCleaner {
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

private class D6FakeServiceController : TimerServiceController {
  var activeContent: OngoingNotificationContent? = null
  var stopCalls: Int = 0

  override fun startOrUpdate(content: OngoingNotificationContent): TimerServiceStartResult {
    activeContent = content
    return TimerServiceStartResult.Started
  }

  override fun stop() {
    stopCalls++
    activeContent = null
  }
}

private class D6RecordingReply : ChannelReply {
  var succeeded: Boolean = false
  var successCount: Int = 0
  var successValue: Any? = null
  var errored: Boolean = false
  var errorCount: Int = 0
  var errorCode: String? = null
  var errorDetails: Map<String, Any?>? = null
  var notImplementedCalled: Boolean = false

  override fun success(result: Any?) {
    succeeded = true
    successCount++
    successValue = result
  }

  override fun error(code: String, message: String, details: Map<String, Any?>?) {
    errored = true
    errorCount++
    errorCode = code
    errorDetails = details
  }

  override fun notImplemented() {
    notImplementedCalled = true
  }
}

private class D6AsyncPlatformBridge(
  var handler: (SystemSoundType, (String?, InstalledPlanException?) -> Unit) -> Unit,
) : BackgroundControlPlatformBridge {
  override fun getCapabilities(): PlatformBackgroundCapabilities = PlatformBackgroundCapabilities(
    sdkInt = 34,
    notificationsEnabled = true,
    postNotificationsGranted = true,
    canScheduleExactAlarms = true,
  )

  override fun openExactAlarmSettings(): ExactAlarmSettingsResult =
    ExactAlarmSettingsResult(opened = true, supported = true)

  override fun requestNotificationPermission(): NotificationPermissionResult =
    NotificationPermissionResult(granted = true, requested = false, supported = true)

  override fun pickSystemSoundAsync(
    type: SystemSoundType,
    onComplete: (resultUri: String?, error: InstalledPlanException?) -> Unit,
  ) {
    handler(type, onComplete)
  }
}

class StageD6AudioAndSoundTest {
  private val baseStartMs = 1_767_268_800_000L

  private data class Harness(
    val coordinator: BackgroundExecutionCoordinator,
    val journalStore: NativeEventJournalStore,
    val planStore: InstalledPlanStore,
    val soundPrefs: D6FakeSoundPreferences,
    val playback: D6FakePlaybackGateway,
    val timeouts: D6FakeTimeoutScheduler,
    val audio: AlarmAudioController,
    val notifications: D6FakeNotificationGateway,
    val alarms: D6FakeAlarmGateway,
    val service: D6FakeServiceController,
    val legacyCleaner: D6FakeLegacyCleaner,
  )

  private fun newHarness(
    dir: File,
    notificationUri: String? = null,
    alarmUri: String? = null,
  ): Harness {
    val ops = D6JvmFileOps()
    val journalStore = NativeEventJournalStore(AtomicJournalFileIO(dir, JournalConstants.JOURNAL_FILE_NAME, ops))
    val planStore = InstalledPlanStore(AtomicJournalFileIO(dir, InstalledPlanConstants.PLAN_FILE_NAME, ops))
    val soundPrefs = D6FakeSoundPreferences(notificationUri, alarmUri)
    val playback = D6FakePlaybackGateway()
    val timeouts = D6FakeTimeoutScheduler()
    val audio = AlarmAudioController(
      soundPreferences = soundPrefs,
      playbackGateway = playback,
      timeoutScheduler = timeouts,
    )
    val notifications = D6FakeNotificationGateway()
    val alarms = D6FakeAlarmGateway()
    val service = D6FakeServiceController()
    val legacyCleaner = D6FakeLegacyCleaner()
    val coordinator = BackgroundExecutionCoordinator(
      store = journalStore,
      planStore = planStore,
      alarmScheduler = PlanAlarmScheduler(alarms),
      legacyCleaner = legacyCleaner,
      serviceController = service,
      audioController = audio,
      notificationGateway = notifications,
      soundPreferences = soundPrefs,
    )
    return Harness(
      coordinator = coordinator,
      journalStore = journalStore,
      planStore = planStore,
      soundPrefs = soundPrefs,
      playback = playback,
      timeouts = timeouts,
      audio = audio,
      notifications = notifications,
      alarms = alarms,
      service = service,
      legacyCleaner = legacyCleaner,
    )
  }

  private fun singleSegmentPlan(
    planId: String = "plan-d6-single",
    planGeneration: Long = 1L,
    mode: NativeTimerMode = NativeTimerMode.POMODORO,
    terminalMode: NativeTimerMode = NativeTimerMode.SHORT_BREAK,
    cycleCount: Int = 0,
    terminalCycleCount: Int = 0,
    durationSeconds: Int = 1_500,
    terminalRemainingSeconds: Int = 300,
    soundEnabled: Boolean = true,
    stopReason: TransitionPlanStopReason = TransitionPlanStopReason.AUTO_START_DISABLED,
  ): TransitionPlan {
    val endMs = baseStartMs + durationSeconds * 1_000L
    return TransitionPlan(
      planId = planId,
      planGeneration = planGeneration,
      createdAtMs = baseStartMs,
      sourceAggregateRevision = 1L,
      soundEnabled = soundEnabled,
      segments = listOf(
        TransitionSegment(0, "$planId:0", mode, cycleCount, baseStartMs, endMs, durationSeconds, false),
      ),
      terminalState = TerminalPausedState(
        mode = terminalMode,
        cycleCount = terminalCycleCount,
        remainingSeconds = terminalRemainingSeconds,
        stopReason = stopReason,
      ),
    )
  }

  private fun twoSegmentPlan(
    planId: String = "plan-d6-two",
    planGeneration: Long = 1L,
    secondMode: NativeTimerMode = NativeTimerMode.SHORT_BREAK,
    secondDurationSeconds: Int = 300,
    soundEnabled: Boolean = true,
    stopReason: TransitionPlanStopReason = TransitionPlanStopReason.PLAN_EXHAUSTED,
  ): TransitionPlan {
    val s0End = baseStartMs + 1_500_000L
    val s1End = s0End + secondDurationSeconds * 1_000L
    return TransitionPlan(
      planId = planId,
      planGeneration = planGeneration,
      createdAtMs = baseStartMs,
      sourceAggregateRevision = 1L,
      soundEnabled = soundEnabled,
      segments = listOf(
        TransitionSegment(0, "$planId:0", NativeTimerMode.POMODORO, 0, baseStartMs, s0End, 1_500, true),
        TransitionSegment(1, "$planId:1", secondMode, 0, s0End, s1End, secondDurationSeconds, false),
      ),
      terminalState = TerminalPausedState(
        mode = NativeTimerMode.POMODORO,
        cycleCount = 1,
        remainingSeconds = 1_500,
        stopReason = stopReason,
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
  fun resolvePickedSoundUriMapsDefaultSilentAndCustomAccurately() {
    val defaultUri = "content://settings/system/notification_sound"
    val customUri = "content://media/internal/audio/media/42"

    assertEquals(
      SystemSoundConstants.SILENT_URI,
      AndroidBackgroundControlPlatformBridge.resolvePickedSoundUri(null, defaultUri),
    )
    assertEquals(
      SystemSoundConstants.SILENT_URI,
      AndroidBackgroundControlPlatformBridge.resolvePickedSoundUri("   ", defaultUri),
    )
    assertNull(
      AndroidBackgroundControlPlatformBridge.resolvePickedSoundUri(defaultUri, defaultUri),
    )
    assertEquals(
      customUri,
      AndroidBackgroundControlPlatformBridge.resolvePickedSoundUri(customUri, defaultUri),
    )
    assertEquals(
      customUri,
      AndroidBackgroundControlPlatformBridge.resolvePickedSoundUri(customUri, null),
    )
  }

  @Test
  fun pickSystemSoundDispatcherPreservesContractAndMapsCancelBusyUnavailable() {
    val dir = Files.createTempDirectory("tawt-d6-picker-").toFile()
    try {
      val h = newHarness(dir)
      val bridge = D6AsyncPlatformBridge { type, onComplete ->
        when (type) {
          SystemSoundType.NOTIFICATION -> onComplete("content://media/notif/1", null)
          SystemSoundType.ALARM -> onComplete(null, null)
        }
      }
      val dispatcher = BackgroundControlChannelDispatcher(h.coordinator, h.legacyCleaner, bridge)

      val notifReply = D6RecordingReply()
      dispatcher.dispatch("pickSystemSound", mapOf("type" to "notification"), notifReply)
      assertTrue(notifReply.succeeded)
      assertEquals(mapOf("type" to "notification", "uri" to "content://media/notif/1"), notifReply.successValue)

      val defaultAlarmReply = D6RecordingReply()
      dispatcher.dispatch("pickSystemSound", mapOf("type" to "alarm"), defaultAlarmReply)
      assertTrue(defaultAlarmReply.succeeded)
      assertEquals(mapOf("type" to "alarm", "uri" to null), defaultAlarmReply.successValue)

      bridge.handler = { _, onComplete ->
        onComplete(
          null,
          InstalledPlanException(PlanErrorCode.SOUND_PICKER_CANCELLED, "Cancelled"),
        )
      }
      val cancelReply = D6RecordingReply()
      dispatcher.dispatch("pickSystemSound", mapOf("type" to "alarm"), cancelReply)
      assertTrue(cancelReply.errored)
      assertEquals("SOUND_PICKER_CANCELLED", cancelReply.errorCode)

      bridge.handler = { _, onComplete ->
        onComplete(
          null,
          InstalledPlanException(PlanErrorCode.SOUND_PICKER_BUSY, "Busy"),
        )
      }
      val busyReply = D6RecordingReply()
      dispatcher.dispatch("pickSystemSound", mapOf("type" to "notification"), busyReply)
      assertTrue(busyReply.errored)
      assertEquals("SOUND_PICKER_BUSY", busyReply.errorCode)

      val invalidReply = D6RecordingReply()
      dispatcher.dispatch("pickSystemSound", mapOf("type" to "ringtone"), invalidReply)
      assertTrue(invalidReply.errored)
      assertEquals("INVALID_ARGUMENT", invalidReply.errorCode)

      // Duplicate native callback invocations complete the Flutter reply exactly once.
      bridge.handler = { _, onComplete ->
        onComplete("content://media/notif/first", null)
        onComplete("content://media/notif/second", null)
        onComplete(null, InstalledPlanException(PlanErrorCode.SOUND_PICKER_CANCELLED, "Late cancel"))
      }
      val singleReply = D6RecordingReply()
      dispatcher.dispatch("pickSystemSound", mapOf("type" to "notification"), singleReply)
      assertEquals(1, singleReply.successCount)
      assertEquals(0, singleReply.errorCount)
      assertEquals(mapOf("type" to "notification", "uri" to "content://media/notif/first"), singleReply.successValue)
    } finally {
      dir.deleteRecursively()
    }
  }

  @Test
  fun transitionChannelIdIsDeterministicAndRotatesOnSoundChange() {
    assertEquals("tawt_timer_transition_default", TimerNotificationConstants.transitionChannelIdFor(null))
    assertEquals("tawt_timer_transition_default", TimerNotificationConstants.transitionChannelIdFor("  "))
    assertEquals(
      "tawt_timer_transition_silent",
      TimerNotificationConstants.transitionChannelIdFor(SystemSoundConstants.SILENT_URI),
    )
    val a1 = TimerNotificationConstants.transitionChannelIdFor("content://media/a")
    val a2 = TimerNotificationConstants.transitionChannelIdFor("content://media/a")
    val b = TimerNotificationConstants.transitionChannelIdFor("content://media/b")
    assertEquals(a1, a2)
    assertNotEquals(a1, b)
    assertTrue(a1.startsWith("tawt_timer_transition_"))
    assertEquals(1001, BackgroundControlConstants.LEGACY_NOTIFICATION_ID)
    assertEquals(2001, TimerNotificationConstants.ONGOING_NOTIFICATION_ID)
    assertEquals(2002, TimerNotificationConstants.TRANSITION_NOTIFICATION_ID)
    assertEquals(2003, TimerNotificationConstants.ALARM_NOTIFICATION_ID)
  }

  @Test
  fun completionAudioPolicyCoversModesAutoAdvanceSoundDisabledAndLateRecovery() {
    val autoDisabledFocus = singleSegmentPlan(mode = NativeTimerMode.POMODORO)
    assertNull(autoDisabledFocus.validate())
    assertEquals(CompletionAudioKind.PERSISTENT_ALARM, CompletionAudioPolicy.classify(autoDisabledFocus, 0))
    assertEquals(
      CompletionAudioKind.NONE,
      CompletionAudioPolicy.classify(autoDisabledFocus, 0, isLateRecovery = true),
    )

    val exhaustedShortBreak = twoSegmentPlan(
      secondMode = NativeTimerMode.SHORT_BREAK,
      stopReason = TransitionPlanStopReason.PLAN_EXHAUSTED,
    )
    assertNull(exhaustedShortBreak.validate())
    assertEquals(CompletionAudioKind.TRANSITION_ONCE, CompletionAudioPolicy.classify(exhaustedShortBreak, 0))
    assertEquals(CompletionAudioKind.COMPLETION_ONCE, CompletionAudioPolicy.classify(exhaustedShortBreak, 1))

    val exhaustedLongBreak = twoSegmentPlan(
      secondMode = NativeTimerMode.LONG_BREAK,
      secondDurationSeconds = 900,
      stopReason = TransitionPlanStopReason.PLAN_EXHAUSTED,
    )
    assertNull(exhaustedLongBreak.validate())
    assertEquals(CompletionAudioKind.TRANSITION_ONCE, CompletionAudioPolicy.classify(exhaustedLongBreak, 0))
    assertEquals(CompletionAudioKind.COMPLETION_ONCE, CompletionAudioPolicy.classify(exhaustedLongBreak, 1))

    val autoDisabledLongBreak = singleSegmentPlan(
      planId = "plan-d6-long-single",
      mode = NativeTimerMode.LONG_BREAK,
      terminalMode = NativeTimerMode.POMODORO,
      cycleCount = 0,
      terminalCycleCount = 1,
      durationSeconds = 900,
      terminalRemainingSeconds = 1_500,
      stopReason = TransitionPlanStopReason.AUTO_START_DISABLED,
    )
    assertNull(autoDisabledLongBreak.validate())
    assertEquals(CompletionAudioKind.PERSISTENT_ALARM, CompletionAudioPolicy.classify(autoDisabledLongBreak, 0))
    assertEquals(
      CompletionAudioKind.NONE,
      CompletionAudioPolicy.classify(autoDisabledLongBreak, 0, isLateRecovery = true),
    )

    val silentPlan = singleSegmentPlan(soundEnabled = false)
    assertNull(silentPlan.validate())
    assertEquals(CompletionAudioKind.NONE, CompletionAudioPolicy.classify(silentPlan, 0))
  }

  @Test
  fun alarmAudioControllerEnforcesSilentDuplicatesTimeoutErrorsAndOwnership() {
    val prefs = D6FakeSoundPreferences(alarmUri = "content://media/alarm/7")
    val playback = D6FakePlaybackGateway()
    val timeouts = D6FakeTimeoutScheduler()
    val stoppedReasons = ArrayList<AlarmStopReason>()
    val controller = AlarmAudioController(prefs, playback, timeouts)
    controller.setOnAlarmStoppedListener { reason, _, _, _ -> stoppedReasons.add(reason) }

    // Sound disabled never starts playback.
    val disabled = controller.startPersistentAlarm("p1", 1L, 0, soundEnabled = false)
    assertEquals(AlarmAudioStartOutcome.SKIPPED_SOUND_DISABLED, disabled.outcome)
    assertEquals(0, playback.startCalls)

    // Explicit silent URI never starts playback.
    prefs.setAlarmSoundUri(SystemSoundConstants.SILENT_URI)
    val silent = controller.startPersistentAlarm("p1", 1L, 0, soundEnabled = true)
    assertEquals(AlarmAudioStartOutcome.SKIPPED_SILENT, silent.outcome)
    assertEquals(0, playback.startCalls)

    // Custom URI starts looping alarm and schedules fixed 5-minute timeout.
    prefs.setAlarmSoundUri("content://media/alarm/7")
    val started = controller.startPersistentAlarm("p1", 1L, 0, soundEnabled = true)
    assertEquals(AlarmAudioStartOutcome.STARTED, started.outcome)
    assertEquals("content://media/alarm/7", playback.lastPreferredUri)
    assertEquals(AlarmAudioState.PLAYING_ALARM, controller.getState())
    assertEquals(300_000L, SystemSoundConstants.SAFETY_TIMEOUT_MS)
    assertEquals(1, timeouts.scheduled.size)
    assertEquals(300_000L, timeouts.scheduled[0].delayMs)

    // Duplicate boundary is suppressed.
    val dup = controller.startPersistentAlarm("p1", 1L, 0, soundEnabled = true)
    assertEquals(AlarmAudioStartOutcome.SKIPPED_DUPLICATE, dup.outcome)
    assertEquals(1, playback.startCalls)

    // Stale dismiss does not stop the active alarm.
    assertEquals(AlarmDismissOutcome.IGNORED_STALE_ALARM, controller.dismissAlarm("p0", 0L))
    assertTrue(controller.isAlarmPlaying())

    // Fixed 5-minute timeout stops playback and emits SAFETY_TIMEOUT.
    timeouts.fireLatest()
    assertEquals(AlarmAudioState.STOPPED_TIMEOUT, controller.getState())
    assertFalse(controller.isAlarmPlaying())
    assertEquals(listOf(AlarmStopReason.SAFETY_TIMEOUT), stoppedReasons)
    assertTrue(playback.stopCalls >= 1)

    // Matching dismiss on a fresh boundary stops cleanly.
    val started2 = controller.startPersistentAlarm("p2", 2L, 0, soundEnabled = true)
    assertEquals(AlarmAudioStartOutcome.STARTED, started2.outcome)
    assertEquals(AlarmDismissOutcome.DISMISSED, controller.dismissAlarm("p2", 2L))
    assertEquals(AlarmAudioState.STOPPED_DISMISSED, controller.getState())
    assertTrue(timeouts.scheduled.last().cancelled)
    assertEquals(AlarmStopReason.USER_DISMISSED, stoppedReasons.last())

    // Playback failure releases cleanly and records error honestly.
    playback.shouldStart = false
    val failed = controller.startPersistentAlarm("p3", 3L, 0, soundEnabled = true)
    assertEquals(AlarmAudioStartOutcome.FAILED, failed.outcome)
    assertEquals(AlarmAudioState.STOPPED_FAILED, controller.getState())
    assertNotNull(controller.getLastError())

    // Mid-playback error stops and notifies PLAYBACK_ERROR.
    playback.shouldStart = true
    assertEquals(AlarmAudioStartOutcome.STARTED, controller.startPersistentAlarm("p4", 4L, 0, true).outcome)
    playback.simulatePlaybackError("decoder died")
    assertEquals(AlarmAudioState.STOPPED_FAILED, controller.getState())
    assertEquals(AlarmStopReason.PLAYBACK_ERROR, stoppedReasons.last())
  }

  @Test
  fun coordinatorExhaustionAlarmTimeoutAndDismissWorkWithoutMutatingJournal() {
    val dir = Files.createTempDirectory("tawt-d6-alarm-").toFile()
    try {
      val h = newHarness(dir, alarmUri = "content://media/alarm/9")
      val plan = singleSegmentPlan("plan-alarm", 1L)
      h.coordinator.installPlan(TransitionPlanJsonCodec.encodePlan(plan))

      // Slightly delayed single boundary still triggers persistent alarm once.
      val res = h.coordinator.handleBoundary(triggerFor(plan, 0), plan.segments[0].endMs + 2_000L)
      assertEquals(BoundaryHandlingOutcome.EXHAUSTED, res.outcome)
      assertTrue(h.audio.isAlarmPlaying())
      assertEquals("content://media/alarm/9", h.playback.lastPreferredUri)
      assertEquals(1, h.notifications.alarmAlerts.size)
      assertEquals(2003, h.notifications.alarmAlerts[0].notificationId)
      assertEquals(listOf(NotificationAction.DISMISS_ALARM), h.notifications.alarmAlerts[0].actions)
      assertNull(h.service.activeContent)
      val eventsAfterExhaust = h.coordinator.readPendingEvents().events.size

      // Stale DISMISS_ALARM leaves ringing alarm intact.
      val stale = h.coordinator.handleNotificationAction(
        NotificationAction.DISMISS_ALARM,
        "other-plan",
        0L,
        plan.segments[0].endMs + 5_000L,
      )
      assertEquals(NotificationActionOutcome.IGNORED_STALE_PLAN, stale.outcome)
      assertTrue(h.audio.isAlarmPlaying())

      // Matching DISMISS_ALARM stops alarm and cancels ID 2003 with zero journal mutations.
      val dismissed = h.coordinator.handleNotificationAction(
        NotificationAction.DISMISS_ALARM,
        plan.planId,
        plan.planGeneration,
        plan.segments[0].endMs + 6_000L,
      )
      assertEquals(NotificationActionOutcome.DISMISSED_ALARM, dismissed.outcome)
      assertFalse(h.audio.isAlarmPlaying())
      assertTrue(h.notifications.cancelAlarmCalls >= 1)
      assertEquals(eventsAfterExhaust, h.coordinator.readPendingEvents().events.size)

      // Next plan hits fixed 5-minute timeout -> cancels 2003 and posts quiet complete (2002).
      val pending = h.coordinator.readPendingEvents().events
      h.coordinator.acknowledgeThrough(pending.last().eventSeq)
      val plan2 = singleSegmentPlan("plan-alarm-timeout", 2L)
      h.coordinator.installPlan(TransitionPlanJsonCodec.encodePlan(plan2))
      h.coordinator.handleBoundary(triggerFor(plan2, 0), plan2.segments[0].endMs)
      assertTrue(h.audio.isAlarmPlaying())
      h.timeouts.fireLatest()
      assertFalse(h.audio.isAlarmPlaying())
      assertEquals(1, h.notifications.quietCompletes.size)
      assertTrue(h.notifications.quietCompletes[0].silent)
      assertFalse(h.coordinator.getInstalledPlanStatus().active)
    } finally {
      dir.deleteRecursively()
    }
  }

  @Test
  fun coordinatorSuppressesDuplicateBoundaryAudioAndStopsAlarmOnInterruptions() {
    val dir = Files.createTempDirectory("tawt-d6-dup-").toFile()
    try {
      val h = newHarness(dir, notificationUri = "content://media/notif/5")
      val plan = twoSegmentPlan(
        planId = "plan-trans",
        planGeneration = 1L,
        secondMode = NativeTimerMode.LONG_BREAK,
        secondDurationSeconds = 900,
        stopReason = TransitionPlanStopReason.PLAN_EXHAUSTED,
      )
      h.coordinator.installPlan(TransitionPlanJsonCodec.encodePlan(plan))

      // First boundary advances and emits transition alert once with selected notification URI.
      val adv = h.coordinator.handleBoundary(triggerFor(plan, 0), plan.segments[0].endMs)
      assertEquals(BoundaryHandlingOutcome.ADVANCED, adv.outcome)
      assertEquals(1, h.notifications.transitionAlerts.size)
      assertEquals("Focus complete", h.notifications.transitionAlerts[0].first.title)
      assertEquals("Started Long Break", h.notifications.transitionAlerts[0].first.contentText)
      assertEquals("content://media/notif/5", h.notifications.transitionAlerts[0].second)

      // Repeated delivery of already-advanced boundary emits no extra alert.
      val dup = h.coordinator.handleBoundary(triggerFor(plan, 0), plan.segments[0].endMs + 1_000L)
      assertEquals(BoundaryHandlingOutcome.IGNORED_DUPLICATE, dup.outcome)
      assertEquals(1, h.notifications.transitionAlerts.size)

      // Simulate crash recovery where BOUNDARY_REACHED is already journaled for segment 1.
      val seg1 = plan.segments[1]
      h.journalStore.appendEvent(
        EventAppendRequest(
          eventId = PlanAlarmConstants.buildDeterministicEventId(plan.planId, plan.planGeneration, "1:boundaryReached"),
          type = NativeEventType.BOUNDARY_REACHED,
          planId = plan.planId,
          planGeneration = plan.planGeneration,
          segmentId = seg1.segmentId,
          segmentIndex = seg1.segmentIndex,
          expectedMode = seg1.mode,
          expectedCycleCount = seg1.cycleCount,
          scheduledAtMs = seg1.endMs,
          occurredAtMs = seg1.endMs,
        ),
      )
      val recovered = h.coordinator.handleBoundary(triggerFor(plan, 1), seg1.endMs + 5_000L)
      assertEquals(BoundaryHandlingOutcome.EXHAUSTED, recovered.outcome)
      // Must NOT replay completion sound/alarm during crash recovery.
      assertEquals(1, h.notifications.transitionAlerts.size)
      assertEquals(0, h.playback.startCalls)

      // Boot recovery & task removal stop any ringing alarm and never replay audio.
      val pending = h.coordinator.readPendingEvents().events
      h.coordinator.acknowledgeThrough(pending.last().eventSeq)
      val plan2 = singleSegmentPlan("plan-ring-then-install", 2L)
      h.coordinator.installPlan(TransitionPlanJsonCodec.encodePlan(plan2))
      h.coordinator.handleBoundary(triggerFor(plan2, 0), plan2.segments[0].endMs)
      assertTrue(h.audio.isAlarmPlaying())

      val pending2 = h.coordinator.readPendingEvents().events
      h.coordinator.acknowledgeThrough(pending2.last().eventSeq)
      val plan3 = singleSegmentPlan("plan-replace", 3L)
      h.coordinator.installPlan(TransitionPlanJsonCodec.encodePlan(plan3))
      assertFalse(h.audio.isAlarmPlaying())

      val bootRes = h.coordinator.handleBootRecovery(baseStartMs + 60_000L)
      assertEquals(BootRecoveryOutcome.INTERRUPTED_ACTIVE_PLAN, bootRes.outcome)
      assertFalse(h.audio.isAlarmPlaying())
      assertEquals(1, h.notifications.transitionAlerts.size)

      val pending3 = h.coordinator.readPendingEvents().events
      h.coordinator.acknowledgeThrough(pending3.last().eventSeq)
      val plan4 = singleSegmentPlan("plan-task-removed", 4L)
      h.coordinator.installPlan(TransitionPlanJsonCodec.encodePlan(plan4))
      val taskRemoved = h.coordinator.handleTaskRemoved(baseStartMs + 70_000L)
      assertEquals(TaskRemovedOutcome.INTERRUPTED_ACTIVE_PLAN, taskRemoved.outcome)
      assertFalse(h.audio.isAlarmPlaying())

      // Sound disabled completion posts quiet complete and plays zero audio.
      val pending4 = h.coordinator.readPendingEvents().events
      h.coordinator.acknowledgeThrough(pending4.last().eventSeq)
      val silentPlan = singleSegmentPlan("plan-silent", 5L, soundEnabled = false)
      h.coordinator.installPlan(TransitionPlanJsonCodec.encodePlan(silentPlan))
      h.coordinator.handleBoundary(triggerFor(silentPlan, 0), silentPlan.segments[0].endMs)
      assertFalse(h.audio.isAlarmPlaying())
      assertEquals(1, h.notifications.quietCompletes.size)
      assertTrue(h.notifications.quietCompletes[0].silent)
      assertEquals(1, h.playback.startCalls)
    } finally {
      dir.deleteRecursively()
    }
  }

  @Test
  fun d6NotificationActionFlagsKeepSkipDeferredAndActivateDismissAlarm() {
    assertTrue(NotificationAction.PAUSE.isImplementedInD6)
    assertTrue(NotificationAction.STOP.isImplementedInD6)
    assertTrue(NotificationAction.DISMISS_ALARM.isImplementedInD6)
    assertFalse(NotificationAction.DISMISS_ALARM.isImplementedInD5)
    assertFalse(NotificationAction.SKIP.isImplementedInD6)
    assertFalse(NotificationAction.SKIP.isImplementedInD5)
  }
}
