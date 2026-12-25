package dev.tawt.tawt.background

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * Internal Stage D4 receiver for API 31+ exact-alarm permission state changes.
 *
 * When revoked mid-plan, records `alarmPermissionLost` tagged with the active
 * `(planId, planGeneration)` and re-schedules the current segment with the
 * inexact `setAndAllowWhileIdle` fallback. When granted mid-plan, upgrades the
 * active boundary alarm to `setExactAndAllowWhileIdle`.
 */
class ExactAlarmPermissionReceiver : BroadcastReceiver() {
  override fun onReceive(context: Context, intent: Intent?) {
    if (intent?.action != PlanAlarmConstants.ACTION_SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED) {
      return
    }
    val appContext = context.applicationContext
    val nowMs = System.currentTimeMillis()
    BroadcastAsyncRunner.run(this) {
      val coordinator = BackgroundExecutionCoordinator.getInstance(appContext)
      coordinator.handleExactAlarmPermissionChanged(nowMs = nowMs)
    }
  }
}
