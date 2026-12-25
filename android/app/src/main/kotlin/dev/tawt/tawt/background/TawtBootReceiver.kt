package dev.tawt.tawt.background

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * Internal Stage D4 receiver for device reboot and package-replacement broadcasts.
 *
 * Guarantees conservative recovery:
 * - Unconditionally cancels legacy notification ID `1001`.
 * - Cancels any leftover Stage D4 alarm and marks active plans inactive
 *   (preserving `highestPlanGeneration`).
 * - Records `interruptedByReboot` tagged with `(planId, planGeneration)` ONLY
 *   when an active plan existed.
 * - Never auto-resumes a timer or schedules future alarms after reboot.
 */
class TawtBootReceiver : BroadcastReceiver() {
  override fun onReceive(context: Context, intent: Intent?) {
    val action = intent?.action ?: return
    if (action !in SUPPORTED_ACTIONS) {
      return
    }
    val appContext = context.applicationContext
    val nowMs = System.currentTimeMillis()
    BroadcastAsyncRunner.run(this) {
      val coordinator = BackgroundExecutionCoordinator.getInstance(appContext)
      coordinator.handleBootRecovery(nowMs = nowMs)
    }
  }

  companion object {
    val SUPPORTED_ACTIONS: Set<String> = setOf(
      Intent.ACTION_BOOT_COMPLETED,
      Intent.ACTION_MY_PACKAGE_REPLACED,
      PlanAlarmConstants.ACTION_QUICKBOOT_POWERON,
      PlanAlarmConstants.ACTION_HTC_QUICKBOOT_POWERON,
    )
  }
}
