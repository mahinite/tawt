package dev.tawt.tawt.background

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Shared bounded `goAsync()` executor for Stage D4 broadcast receivers.
 *
 * Keeps all coordinator/disk I/O off the main thread while guaranteeing
 * `PendingResult.finish()` runs exactly once within [PlanAlarmConstants.RECEIVER_TIMEOUT_MS].
 */
internal object BroadcastAsyncRunner {
  private val workerExecutor = Executors.newSingleThreadExecutor { runnable ->
    Thread(runnable, "tawt-bg-receiver").apply { isDaemon = true }
  }
  private val timeoutExecutor: ScheduledExecutorService =
    Executors.newSingleThreadScheduledExecutor { runnable ->
      Thread(runnable, "tawt-bg-receiver-timeout").apply { isDaemon = true }
    }

  fun run(receiver: BroadcastReceiver, work: () -> Unit) {
    val pendingResult = receiver.goAsync() ?: return
    val finished = AtomicBoolean(false)
    val finishOnce = {
      if (finished.compareAndSet(false, true)) {
        try {
          pendingResult.finish()
        } catch (_: IllegalStateException) {
          // Receiver already finalized by the OS.
        }
      }
    }

    val timeoutTask = try {
      timeoutExecutor.schedule(
        { finishOnce() },
        PlanAlarmConstants.RECEIVER_TIMEOUT_MS,
        TimeUnit.MILLISECONDS,
      )
    } catch (_: Exception) {
      null
    }

    try {
      workerExecutor.execute {
        try {
          work()
        } catch (_: Exception) {
          // Never crash the process from a background receiver.
        } finally {
          timeoutTask?.cancel(false)
          finishOnce()
        }
      }
    } catch (_: Exception) {
      timeoutTask?.cancel(false)
      finishOnce()
    }
  }
}

/**
 * Explicit internal [BroadcastReceiver] invoked by `AlarmManager` for scheduled
 * Stage D4 plan boundaries.
 *
 * Works purely in Kotlin without requiring a running Flutter isolate. All
 * validation, journal recording, segment advancement, exhaustion, and alarm
 * transitions execute inside [BackgroundExecutionCoordinator]'s fair lock.
 */
class PlanBoundaryReceiver : BroadcastReceiver() {
  override fun onReceive(context: Context, intent: Intent?) {
    val trigger = PlanAlarmConstants.parseBoundaryTrigger(intent) ?: return
    val appContext = context.applicationContext
    val nowMs = System.currentTimeMillis()
    BroadcastAsyncRunner.run(this) {
      val coordinator = BackgroundExecutionCoordinator.getInstance(appContext)
      coordinator.handleBoundary(trigger = trigger, nowMs = nowMs)
    }
  }
}
