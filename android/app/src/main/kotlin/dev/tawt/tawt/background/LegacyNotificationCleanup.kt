package dev.tawt.tawt.background

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationManagerCompat
import com.dexterous.flutterlocalnotifications.ScheduledNotificationReceiver

/**
 * Shared constants for Tawt's Stage D2 background control channel.
 *
 * Kept separate from [JournalConstants] so Stage B's read/ack-only
 * `dev.tawt.tawt/background_events/v1` channel contract remains isolated.
 */
object BackgroundControlConstants {
  const val CHANNEL_NAME: String = "dev.tawt.tawt/background_control/v1"
  const val METHOD_CANCEL_LEGACY_NOTIFICATION_1001: String = "cancelLegacyNotification1001"
  const val LEGACY_NOTIFICATION_ID: Int = 1001
  const val ERROR_INVALID_ARGUMENT: String = "INVALID_ARGUMENT"
  const val ERROR_LEGACY_CLEANUP_FAILED: String = "LEGACY_CLEANUP_FAILED"
}

/** Result returned to Dart from [LegacyNotificationCleaner.cancelLegacyNotification1001]. */
data class LegacyNotificationCleanupResult(
  val notificationId: Int = BackgroundControlConstants.LEGACY_NOTIFICATION_ID,
  val displayedNotificationCancelled: Boolean,
  val scheduledAlarmFound: Boolean,
  val scheduledAlarmCancelled: Boolean,
  val errors: List<String> = emptyList(),
) {
  val ok: Boolean
    get() = errors.isEmpty()

  fun toChannelMap(): Map<String, Any?> = mapOf(
    "notificationId" to notificationId,
    "displayedNotificationCancelled" to displayedNotificationCancelled,
    "scheduledAlarmFound" to scheduledAlarmFound,
    "scheduledAlarmCancelled" to scheduledAlarmCancelled,
    "ok" to ok,
    "errors" to errors,
  )
}

/** Pure-Kotlin abstraction so channel dispatch logic is unit-testable on the JVM. */
interface LegacyNotificationCleaner {
  fun cancelLegacyNotification1001(): LegacyNotificationCleanupResult
}

/**
 * Idempotent native cleanup for legacy `flutter_local_notifications` ID `1001`.
 *
 * PendingIntent identity (matching upstream `MaikuB/flutter_local_notifications`):
 * - Broadcast targeting `ScheduledNotificationReceiver::class.java`
 * - No action, data, type, categories, or custom package (`Intent.filterEquals` ignores extras)
 * - Request code equal to notification ID (`1001`)
 * - Flags: `FLAG_NO_CREATE | FLAG_IMMUTABLE` on API 23+ (`FLAG_NO_CREATE` below API 23) so
 *   cancellation never allocates a new PendingIntent when none exists.
 *
 * Guarantees:
 * - Never calls `cancelAll()` and never cancels unrelated notification IDs or alarms.
 * - Never reads or mutates plugin-private `SharedPreferences` keys.
 * - Isolates failures per step and never crashes the app.
 */
class AndroidLegacyNotificationCleanup(
  context: Context,
) : LegacyNotificationCleaner {
  private val appContext: Context = context.applicationContext

  override fun cancelLegacyNotification1001(): LegacyNotificationCleanupResult {
    val errors = ArrayList<String>(2)
    var displayedCancelled = false
    var alarmFound = false
    var alarmCancelled = false

    try {
      NotificationManagerCompat.from(appContext)
        .cancel(BackgroundControlConstants.LEGACY_NOTIFICATION_ID)
      displayedCancelled = true
    } catch (_: SecurityException) {
      errors.add("displayed_cancel_security_error")
    } catch (_: Exception) {
      errors.add("displayed_cancel_failed")
    }

    try {
      val intent = Intent(appContext, ScheduledNotificationReceiver::class.java)
      val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
        PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE
      } else {
        PendingIntent.FLAG_NO_CREATE
      }
      val pendingIntent = PendingIntent.getBroadcast(
        appContext,
        BackgroundControlConstants.LEGACY_NOTIFICATION_ID,
        intent,
        flags,
      )
      if (pendingIntent != null) {
        alarmFound = true
        val alarmManager = appContext.getSystemService(Context.ALARM_SERVICE) as? AlarmManager
        if (alarmManager != null) {
          alarmManager.cancel(pendingIntent)
          alarmCancelled = true
        } else {
          errors.add("alarm_service_unavailable")
        }
        pendingIntent.cancel()
      }
    } catch (_: SecurityException) {
      errors.add("alarm_cancel_security_error")
    } catch (_: Exception) {
      errors.add("alarm_cancel_failed")
    }

    return LegacyNotificationCleanupResult(
      notificationId = BackgroundControlConstants.LEGACY_NOTIFICATION_ID,
      displayedNotificationCancelled = displayedCancelled,
      scheduledAlarmFound = alarmFound,
      scheduledAlarmCancelled = alarmCancelled,
      errors = errors,
    )
  }
}
