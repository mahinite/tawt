package dev.tawt.tawt.background

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** Validated immutable payload carried by a Stage D5 notification action [Intent]. */
data class NotificationActionTrigger(
  val action: NotificationAction,
  val planId: String,
  val planGeneration: Long,
  val segmentIndex: Int,
)

/**
 * Pure-Kotlin action parser & validator shared between [NotificationActionReceiver]
 * and JVM unit tests.
 */
object NotificationActionRouter {
  fun parseIntent(intent: Intent?): NotificationActionTrigger? {
    if (intent == null) return null
    val action = NotificationAction.tryFromIntentAction(intent.action) ?: return null
    val extras = intent.extras ?: return null
    val planId = extras.getString(TimerNotificationConstants.EXTRA_PLAN_ID) ?: return null
    if (!extras.containsKey(TimerNotificationConstants.EXTRA_PLAN_GENERATION)) return null
    val planGeneration = extras.getLong(TimerNotificationConstants.EXTRA_PLAN_GENERATION, -1L)
    if (!extras.containsKey(TimerNotificationConstants.EXTRA_SEGMENT_INDEX)) return null
    val segmentIndex = extras.getInt(TimerNotificationConstants.EXTRA_SEGMENT_INDEX, -1)
    return validate(action, planId, planGeneration, segmentIndex)
  }

  fun validate(
    action: NotificationAction,
    planId: String,
    planGeneration: Long,
    segmentIndex: Int,
  ): NotificationActionTrigger? {
    if (validateId(planId, TimerNotificationConstants.EXTRA_PLAN_ID) != null) return null
    if (planGeneration < 0L) return null
    if (segmentIndex !in 0..InstalledPlanConstants.MAX_SEGMENT_INDEX) return null
    return NotificationActionTrigger(
      action = action,
      planId = planId,
      planGeneration = planGeneration,
      segmentIndex = segmentIndex,
    )
  }
}

/**
 * Internal Stage D5 [BroadcastReceiver] routing notification shade actions
 * (**Pause**, **Stop**, plus reserved future **Skip** / Stage D6 **Dismiss**).
 *
 * Delegates all state mutation to [BackgroundExecutionCoordinator] off the
 * main thread via [BroadcastAsyncRunner] (`goAsync()` with bounded timeout).
 */
class NotificationActionReceiver : BroadcastReceiver() {
  override fun onReceive(context: Context, intent: Intent?) {
    val trigger = NotificationActionRouter.parseIntent(intent) ?: return
    val appContext = context.applicationContext
    val nowMs = System.currentTimeMillis()
    BroadcastAsyncRunner.run(this) {
      val coordinator = BackgroundExecutionCoordinator.getInstance(appContext)
      coordinator.handleNotificationAction(
        action = trigger.action,
        expectedPlanId = trigger.planId,
        expectedPlanGeneration = trigger.planGeneration,
        nowMs = nowMs,
      )
    }
  }
}
