package dev.tawt.tawt.background

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import java.nio.charset.StandardCharsets
import java.security.MessageDigest

/**
 * Shared constants and pure-Kotlin Intent identity builders for Stage D4
 * `AlarmManager` scheduling and boundary delivery.
 */
object PlanAlarmConstants {
  const val BOUNDARY_REQUEST_CODE: Int = 4101
  const val ACTION_PLAN_BOUNDARY: String = "dev.tawt.tawt.action.PLAN_BOUNDARY"
  const val ACTION_QUICKBOOT_POWERON: String = "android.intent.action.QUICKBOOT_POWERON"
  const val ACTION_HTC_QUICKBOOT_POWERON: String = "com.htc.intent.action.QUICKBOOT_POWERON"
  const val ACTION_SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED: String =
    "android.app.action.SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED"

  const val EXTRA_PLAN_ID: String = "planId"
  const val EXTRA_PLAN_GENERATION: String = "planGeneration"
  const val EXTRA_SEGMENT_ID: String = "segmentId"
  const val EXTRA_SEGMENT_INDEX: String = "segmentIndex"
  const val EXTRA_EXPECTED_MODE: String = "expectedMode"
  const val EXTRA_EXPECTED_CYCLE_COUNT: String = "expectedCycleCount"
  const val EXTRA_SCHEDULED_AT_MS: String = "scheduledAtMs"

  /** Bounded async receiver execution window (< 9s to stay under ANR limit). */
  const val RECEIVER_TIMEOUT_MS: Long = 8_000L

  fun buildBoundaryUriString(planGeneration: Long, segmentIndex: Int): String =
    "tawt://plan/$planGeneration/$segmentIndex"

  /**
   * Builds a deterministic event ID strictly within [JournalConstants.MAX_ID_LENGTH] (128).
   *
   * Uses the human-readable `$planId:$planGeneration:$suffix` format whenever it fits,
   * and deterministically hashes `planId` when long IDs would otherwise exceed 128 chars.
   */
  fun buildDeterministicEventId(
    planId: String,
    planGeneration: Long,
    suffix: String,
  ): String {
    val readable = "$planId:$planGeneration:$suffix"
    if (readable.length <= JournalConstants.MAX_ID_LENGTH) {
      return readable
    }
    val digest = MessageDigest.getInstance("SHA-256")
      .digest(planId.toByteArray(StandardCharsets.UTF_8))
    val hashHex = buildString(24) {
      for (i in 0 until 12) {
        val b = digest[i].toInt() and 0xFF
        append(HEX_CHARS[b ushr 4])
        append(HEX_CHARS[b and 0x0F])
      }
    }
    return "p:$hashHex:$planGeneration:$suffix"
  }

  /**
   * Extracts and strictly validates a [PlanBoundaryTrigger] from an Android [Intent].
   * Returns `null` when any required extra is missing, wrong-typed, or invalid.
   */
  fun parseBoundaryTrigger(intent: Intent?): PlanBoundaryTrigger? {
    if (intent == null || intent.action != ACTION_PLAN_BOUNDARY) {
      return null
    }
    val extras = intent.extras ?: return null
    val planId = extras.getString(EXTRA_PLAN_ID) ?: return null
    if (!extras.containsKey(EXTRA_PLAN_GENERATION)) return null
    val planGeneration = extras.getLong(EXTRA_PLAN_GENERATION, -1L)
    val segmentId = extras.getString(EXTRA_SEGMENT_ID) ?: return null
    if (!extras.containsKey(EXTRA_SEGMENT_INDEX)) return null
    val segmentIndex = extras.getInt(EXTRA_SEGMENT_INDEX, -1)
    val modeId = extras.getString(EXTRA_EXPECTED_MODE) ?: return null
    if (!extras.containsKey(EXTRA_EXPECTED_CYCLE_COUNT)) return null
    val expectedCycleCount = extras.getInt(EXTRA_EXPECTED_CYCLE_COUNT, -1)
    if (!extras.containsKey(EXTRA_SCHEDULED_AT_MS)) return null
    val scheduledAtMs = extras.getLong(EXTRA_SCHEDULED_AT_MS, -1L)

    return validateBoundaryTrigger(
      planId = planId,
      planGeneration = planGeneration,
      segmentId = segmentId,
      segmentIndex = segmentIndex,
      expectedModeId = modeId,
      expectedCycleCount = expectedCycleCount,
      scheduledAtMs = scheduledAtMs,
    )
  }

  fun validateBoundaryTrigger(
    planId: String,
    planGeneration: Long,
    segmentId: String,
    segmentIndex: Int,
    expectedModeId: String,
    expectedCycleCount: Int,
    scheduledAtMs: Long,
  ): PlanBoundaryTrigger? {
    if (validateId(planId, EXTRA_PLAN_ID) != null) return null
    if (planGeneration < 0L) return null
    if (validateId(segmentId, EXTRA_SEGMENT_ID) != null) return null
    if (segmentIndex !in 0..InstalledPlanConstants.MAX_SEGMENT_INDEX) return null
    val expectedMode = NativeTimerMode.tryFromId(expectedModeId) ?: return null
    if (expectedCycleCount < 0) return null
    if (scheduledAtMs < 0L) return null

    return PlanBoundaryTrigger(
      planId = planId,
      planGeneration = planGeneration,
      segmentId = segmentId,
      segmentIndex = segmentIndex,
      expectedMode = expectedMode,
      expectedCycleCount = expectedCycleCount,
      scheduledAtMs = scheduledAtMs,
    )
  }

  private val HEX_CHARS = "0123456789abcdef".toCharArray()
}

/** Validated immutable payload carried by a scheduled boundary [PendingIntent]. */
data class PlanBoundaryTrigger(
  val planId: String,
  val planGeneration: Long,
  val segmentId: String,
  val segmentIndex: Int,
  val expectedMode: NativeTimerMode,
  val expectedCycleCount: Int,
  val scheduledAtMs: Long,
)

/** Scheduling precision actually used when arming a boundary alarm. */
enum class AlarmScheduleMode {
  EXACT,
  INEXACT,
}

/** Outcome of [PlanAlarmScheduler.scheduleSegment]. */
sealed class AlarmScheduleResult {
  data class Scheduled(
    val mode: AlarmScheduleMode,
    val planGeneration: Long,
    val segmentIndex: Int,
    val triggerAtMs: Long,
  ) : AlarmScheduleResult()

  data class Failure(
    val errorCode: String,
    val message: String,
  ) : AlarmScheduleResult()
}

/** Outcome of [PlanAlarmScheduler.cancelSegment]. */
sealed class AlarmCancelResult {
  data class Cancelled(val found: Boolean) : AlarmCancelResult()

  data class Failure(
    val errorCode: String,
    val message: String,
  ) : AlarmCancelResult()
}

/** Pure-Kotlin abstraction over Android `AlarmManager` + `PendingIntent`. */
interface AlarmManagerGateway {
  fun canScheduleExactAlarms(): Boolean
  fun scheduleExact(trigger: PlanBoundaryTrigger)
  fun scheduleInexact(trigger: PlanBoundaryTrigger)
  fun cancel(planGeneration: Long, segmentIndex: Int): Boolean
}

/**
 * Android implementation of [AlarmManagerGateway].
 *
 * Uses explicit component `PlanBoundaryReceiver`, fixed request code `4101`,
 * data URI `tawt://plan/<planGeneration>/<segmentIndex>`, and
 * `FLAG_UPDATE_CURRENT | FLAG_IMMUTABLE` (schedule) / `FLAG_NO_CREATE | FLAG_IMMUTABLE`
 * (cancel). Always uses `setExactAndAllowWhileIdle` (when permitted) or
 * `setAndAllowWhileIdle` (inexact fallback), never `setAlarmClock`.
 */
class AndroidAlarmManagerGateway(
  context: Context,
) : AlarmManagerGateway {
  private val appContext: Context = context.applicationContext

  override fun canScheduleExactAlarms(): Boolean {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
      return true
    }
    val alarmManager = appContext.getSystemService(Context.ALARM_SERVICE) as? AlarmManager
      ?: return false
    return try {
      alarmManager.canScheduleExactAlarms()
    } catch (_: Exception) {
      false
    }
  }

  override fun scheduleExact(trigger: PlanBoundaryTrigger) {
    val alarmManager = requireAlarmManager()
    val pendingIntent = buildSchedulePendingIntent(trigger)
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
      alarmManager.setExactAndAllowWhileIdle(
        AlarmManager.RTC_WAKEUP,
        trigger.scheduledAtMs,
        pendingIntent,
      )
    } else {
      alarmManager.setExact(
        AlarmManager.RTC_WAKEUP,
        trigger.scheduledAtMs,
        pendingIntent,
      )
    }
  }

  override fun scheduleInexact(trigger: PlanBoundaryTrigger) {
    val alarmManager = requireAlarmManager()
    val pendingIntent = buildSchedulePendingIntent(trigger)
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
      alarmManager.setAndAllowWhileIdle(
        AlarmManager.RTC_WAKEUP,
        trigger.scheduledAtMs,
        pendingIntent,
      )
    } else {
      alarmManager.set(
        AlarmManager.RTC_WAKEUP,
        trigger.scheduledAtMs,
        pendingIntent,
      )
    }
  }

  override fun cancel(planGeneration: Long, segmentIndex: Int): Boolean {
    val intent = buildIdentityIntent(planGeneration, segmentIndex)
    val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
      PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE
    } else {
      PendingIntent.FLAG_NO_CREATE
    }
    val pendingIntent = PendingIntent.getBroadcast(
      appContext,
      PlanAlarmConstants.BOUNDARY_REQUEST_CODE,
      intent,
      flags,
    ) ?: return false

    val alarmManager = appContext.getSystemService(Context.ALARM_SERVICE) as? AlarmManager
      ?: throw IllegalStateException("AlarmManager service unavailable")
    alarmManager.cancel(pendingIntent)
    pendingIntent.cancel()
    return true
  }

  private fun requireAlarmManager(): AlarmManager =
    appContext.getSystemService(Context.ALARM_SERVICE) as? AlarmManager
      ?: throw IllegalStateException("AlarmManager service unavailable")

  private fun buildIdentityIntent(planGeneration: Long, segmentIndex: Int): Intent =
    Intent(appContext, PlanBoundaryReceiver::class.java).apply {
      action = PlanAlarmConstants.ACTION_PLAN_BOUNDARY
      data = Uri.parse(PlanAlarmConstants.buildBoundaryUriString(planGeneration, segmentIndex))
    }

  private fun buildSchedulePendingIntent(trigger: PlanBoundaryTrigger): PendingIntent {
    val intent = buildIdentityIntent(trigger.planGeneration, trigger.segmentIndex).apply {
      putExtra(PlanAlarmConstants.EXTRA_PLAN_ID, trigger.planId)
      putExtra(PlanAlarmConstants.EXTRA_PLAN_GENERATION, trigger.planGeneration)
      putExtra(PlanAlarmConstants.EXTRA_SEGMENT_ID, trigger.segmentId)
      putExtra(PlanAlarmConstants.EXTRA_SEGMENT_INDEX, trigger.segmentIndex)
      putExtra(PlanAlarmConstants.EXTRA_EXPECTED_MODE, trigger.expectedMode.id)
      putExtra(PlanAlarmConstants.EXTRA_EXPECTED_CYCLE_COUNT, trigger.expectedCycleCount)
      putExtra(PlanAlarmConstants.EXTRA_SCHEDULED_AT_MS, trigger.scheduledAtMs)
    }
    val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
      PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
    } else {
      PendingIntent.FLAG_UPDATE_CURRENT
    }
    return PendingIntent.getBroadcast(
      appContext,
      PlanAlarmConstants.BOUNDARY_REQUEST_CODE,
      intent,
      flags,
    )
  }
}

/**
 * Single-boundary alarm scheduler for installed [TransitionPlan] segments.
 *
 * Guarantees:
 * - Schedules ONLY the single next segment boundary (`segment.endMs`), never all segments.
 * - Uses `setExactAndAllowWhileIdle` when permitted; degrades cleanly to
 *   `setAndAllowWhileIdle` on API 31+ when exact-alarm permission is denied or revoked.
 * - Never swallows scheduling errors or pretends an unscheduled alarm succeeded.
 * - Keeps zero separate persisted state; [InstalledPlanStore.activeAlarmArmed]
 *   remains the single source of truth via [BackgroundExecutionCoordinator].
 */
class PlanAlarmScheduler(
  private val gateway: AlarmManagerGateway,
) {
  fun canScheduleExactAlarms(): Boolean = gateway.canScheduleExactAlarms()

  fun scheduleSegment(
    plan: TransitionPlan,
    segment: TransitionSegment,
  ): AlarmScheduleResult {
    val trigger = PlanBoundaryTrigger(
      planId = plan.planId,
      planGeneration = plan.planGeneration,
      segmentId = segment.segmentId,
      segmentIndex = segment.segmentIndex,
      expectedMode = segment.mode,
      expectedCycleCount = segment.cycleCount,
      scheduledAtMs = segment.endMs,
    )

    if (gateway.canScheduleExactAlarms()) {
      try {
        gateway.scheduleExact(trigger)
        return AlarmScheduleResult.Scheduled(
          mode = AlarmScheduleMode.EXACT,
          planGeneration = trigger.planGeneration,
          segmentIndex = trigger.segmentIndex,
          triggerAtMs = trigger.scheduledAtMs,
        )
      } catch (_: SecurityException) {
        // Exact-alarm permission revoked between check and schedule call; fall through to inexact.
      } catch (e: Exception) {
        return AlarmScheduleResult.Failure(
          errorCode = "ALARM_SCHEDULE_FAILED",
          message = e.message ?: "Failed to schedule exact boundary alarm",
        )
      }
    }

    return try {
      gateway.scheduleInexact(trigger)
      AlarmScheduleResult.Scheduled(
        mode = AlarmScheduleMode.INEXACT,
        planGeneration = trigger.planGeneration,
        segmentIndex = trigger.segmentIndex,
        triggerAtMs = trigger.scheduledAtMs,
      )
    } catch (e: SecurityException) {
      AlarmScheduleResult.Failure(
        errorCode = "ALARM_SCHEDULE_SECURITY_ERROR",
        message = e.message ?: "Alarm scheduling denied by OS",
      )
    } catch (e: Exception) {
      AlarmScheduleResult.Failure(
        errorCode = "ALARM_SCHEDULE_FAILED",
        message = e.message ?: "Failed to schedule boundary alarm",
      )
    }
  }

  fun cancelSegment(planGeneration: Long, segmentIndex: Int): AlarmCancelResult {
    if (planGeneration < 0L || segmentIndex < 0) {
      return AlarmCancelResult.Cancelled(found = false)
    }
    return try {
      val found = gateway.cancel(planGeneration, segmentIndex)
      AlarmCancelResult.Cancelled(found = found)
    } catch (e: Exception) {
      AlarmCancelResult.Failure(
        errorCode = "ALARM_CANCEL_FAILED",
        message = e.message ?: "Failed to cancel boundary alarm",
      )
    }
  }
}
