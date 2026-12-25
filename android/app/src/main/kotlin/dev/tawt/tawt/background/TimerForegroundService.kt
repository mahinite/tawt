package dev.tawt.tawt.background

import android.app.ForegroundServiceStartNotAllowedException
import android.app.Notification
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import java.util.concurrent.Executors

/** Outcome of attempting to start or update [TimerForegroundService]. */
sealed class TimerServiceStartResult {
  data object Started : TimerServiceStartResult()

  data class Failure(
    val errorCode: String,
    val message: String,
  ) : TimerServiceStartResult()
}

/** Pure-Kotlin controller abstraction so coordinator lifecycle logic is JVM unit-testable. */
interface TimerServiceController {
  fun startOrUpdate(content: OngoingNotificationContent): TimerServiceStartResult
  fun stop()
}

/**
 * Android [TimerServiceController] driving [TimerForegroundService].
 *
 * Explicitly reports OS startup rejections (e.g., API 31+
 * `ForegroundServiceStartNotAllowedException`, `SecurityException`, or invalid
 * `specialUse` manifest configuration) instead of silently pretending success.
 */
class AndroidTimerServiceController(
  context: Context,
) : TimerServiceController {
  private val appContext: Context = context.applicationContext
  private val notificationManager = AndroidTimerNotificationManager(appContext)

  override fun startOrUpdate(content: OngoingNotificationContent): TimerServiceStartResult {
    val intent = Intent(appContext, TimerForegroundService::class.java).apply {
      action = TimerForegroundService.ACTION_START_OR_UPDATE
      putExtra(TimerNotificationConstants.EXTRA_PLAN_ID, content.planId)
      putExtra(TimerNotificationConstants.EXTRA_PLAN_GENERATION, content.planGeneration)
      putExtra(TimerNotificationConstants.EXTRA_SEGMENT_INDEX, content.segmentIndex)
    }
    return try {
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
        ContextCompat.startForegroundService(appContext, intent)
      } else {
        appContext.startService(intent)
      }
      TimerServiceStartResult.Started
    } catch (e: SecurityException) {
      TimerServiceStartResult.Failure(
        errorCode = "FGS_SECURITY_ERROR",
        message = e.message ?: "Foreground service start denied by OS",
      )
    } catch (e: IllegalStateException) {
      val code = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
        e is ForegroundServiceStartNotAllowedException
      ) {
        "FGS_START_NOT_ALLOWED"
      } else {
        "FGS_START_FAILED"
      }
      TimerServiceStartResult.Failure(
        errorCode = code,
        message = e.message ?: "Foreground service could not be started",
      )
    } catch (e: Exception) {
      TimerServiceStartResult.Failure(
        errorCode = "FGS_START_FAILED",
        message = e.message ?: "Unexpected foreground service start failure",
      )
    }
  }

  override fun stop() {
    try {
      appContext.stopService(Intent(appContext, TimerForegroundService::class.java))
    } catch (_: Exception) {
      // Service may already be stopped.
    }
    notificationManager.cancelOngoing()
  }
}

/**
 * Stage D5 `specialUse` foreground service displaying the single ongoing
 * chronometer notification (`ID 2001`, silent channel `tawt_timer_ongoing`).
 *
 * Guarantees:
 * - Always returns [START_NOT_STICKY] so Android never restarts with stale state.
 * - Calls `startForeground()` with `FOREGROUND_SERVICE_TYPE_SPECIAL_USE` on API 34+
 *   even when `POST_NOTIFICATIONS` is denied (preventing OS crash exceptions).
 * - Updates notification ID `2001` in place on repeated starts (never duplicates).
 * - Stops cleanly and removes ID `2001` if the stored plan is missing, inactive,
 *   or corrupt. Never touches legacy notification ID `1001`.
 * - Handles `onTaskRemoved()` conservatively by delegating to
 *   [BackgroundExecutionCoordinator.handleTaskRemoved] (best-effort on stock Android).
 */
class TimerForegroundService : Service() {
  private val cleanupExecutor = Executors.newSingleThreadExecutor { runnable ->
    Thread(runnable, "tawt-fgs-cleanup").apply { isDaemon = true }
  }
  private lateinit var notificationManager: AndroidTimerNotificationManager

  override fun onCreate() {
    super.onCreate()
    notificationManager = AndroidTimerNotificationManager(applicationContext)
  }

  override fun onBind(intent: Intent?): IBinder? = null

  override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
    if (intent?.action == ACTION_STOP) {
      stopAndClear(startId)
      return START_NOT_STICKY
    }

    val content = loadActiveNotificationContent()
    if (content == null) {
      // If started via startForegroundService(), briefly satisfy Android's
      // startForeground() deadline before stopping immediately so the OS never
      // throws ForegroundServiceDidNotStartInTimeException.
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
        tryPromote(notificationManager.buildCleanupNotification())
      }
      stopAndClear(startId)
      return START_NOT_STICKY
    }

    val notification = notificationManager.buildOngoingNotification(content)
    if (!tryPromote(notification)) {
      stopAndClear(startId)
      return START_NOT_STICKY
    }

    return START_NOT_STICKY
  }

  override fun onTaskRemoved(rootIntent: Intent?) {
    val appContext = applicationContext
    val nowMs = System.currentTimeMillis()
    try {
      cleanupExecutor.execute {
        try {
          BackgroundExecutionCoordinator.getInstance(appContext).handleTaskRemoved(nowMs)
        } catch (_: Exception) {
          // Best-effort cleanup only.
        }
      }
    } catch (_: Exception) {
      // Ignore if executor already shut down.
    }
    stopAndClear(startId = null)
    super.onTaskRemoved(rootIntent)
  }

  override fun onDestroy() {
    val stillActive = try {
      loadActiveNotificationContent() != null
    } catch (_: Exception) {
      false
    }
    if (!stillActive) {
      notificationManager.cancelOngoing()
    }
    cleanupExecutor.shutdown()
    super.onDestroy()
  }

  private fun loadActiveNotificationContent(): OngoingNotificationContent? {
    return try {
      val coordinator = BackgroundExecutionCoordinator.getInstance(applicationContext)
      val snapshot = coordinator.getInstalledPlanSnapshot()
      OngoingNotificationMapper.fromSnapshot(snapshot)
    } catch (_: Exception) {
      null
    }
  }

  private fun tryPromote(notification: Notification): Boolean {
    return try {
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
        startForeground(
          TimerNotificationConstants.ONGOING_NOTIFICATION_ID,
          notification,
          ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE,
        )
      } else {
        startForeground(
          TimerNotificationConstants.ONGOING_NOTIFICATION_ID,
          notification,
        )
      }
      true
    } catch (_: Exception) {
      false
    }
  }

  private fun stopAndClear(startId: Int?) {
    try {
      ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
    } catch (_: Exception) {
      // Ignore if never promoted.
    }
    notificationManager.cancelOngoing()
    if (startId != null) {
      stopSelf(startId)
    } else {
      stopSelf()
    }
  }

  companion object {
    const val ACTION_START_OR_UPDATE: String = "dev.tawt.tawt.action.FGS_START_OR_UPDATE"
    const val ACTION_STOP: String = "dev.tawt.tawt.action.FGS_STOP"
  }
}
