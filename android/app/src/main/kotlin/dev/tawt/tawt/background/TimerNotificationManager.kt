package dev.tawt.tawt.background

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import dev.tawt.tawt.MainActivity
import dev.tawt.tawt.R

/**
 * Shared constants for Tawt's Stage D5 ongoing countdown notification.
 *
 * Keeps ID `2001` and silent channel `tawt_timer_ongoing` completely separate
 * from legacy `flutter_local_notifications` ID `1001` (`tawt_timer_completion`).
 */
object TimerNotificationConstants {
  const val ONGOING_NOTIFICATION_ID: Int = 2001
  const val TRANSITION_NOTIFICATION_ID: Int = 2002
  const val ALARM_NOTIFICATION_ID: Int = 2003

  const val CHANNEL_ONGOING_ID: String = "tawt_timer_ongoing"
  const val CHANNEL_ONGOING_NAME: String = "Active Timer"
  const val CHANNEL_ONGOING_DESCRIPTION: String =
    "Ongoing countdown notification while a focus or break session is active"

  const val CHANNEL_TRANSITION_PREFIX: String = "tawt_timer_transition"
  const val CHANNEL_TRANSITION_NAME: String = "Phase Transitions"
  const val CHANNEL_TRANSITION_DESCRIPTION: String =
    "Brief alerts when a focus or break session transitions automatically"

  const val CHANNEL_ALARM_ID: String = "tawt_timer_alarm"
  const val CHANNEL_ALARM_NAME: String = "Session Completion Alarm"
  const val CHANNEL_ALARM_DESCRIPTION: String =
    "High-priority completion alert paired with alarm audio when Auto Advance is off"

  const val ACTION_REQUEST_CODE_PAUSE: Int = 4201
  const val ACTION_REQUEST_CODE_STOP: Int = 4202
  const val ACTION_REQUEST_CODE_CONTENT: Int = 4203
  const val ACTION_REQUEST_CODE_DISMISS_ALARM: Int = 4204
  const val COLOR_MONOCHROME: Int = 0xFF000000.toInt()

  const val EXTRA_PLAN_ID: String = "planId"
  const val EXTRA_PLAN_GENERATION: String = "planGeneration"
  const val EXTRA_SEGMENT_INDEX: String = "segmentIndex"

  /**
   * Deterministic versioned channel ID for Android 8+ transition notifications.
   * Because Android locks a channel's sound at creation time, changing
   * `notificationSoundUri` rotates the channel ID and deletes superseded IDs.
   */
  fun transitionChannelIdFor(soundUri: String?): String {
    if (soundUri == null || soundUri.isBlank()) {
      return "${CHANNEL_TRANSITION_PREFIX}_default"
    }
    if (soundUri == SystemSoundConstants.SILENT_URI) {
      return "${CHANNEL_TRANSITION_PREFIX}_silent"
    }
    val hash = soundUri.hashCode().toUInt().toString(16)
    return "${CHANNEL_TRANSITION_PREFIX}_$hash"
  }
}

/**
 * Extensible notification action contract (Stage D5 + D6).
 *
 * Implemented in D5: [PAUSE], [STOP].
 * Implemented in D6: [DISMISS_ALARM].
 * Reserved for future stage: [SKIP].
 */
enum class NotificationAction(
  val intentAction: String,
  val label: String,
  val isImplementedInD5: Boolean,
  val isImplementedInD6: Boolean = isImplementedInD5,
) {
  PAUSE("dev.tawt.tawt.action.NOTIF_PAUSE", "Pause", true, true),
  STOP("dev.tawt.tawt.action.NOTIF_STOP", "Stop", true, true),
  DISMISS_ALARM("dev.tawt.tawt.action.NOTIF_DISMISS_ALARM", "Dismiss", false, true),
  SKIP("dev.tawt.tawt.action.NOTIF_SKIP", "Skip", false, false);

  companion object {
    fun tryFromIntentAction(action: String?): NotificationAction? =
      if (action == null) null else values().firstOrNull { it.intentAction == action }

    fun buildActionUriString(
      action: NotificationAction,
      planGeneration: Long,
      segmentIndex: Int,
    ): String = "tawt://action/${action.name.lowercase()}/$planGeneration/$segmentIndex"
  }
}

/** Pure-Kotlin payload describing the single ongoing timer notification (ID `2001`). */
data class OngoingNotificationContent(
  val notificationId: Int = TimerNotificationConstants.ONGOING_NOTIFICATION_ID,
  val channelId: String = TimerNotificationConstants.CHANNEL_ONGOING_ID,
  val title: String,
  val contentText: String,
  val whenMs: Long,
  val usesChronometer: Boolean = true,
  val chronometerCountDown: Boolean = true,
  val ongoing: Boolean = true,
  val onlyAlertOnce: Boolean = true,
  val silent: Boolean = true,
  val publicVisibility: Boolean = true,
  val progressCategory: Boolean = true,
  val actions: List<NotificationAction> = listOf(NotificationAction.PAUSE, NotificationAction.STOP),
  val planId: String,
  val planGeneration: Long,
  val segmentIndex: Int,
)

/**
 * Pure-Kotlin mapper from an active [TransitionPlan] snapshot to
 * [OngoingNotificationContent].
 *
 * Uses only minimal phase/next-session labels (`VISIBILITY_PUBLIC`); never
 * includes private task titles on the lock screen.
 */
object OngoingNotificationMapper {
  fun modeLabel(mode: NativeTimerMode): String = when (mode) {
    NativeTimerMode.POMODORO -> "Focus"
    NativeTimerMode.SHORT_BREAK -> "Short Break"
    NativeTimerMode.LONG_BREAK -> "Long Break"
  }

  fun fromPlan(
    plan: TransitionPlan,
    currentSegmentIndex: Int,
  ): OngoingNotificationContent? {
    if (currentSegmentIndex !in plan.segments.indices) {
      return null
    }
    val segment = plan.segments[currentSegmentIndex]
    val nextText = if (segment.autoStartNext && currentSegmentIndex + 1 in plan.segments.indices) {
      val nextSegment = plan.segments[currentSegmentIndex + 1]
      "Next: ${modeLabel(nextSegment.mode)}"
    } else {
      "Next: ${modeLabel(plan.terminalState.mode)} (paused)"
    }

    return OngoingNotificationContent(
      notificationId = TimerNotificationConstants.ONGOING_NOTIFICATION_ID,
      channelId = TimerNotificationConstants.CHANNEL_ONGOING_ID,
      title = modeLabel(segment.mode),
      contentText = nextText,
      whenMs = segment.endMs,
      usesChronometer = true,
      chronometerCountDown = true,
      ongoing = true,
      onlyAlertOnce = true,
      silent = true,
      publicVisibility = true,
      progressCategory = true,
      actions = listOf(NotificationAction.PAUSE, NotificationAction.STOP),
      planId = plan.planId,
      planGeneration = plan.planGeneration,
      segmentIndex = currentSegmentIndex,
    )
  }

  fun fromSnapshot(snapshot: InstalledPlanSnapshot): OngoingNotificationContent? {
    if (!snapshot.active || snapshot.plan == null) {
      return null
    }
    return fromPlan(snapshot.plan, snapshot.currentSegmentIndex)
  }
}

/** Pure-Kotlin payload describing a brief transition or completion notification (ID `2002`). */
data class TransitionNotificationContent(
  val notificationId: Int = TimerNotificationConstants.TRANSITION_NOTIFICATION_ID,
  val title: String,
  val contentText: String,
  val silent: Boolean = false,
)

/** Pure-Kotlin payload describing the persistent completion alarm notification (ID `2003`). */
data class AlarmNotificationContent(
  val notificationId: Int = TimerNotificationConstants.ALARM_NOTIFICATION_ID,
  val channelId: String = TimerNotificationConstants.CHANNEL_ALARM_ID,
  val title: String,
  val contentText: String,
  val planId: String,
  val planGeneration: Long,
  val segmentIndex: Int,
  val actions: List<NotificationAction> = listOf(NotificationAction.DISMISS_ALARM),
)

/** Pure-Kotlin mapper for Stage D6 transition, completion, and alarm notifications. */
object CompletionNotificationMapper {
  fun fromTransition(
    completedMode: NativeTimerMode,
    nextMode: NativeTimerMode,
    soundEnabled: Boolean,
  ): TransitionNotificationContent = TransitionNotificationContent(
    title = "${OngoingNotificationMapper.modeLabel(completedMode)} complete",
    contentText = "Started ${OngoingNotificationMapper.modeLabel(nextMode)}",
    silent = !soundEnabled,
  )

  fun fromPlanExhausted(
    completedMode: NativeTimerMode,
    soundEnabled: Boolean,
  ): TransitionNotificationContent = TransitionNotificationContent(
    title = "${OngoingNotificationMapper.modeLabel(completedMode)} complete",
    contentText = "Session complete",
    silent = !soundEnabled,
  )

  fun fromQuietComplete(): TransitionNotificationContent = TransitionNotificationContent(
    title = "Session complete",
    contentText = "Alarm ended",
    silent = true,
  )

  fun fromAlarmCompletion(
    plan: TransitionPlan,
    segmentIndex: Int,
  ): AlarmNotificationContent? {
    if (segmentIndex !in plan.segments.indices) return null
    val segment = plan.segments[segmentIndex]
    return AlarmNotificationContent(
      title = "${OngoingNotificationMapper.modeLabel(segment.mode)} complete",
      contentText = "Tap Dismiss to silence alarm",
      planId = plan.planId,
      planGeneration = plan.planGeneration,
      segmentIndex = segmentIndex,
      actions = listOf(NotificationAction.DISMISS_ALARM),
    )
  }
}

/** Pure-Kotlin abstraction over timer notification display/removal for JVM tests. */
interface TimerNotificationGateway {
  fun ensureOngoingChannel()
  fun showOrUpdate(content: OngoingNotificationContent)
  fun cancelOngoing()

  fun syncTransitionChannel(soundUri: String?) {}
  fun showTransitionAlert(content: TransitionNotificationContent, soundUri: String?) {}
  fun showQuietComplete(content: TransitionNotificationContent) {}
  fun showAlarmAlert(content: AlarmNotificationContent) {}
  fun cancelAlarmAlert() {}
}

/**
 * Android builder & manager for Tawt's Stage D5 ongoing countdown notification.
 *
 * Guarantees:
 * - Uses silent `IMPORTANCE_LOW` channel `tawt_timer_ongoing`.
 * - Uses fixed ID `2001` (never touches legacy ID `1001`, never calls `cancelAll()`).
 * - Uses native Android chronometer countdown (`setUsesChronometer(true)`,
 *   `setChronometerCountDown(true)`, `setWhen(endMs)`) with zero polling updates.
 * - Attaches Pause, Stop, and tap-to-open (`MainActivity`). No Skip or Exit.
 */
class AndroidTimerNotificationManager(
  context: Context,
) : TimerNotificationGateway {
  private val appContext: Context = context.applicationContext

  override fun ensureOngoingChannel() {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
      return
    }
    val manager = appContext.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
      ?: return
    val channel = NotificationChannel(
      TimerNotificationConstants.CHANNEL_ONGOING_ID,
      TimerNotificationConstants.CHANNEL_ONGOING_NAME,
      NotificationManager.IMPORTANCE_LOW,
    ).apply {
      description = TimerNotificationConstants.CHANNEL_ONGOING_DESCRIPTION
      setSound(null, null)
      enableVibration(false)
      enableLights(false)
      setShowBadge(false)
      lockscreenVisibility = Notification.VISIBILITY_PUBLIC
    }
    manager.createNotificationChannel(channel)
  }

  fun buildOngoingNotification(content: OngoingNotificationContent): Notification {
    ensureOngoingChannel()
    val builder = NotificationCompat.Builder(appContext, content.channelId)
      .setSmallIcon(R.mipmap.ic_launcher)
      .setColor(TimerNotificationConstants.COLOR_MONOCHROME)
      .setContentTitle(content.title)
      .setContentText(content.contentText)
      .setWhen(content.whenMs)
      .setShowWhen(true)
      .setUsesChronometer(content.usesChronometer)
      .setChronometerCountDown(content.chronometerCountDown)
      .setOngoing(content.ongoing)
      .setOnlyAlertOnce(content.onlyAlertOnce)
      .setSilent(content.silent)
      .setAutoCancel(false)
      .setPriority(NotificationCompat.PRIORITY_LOW)
      .setCategory(NotificationCompat.CATEGORY_PROGRESS)
      .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
      .setContentIntent(buildOpenAppPendingIntent())

    for (action in content.actions) {
      if (!action.isImplementedInD5) continue
      val pendingIntent = buildActionPendingIntent(
        action = action,
        planId = content.planId,
        planGeneration = content.planGeneration,
        segmentIndex = content.segmentIndex,
      )
      builder.addAction(0, action.label, pendingIntent)
    }

    return builder.build()
  }

  /**
   * Minimal silent placeholder used solely if the OS delivers `onStartCommand`
   * after a plan became inactive following `startForegroundService()`, so
   * `startForeground()` can be paired immediately with `stopForeground()` +
   * `stopSelf()` without throwing `ForegroundServiceDidNotStartInTimeException`.
   */
  fun buildCleanupNotification(): Notification {
    ensureOngoingChannel()
    return NotificationCompat.Builder(appContext, TimerNotificationConstants.CHANNEL_ONGOING_ID)
      .setSmallIcon(R.mipmap.ic_launcher)
      .setColor(TimerNotificationConstants.COLOR_MONOCHROME)
      .setContentTitle("Tawt")
      .setSilent(true)
      .setOnlyAlertOnce(true)
      .setPriority(NotificationCompat.PRIORITY_LOW)
      .setCategory(NotificationCompat.CATEGORY_PROGRESS)
      .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
      .build()
  }

  override fun showOrUpdate(content: OngoingNotificationContent) {
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
      ContextCompat.checkSelfPermission(
        appContext,
        Manifest.permission.POST_NOTIFICATIONS,
      ) != PackageManager.PERMISSION_GRANTED
    ) {
      return
    }
    val notification = buildOngoingNotification(content)
    NotificationManagerCompat.from(appContext).notify(content.notificationId, notification)
  }

  override fun cancelOngoing() {
    try {
      NotificationManagerCompat.from(appContext)
        .cancel(TimerNotificationConstants.ONGOING_NOTIFICATION_ID)
    } catch (_: Exception) {
      // Best-effort removal of ID 2001 only.
    }
  }

  override fun syncTransitionChannel(soundUri: String?) {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
      return
    }
    val manager = appContext.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
      ?: return
    val targetId = TimerNotificationConstants.transitionChannelIdFor(soundUri)
    val channel = NotificationChannel(
      targetId,
      TimerNotificationConstants.CHANNEL_TRANSITION_NAME,
      NotificationManager.IMPORTANCE_HIGH,
    ).apply {
      description = TimerNotificationConstants.CHANNEL_TRANSITION_DESCRIPTION
      setShowBadge(true)
      lockscreenVisibility = Notification.VISIBILITY_PUBLIC
      if (soundUri == SystemSoundConstants.SILENT_URI) {
        setSound(null, null)
      } else {
        val resolvedUri = resolveNotificationUri(soundUri)
        val audioAttrs = AudioAttributes.Builder()
          .setUsage(AudioAttributes.USAGE_NOTIFICATION)
          .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
          .build()
        setSound(resolvedUri, audioAttrs)
      }
    }
    manager.createNotificationChannel(channel)
    // Remove superseded versioned transition channels to avoid orphans on Android 8+.
    try {
      for (existing in manager.notificationChannels) {
        val id = existing.id
        if (id != targetId && id.startsWith("${TimerNotificationConstants.CHANNEL_TRANSITION_PREFIX}_")) {
          manager.deleteNotificationChannel(id)
        }
      }
    } catch (_: Exception) {
      // Best-effort cleanup only.
    }
  }

  private fun ensureAlarmChannel() {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
      return
    }
    val manager = appContext.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
      ?: return
    val channel = NotificationChannel(
      TimerNotificationConstants.CHANNEL_ALARM_ID,
      TimerNotificationConstants.CHANNEL_ALARM_NAME,
      NotificationManager.IMPORTANCE_HIGH,
    ).apply {
      description = TimerNotificationConstants.CHANNEL_ALARM_DESCRIPTION
      // Keep the channel itself silent: AlarmAudioController owns looping USAGE_ALARM playback.
      setSound(null, null)
      enableVibration(true)
      setShowBadge(true)
      lockscreenVisibility = Notification.VISIBILITY_PUBLIC
    }
    manager.createNotificationChannel(channel)
  }

  override fun showTransitionAlert(content: TransitionNotificationContent, soundUri: String?) {
    if (!canPostNotifications()) return
    val effectiveUri = if (content.silent) SystemSoundConstants.SILENT_URI else soundUri
    val channelId = TimerNotificationConstants.transitionChannelIdFor(effectiveUri)
    syncTransitionChannel(effectiveUri)
    val builder = NotificationCompat.Builder(appContext, channelId)
      .setSmallIcon(R.mipmap.ic_launcher)
      .setColor(TimerNotificationConstants.COLOR_MONOCHROME)
      .setContentTitle(content.title)
      .setContentText(content.contentText)
      .setAutoCancel(true)
      .setOnlyAlertOnce(false)
      .setSilent(content.silent || effectiveUri == SystemSoundConstants.SILENT_URI)
      .setPriority(
        if (content.silent) NotificationCompat.PRIORITY_LOW else NotificationCompat.PRIORITY_HIGH,
      )
      .setCategory(NotificationCompat.CATEGORY_REMINDER)
      .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
      .setContentIntent(buildOpenAppPendingIntent())
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O && !content.silent &&
      effectiveUri != SystemSoundConstants.SILENT_URI
    ) {
      builder.setSound(resolveNotificationUri(effectiveUri))
    }
    NotificationManagerCompat.from(appContext).notify(content.notificationId, builder.build())
  }

  override fun showQuietComplete(content: TransitionNotificationContent) {
    if (!canPostNotifications()) return
    ensureOngoingChannel()
    val notification = NotificationCompat.Builder(appContext, TimerNotificationConstants.CHANNEL_ONGOING_ID)
      .setSmallIcon(R.mipmap.ic_launcher)
      .setColor(TimerNotificationConstants.COLOR_MONOCHROME)
      .setContentTitle(content.title)
      .setContentText(content.contentText)
      .setAutoCancel(true)
      .setSilent(true)
      .setPriority(NotificationCompat.PRIORITY_LOW)
      .setCategory(NotificationCompat.CATEGORY_STATUS)
      .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
      .setContentIntent(buildOpenAppPendingIntent())
      .build()
    NotificationManagerCompat.from(appContext).notify(content.notificationId, notification)
  }

  override fun showAlarmAlert(content: AlarmNotificationContent) {
    if (!canPostNotifications()) return
    ensureAlarmChannel()
    val builder = NotificationCompat.Builder(appContext, content.channelId)
      .setSmallIcon(R.mipmap.ic_launcher)
      .setColor(TimerNotificationConstants.COLOR_MONOCHROME)
      .setContentTitle(content.title)
      .setContentText(content.contentText)
      .setOngoing(true)
      .setAutoCancel(false)
      .setSilent(true)
      .setPriority(NotificationCompat.PRIORITY_HIGH)
      .setCategory(NotificationCompat.CATEGORY_ALARM)
      .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
      .setContentIntent(buildOpenAppPendingIntent())

    for (action in content.actions) {
      if (!action.isImplementedInD6) continue
      val pendingIntent = buildActionPendingIntent(
        action = action,
        planId = content.planId,
        planGeneration = content.planGeneration,
        segmentIndex = content.segmentIndex,
      )
      builder.addAction(0, action.label, pendingIntent)
    }

    NotificationManagerCompat.from(appContext).notify(content.notificationId, builder.build())
  }

  override fun cancelAlarmAlert() {
    try {
      NotificationManagerCompat.from(appContext)
        .cancel(TimerNotificationConstants.ALARM_NOTIFICATION_ID)
    } catch (_: Exception) {
      // Best-effort removal of ID 2003 only.
    }
  }

  private fun canPostNotifications(): Boolean =
    Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
      ContextCompat.checkSelfPermission(
        appContext,
        Manifest.permission.POST_NOTIFICATIONS,
      ) == PackageManager.PERMISSION_GRANTED

  private fun resolveNotificationUri(soundUri: String?): Uri? {
    if (!soundUri.isNullOrBlank() && soundUri != SystemSoundConstants.SILENT_URI) {
      try {
        return Uri.parse(soundUri)
      } catch (_: Exception) {
        // Fall through to system default.
      }
    }
    return try {
      RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
    } catch (_: Exception) {
      null
    }
  }

  private fun buildOpenAppPendingIntent(): PendingIntent {
    val launchIntent = Intent(appContext, MainActivity::class.java).apply {
      action = Intent.ACTION_MAIN
      addCategory(Intent.CATEGORY_LAUNCHER)
      flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
    }
    val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
      PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
    } else {
      PendingIntent.FLAG_UPDATE_CURRENT
    }
    return PendingIntent.getActivity(
      appContext,
      TimerNotificationConstants.ACTION_REQUEST_CODE_CONTENT,
      launchIntent,
      flags,
    )
  }

  private fun buildActionPendingIntent(
    action: NotificationAction,
    planId: String,
    planGeneration: Long,
    segmentIndex: Int,
  ): PendingIntent {
    val requestCode = when (action) {
      NotificationAction.PAUSE -> TimerNotificationConstants.ACTION_REQUEST_CODE_PAUSE
      NotificationAction.STOP -> TimerNotificationConstants.ACTION_REQUEST_CODE_STOP
      NotificationAction.DISMISS_ALARM -> TimerNotificationConstants.ACTION_REQUEST_CODE_DISMISS_ALARM
      else -> error("Unsupported notification action: $action")
    }
    val intent = Intent(appContext, NotificationActionReceiver::class.java).apply {
      this.action = action.intentAction
      data = Uri.parse(
        NotificationAction.buildActionUriString(action, planGeneration, segmentIndex),
      )
      putExtra(TimerNotificationConstants.EXTRA_PLAN_ID, planId)
      putExtra(TimerNotificationConstants.EXTRA_PLAN_GENERATION, planGeneration)
      putExtra(TimerNotificationConstants.EXTRA_SEGMENT_INDEX, segmentIndex)
    }
    val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
      PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
    } else {
      PendingIntent.FLAG_UPDATE_CURRENT
    }
    return PendingIntent.getBroadcast(appContext, requestCode, intent, flags)
  }
}
