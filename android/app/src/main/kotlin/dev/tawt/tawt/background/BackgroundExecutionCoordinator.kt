package dev.tawt.tawt.background

import android.content.Context
import java.io.File
import java.util.concurrent.locks.ReentrantLock

/**
 * Single process-wide serialization boundary around [NativeEventJournalStore]
 * and [InstalledPlanStore].
 *
 * Owns the shared fair [ReentrantLock] so all journal mutations, reads,
 * acknowledgements, bounds registrations, and plan install/cancel operations
 * cannot race with one another.
 *
 * Intentionally does NOT implement timer transitions, task accounting, alarms,
 * foreground services, or notifications.
 */
class BackgroundExecutionCoordinator(
  private val store: NativeEventJournalStore,
  private val planStore: InstalledPlanStore? = null,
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

  /** Forces a fresh disk load and validation of `installed_plan.v1.json` under the shared lock. */
  fun loadInstalledPlan(): InstalledPlanStatus = withLock {
    requirePlanStore().load()
  }

  /** Returns current installed-plan status under the shared lock. */
  fun getInstalledPlanStatus(): InstalledPlanStatus = withLock {
    requirePlanStore().getStatus()
  }

  /** Returns the validated [InstalledPlanSnapshot] under the shared lock. */
  fun getInstalledPlanSnapshot(): InstalledPlanSnapshot = withLock {
    requirePlanStore().getSnapshot()
  }

  /**
   * Strictly validates and installs [planJson] under the shared fair lock and
   * clear-journal barrier:
   * 1. Proves the event journal is `HEALTHY` and empty.
   * 2. Proves `installed_plan.v1.json` is healthy and writable.
   * 3. Strictly decodes and validates [planJson].
   * 4. Rejects stale/conflicting generations via [InstalledPlanStore.validateInstall].
   * 5. Registers `(planId, planGeneration, lastSegmentIndex)` in the journal header.
   * 6. Atomically writes `installed_plan.v1.json`.
   *
   * Note: if step 6 encounters an I/O error after step 5 commits journal bounds,
   * `installed_plan.v1.json` remains untouched and callers must allocate a higher
   * `planGeneration` on retry.
   */
  fun installPlan(planJson: String): InstallPlanResult = runWithClearJournalBarrier {
    val activePlanStore = requirePlanStore()
    activePlanStore.assertReady()
    val plan = TransitionPlanJsonCodec.decodePlan(planJson)
    activePlanStore.validateInstall(plan)
    store.registerPlanBounds(
      planId = plan.planId,
      planGeneration = plan.planGeneration,
      finalSegmentIndex = plan.segments.lastIndex,
    )
    activePlanStore.installValidatedPlan(plan)
  }

  /**
   * Cancels the active plan (or advances the inactive cancellation tombstone)
   * inside the shared fair lock and clear-journal barrier.
   */
  fun cancelPlan(planGeneration: Long, reason: String): CancelPlanResult = runWithClearJournalBarrier {
    requirePlanStore().cancelPlan(planGeneration = planGeneration, reason = reason)
  }

  private fun requirePlanStore(): InstalledPlanStore {
    return planStore ?: throw InstalledPlanException(
      PlanErrorCode.PLAN_STORAGE_IO_ERROR,
      "Installed plan store is not configured",
      health = InstalledPlanHealth.IO_ERROR,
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
     * `context.applicationContext.noBackupFilesDir/tawt_bg/{event_journal.v1.json, installed_plan.v1.json}`.
     *
     * Always uses `applicationContext` so no `Activity` reference is retained.
     */
    fun getInstance(context: Context): BackgroundExecutionCoordinator {
      sharedInstance?.let { return it }
      return synchronized(this) {
        sharedInstance ?: run {
          val appContext = context.applicationContext
          val journalFileIO = AtomicJournalFileIO.forAndroid(appContext)
          val store = NativeEventJournalStore(journalFileIO)
          val bgDir = File(appContext.noBackupFilesDir, InstalledPlanConstants.STORAGE_DIR_NAME)
          val planFileIO = AtomicJournalFileIO(
            directory = bgDir,
            fileName = InstalledPlanConstants.PLAN_FILE_NAME,
            fileOps = AndroidAtomicFileOps(),
          )
          val planStore = InstalledPlanStore(planFileIO)
          BackgroundExecutionCoordinator(store, planStore).also { sharedInstance = it }
        }
      }
    }
  }
}
