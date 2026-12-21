package dev.tawt.tawt.background

import android.content.Context
import java.util.concurrent.locks.ReentrantLock

/**
 * Single process-wide serialization boundary around [NativeEventJournalStore].
 *
 * Owns the shared fair [ReentrantLock] so all journal mutations, reads,
 * acknowledgements, bounds registrations, and future plan install/cancel
 * operations cannot race with one another.
 *
 * Intentionally does NOT implement timer transitions, task accounting, alarms,
 * foreground services, or notifications.
 */
class BackgroundExecutionCoordinator(
  private val store: NativeEventJournalStore,
) {
  private val lock = ReentrantLock(true)

  /** Forces a fresh disk load and validation under the shared lock. */
  fun load(): JournalStatus = withLock {
    store.load()
  }

  /** Returns current journal health, sequence headers, and diagnostics. */
  fun getJournalStatus(): JournalStatus = withLock {
    store.getJournalStatus()
  }

  /** Returns all unacknowledged pending events in contiguous `eventSeq` order. */
  fun readPendingEvents(): PendingEventsBatch = withLock {
    store.readPendingEvents()
  }

  /** Returns `true` when at least one unacknowledged event remains pending. */
  fun hasPendingEvents(): Boolean = withLock {
    store.hasPendingEvents()
  }

  /**
   * Appends a single validated event atomically with its `acceptedPlanState`
   * / `recentAcceptedInterruptionIds` update.
   */
  fun appendEvent(request: EventAppendRequest): NativeEventRecord = withLock {
    store.appendEvent(request)
  }

  /**
   * Cumulatively acknowledges and prunes events through [throughEventSeq].
   * Remains permitted while [JournalHealth.FULL] so capacity can recover.
   */
  fun acknowledgeThrough(throughEventSeq: Long): AcknowledgeEventsResult = withLock {
    store.acknowledgeThrough(throughEventSeq)
  }

  /**
   * Verifies the journal is `HEALTHY` and empty without executing a callback.
   */
  fun assertClearForPlanChange() = withLock {
    store.assertClearForPlanChange()
  }

  /**
   * Executes [operation] while holding the shared fair lock ONLY after proving
   * the journal is `HEALTHY` and has zero pending events.
   *
   * Future Stage D plan install/cancel operations run inside this barrier so
   * `appendEvent` cannot interleave between the empty-journal check and the
   * plan mutation.
   */
  fun <T> runWithClearJournalBarrier(operation: () -> T): T = withLock {
    store.assertClearForPlanChange()
    operation()
  }

  /**
   * Atomically registers `(planId, planGeneration, finalSegmentIndex)` inside
   * the clear-journal barrier.
   */
  fun registerPlanBounds(
    planId: String,
    planGeneration: Long,
    finalSegmentIndex: Int,
  ): AcceptedPlanState = runWithClearJournalBarrier {
    store.registerPlanBounds(
      planId = planId,
      planGeneration = planGeneration,
      finalSegmentIndex = finalSegmentIndex,
    )
  }

  private inline fun <T> withLock(block: () -> T): T {
    lock.lock()
    try {
      return block()
    } finally {
      lock.unlock()
    }
  }

  internal fun isHeldByCurrentThread(): Boolean = lock.isHeldByCurrentThread

  companion object {
    @Volatile
    private var sharedInstance: BackgroundExecutionCoordinator? = null

    /**
     * Returns the process-wide [BackgroundExecutionCoordinator] backed by
     * `context.applicationContext.noBackupFilesDir/tawt_bg/event_journal.v1.json`.
     *
     * Always uses `applicationContext` so no `Activity` reference is retained.
     */
    fun getInstance(context: Context): BackgroundExecutionCoordinator {
      sharedInstance?.let { return it }
      return synchronized(this) {
        sharedInstance ?: run {
          val appContext = context.applicationContext
          val fileIO = AtomicJournalFileIO.forAndroid(appContext)
          val store = NativeEventJournalStore(fileIO)
          BackgroundExecutionCoordinator(store).also { sharedInstance = it }
        }
      }
    }
  }
}
