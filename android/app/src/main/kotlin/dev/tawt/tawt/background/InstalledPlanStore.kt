package dev.tawt.tawt.background

import java.io.IOException

/**
 * Durable single-snapshot store for `noBackupFilesDir/tawt_bg/installed_plan.v1.json`.
 *
 * Thread-safety note: this store does not own a lock. Callers serialize all
 * access through [BackgroundExecutionCoordinator]'s single fair `ReentrantLock`
 * so journal bounds registration and plan install/cancel transitions execute
 * atomically inside the clear-journal barrier.
 *
 * Failure guarantees:
 * - Missing file initializes a healthy inactive snapshot (`highestPlanGeneration = -1`).
 * - Corrupt, malformed, oversized, invalid-UTF-8, or unsupported-version files
 *   remain untouched on disk and fail closed as [InstalledPlanHealth.CORRUPT].
 * - Failed writes never mutate committed in-memory state; post-rename I/O errors
 *   invalidate cache so disk stays authoritative on the next operation.
 */
class InstalledPlanStore(
  private val fileIO: AtomicJournalFileIO,
) {
  private var loaded: Boolean = false
  private var snapshot: InstalledPlanSnapshot = InstalledPlanSnapshot.empty()
  private var health: InstalledPlanHealth = InstalledPlanHealth.HEALTHY
  private var fileSizeBytes: Long = 0L
  private var lastErrorCode: PlanErrorCode? = null
  private var lastErrorMessage: String? = null

  /**
   * Forces a fresh disk load and strict validation, returning status without
   * throwing on corrupt or unreadable storage.
   */
  fun load(): InstalledPlanStatus {
    reloadFromDisk()
    return buildStatus()
  }

  /** Returns current installed-plan health, cursor metadata, and diagnostics. */
  fun getStatus(): InstalledPlanStatus {
    ensureLoaded()
    return buildStatus()
  }

  /**
   * Returns the validated in-memory [InstalledPlanSnapshot], or throws
   * [InstalledPlanException] if storage is corrupt or unreadable.
   */
  fun getSnapshot(): InstalledPlanSnapshot {
    ensureLoaded()
    assertReadableAndValid()
    return snapshot
  }

  /**
   * Verifies that storage is loaded, healthy, and writable before performing
   * paired mutations (such as journal bounds registration).
   */
  fun assertReady() {
    ensureLoaded()
    assertReadableAndValid()
  }

  /**
   * Validates that [plan] can safely replace the currently stored snapshot
   * without mutating disk or in-memory state.
   */
  fun validateInstall(plan: TransitionPlan) {
    ensureLoaded()
    assertReadableAndValid()
    plan.validate()?.let { reason ->
      throw InstalledPlanException(PlanErrorCode.INVALID_PLAN, reason)
    }

    val highestGen = snapshot.highestPlanGeneration
    if (highestGen != InstalledPlanConstants.NO_PLAN_GENERATION) {
      if (plan.planGeneration < highestGen) {
        throw InstalledPlanException(
          PlanErrorCode.PLAN_STALE_GENERATION,
          "Cannot install stale planGeneration ${plan.planGeneration} < highestPlanGeneration $highestGen",
        )
      }
      if (plan.planGeneration == highestGen) {
        if (snapshot.active && snapshot.plan?.planId != plan.planId) {
          throw InstalledPlanException(
            PlanErrorCode.PLAN_GENERATION_CONFLICT,
            "Conflicting planId '${plan.planId}' for planGeneration ${plan.planGeneration}",
          )
        }
        throw InstalledPlanException(
          PlanErrorCode.PLAN_STALE_GENERATION,
          "planGeneration ${plan.planGeneration} has already been installed or cancelled",
        )
      }
    }
  }

  /**
   * Atomically persists [plan] as the active installed plan with
   * `currentSegmentIndex = 0` and `activeAlarmArmed = false` (D4 owns alarms).
   */
  fun installValidatedPlan(plan: TransitionPlan): InstallPlanResult {
    validateInstall(plan)
    val candidate = InstalledPlanSnapshot(
      schemaVersion = InstalledPlanConstants.SCHEMA_VERSION,
      active = true,
      plan = plan,
      currentSegmentIndex = 0,
      highestPlanGeneration = plan.planGeneration,
      activeAlarmArmed = false,
    )
    val encoded = TransitionPlanJsonCodec.encodeSnapshotBytes(candidate)
    commitSnapshot(candidate, encoded)
    return InstallPlanResult(
      installed = true,
      status = buildStatus(),
    )
  }

  /**
   * Marks the active plan inactive (or advances the cancellation tombstone when
   * already inactive and [planGeneration] exceeds `highestPlanGeneration`).
   *
   * Rejects cancelling an active plan with a strictly older [planGeneration].
   */
  fun cancelPlan(planGeneration: Long, reason: String): CancelPlanResult {
    if (planGeneration < 0L) {
      throw InstalledPlanException(
        PlanErrorCode.INVALID_ARGUMENT,
        "planGeneration must be non-negative, got $planGeneration",
      )
    }
    validateReason(reason)?.let { error ->
      throw InstalledPlanException(PlanErrorCode.INVALID_ARGUMENT, error)
    }

    ensureLoaded()
    assertReadableAndValid()

    if (snapshot.active) {
      val activePlan = snapshot.plan!!
      if (planGeneration < activePlan.planGeneration) {
        throw InstalledPlanException(
          PlanErrorCode.PLAN_STALE_GENERATION,
          "Cannot cancel active planGeneration ${activePlan.planGeneration} using older generation $planGeneration",
        )
      }
      val nextHighest = maxOf(snapshot.highestPlanGeneration, planGeneration)
      val candidate = InstalledPlanSnapshot(
        schemaVersion = InstalledPlanConstants.SCHEMA_VERSION,
        active = false,
        plan = null,
        currentSegmentIndex = InstalledPlanConstants.NO_SEGMENT_INDEX,
        highestPlanGeneration = nextHighest,
        activeAlarmArmed = false,
      )
      val encoded = TransitionPlanJsonCodec.encodeSnapshotBytes(candidate)
      commitSnapshot(candidate, encoded)
      return CancelPlanResult(
        cancelled = true,
        wasActive = true,
        reason = reason,
        status = buildStatus(),
      )
    }

    if (planGeneration > snapshot.highestPlanGeneration) {
      val candidate = InstalledPlanSnapshot(
        schemaVersion = InstalledPlanConstants.SCHEMA_VERSION,
        active = false,
        plan = null,
        currentSegmentIndex = InstalledPlanConstants.NO_SEGMENT_INDEX,
        highestPlanGeneration = planGeneration,
        activeAlarmArmed = false,
      )
      val encoded = TransitionPlanJsonCodec.encodeSnapshotBytes(candidate)
      commitSnapshot(candidate, encoded)
      return CancelPlanResult(
        cancelled = true,
        wasActive = false,
        reason = reason,
        status = buildStatus(),
      )
    }

    return CancelPlanResult(
      cancelled = false,
      wasActive = false,
      reason = reason,
      status = buildStatus(),
    )
  }

  /**
   * Updates `activeAlarmArmed` for the currently active plan matching
   * ([expectedPlanId], [expectedPlanGeneration], [expectedSegmentIndex]).
   *
   * Returns `true` if persisted, or `false` when the stored snapshot no longer
   * matches (already cancelled, replaced, or advanced). Fails closed on corrupt
   * or unreadable storage.
   */
  fun setActiveAlarmArmed(
    expectedPlanId: String,
    expectedPlanGeneration: Long,
    expectedSegmentIndex: Int,
    armed: Boolean,
  ): Boolean {
    ensureLoaded()
    assertReadableAndValid()

    if (!snapshot.active) return false
    val activePlan = snapshot.plan ?: return false
    if (activePlan.planId != expectedPlanId ||
      activePlan.planGeneration != expectedPlanGeneration ||
      snapshot.currentSegmentIndex != expectedSegmentIndex
    ) {
      return false
    }
    if (snapshot.activeAlarmArmed == armed) {
      return true
    }

    val candidate = snapshot.copy(activeAlarmArmed = armed)
    val encoded = TransitionPlanJsonCodec.encodeSnapshotBytes(candidate)
    commitSnapshot(candidate, encoded)
    return true
  }

  /**
   * Atomically advances the active plan cursor from [fromSegmentIndex] to
   * [toSegmentIndex] with `activeAlarmArmed = false` so callers persist the
   * cursor transition before attempting to arm the next boundary alarm.
   *
   * Returns `true` if advanced, or `false` if the snapshot no longer matches
   * the expected active plan/cursor.
   */
  fun advanceToSegment(
    expectedPlanId: String,
    expectedPlanGeneration: Long,
    fromSegmentIndex: Int,
    toSegmentIndex: Int,
  ): Boolean {
    ensureLoaded()
    assertReadableAndValid()

    if (!snapshot.active) return false
    val activePlan = snapshot.plan ?: return false
    if (activePlan.planId != expectedPlanId ||
      activePlan.planGeneration != expectedPlanGeneration ||
      snapshot.currentSegmentIndex != fromSegmentIndex
    ) {
      return false
    }
    if (toSegmentIndex != fromSegmentIndex + 1 || toSegmentIndex !in activePlan.segments.indices) {
      throw InstalledPlanException(
        PlanErrorCode.INVALID_PLAN,
        "Cannot advance segment cursor from $fromSegmentIndex to $toSegmentIndex for '${activePlan.planId}'",
      )
    }

    val candidate = snapshot.copy(
      currentSegmentIndex = toSegmentIndex,
      activeAlarmArmed = false,
    )
    val encoded = TransitionPlanJsonCodec.encodeSnapshotBytes(candidate)
    commitSnapshot(candidate, encoded)
    return true
  }

  /**
   * Marks the active plan inactive (preserving `highestPlanGeneration` and
   * setting `activeAlarmArmed = false`) only when it matches
   * ([expectedPlanId], [expectedPlanGeneration]).
   *
   * Returns `true` if deactivated, or `false` if no matching active plan exists.
   */
  fun deactivatePlanIfMatching(
    expectedPlanId: String,
    expectedPlanGeneration: Long,
  ): Boolean {
    ensureLoaded()
    assertReadableAndValid()

    if (!snapshot.active) return false
    val activePlan = snapshot.plan ?: return false
    if (activePlan.planId != expectedPlanId ||
      activePlan.planGeneration != expectedPlanGeneration
    ) {
      return false
    }

    val candidate = InstalledPlanSnapshot(
      schemaVersion = InstalledPlanConstants.SCHEMA_VERSION,
      active = false,
      plan = null,
      currentSegmentIndex = InstalledPlanConstants.NO_SEGMENT_INDEX,
      highestPlanGeneration = maxOf(snapshot.highestPlanGeneration, expectedPlanGeneration),
      activeAlarmArmed = false,
    )
    val encoded = TransitionPlanJsonCodec.encodeSnapshotBytes(candidate)
    commitSnapshot(candidate, encoded)
    return true
  }

  private fun ensureLoaded() {
    if (!loaded) {
      reloadFromDisk()
    }
  }

  private fun reloadFromDisk() {
    // Preserve an already-detected CORRUPT state without silently clearing it.
    if (loaded && health == InstalledPlanHealth.CORRUPT) {
      return
    }

    val bytes = try {
      fileIO.readBytes()
    } catch (e: IOException) {
      loaded = false
      health = InstalledPlanHealth.IO_ERROR
      lastErrorCode = PlanErrorCode.PLAN_STORAGE_IO_ERROR
      lastErrorMessage = e.message ?: "Failed to read installed plan file"
      return
    }

    if (bytes == null) {
      snapshot = InstalledPlanSnapshot.empty()
      fileSizeBytes = 0L
      health = InstalledPlanHealth.HEALTHY
      lastErrorCode = null
      lastErrorMessage = null
      loaded = true
      return
    }

    val reportedSize = try {
      val onDisk = fileIO.fileSizeBytes()
      if (onDisk > 0L) onDisk else bytes.size.toLong()
    } catch (_: IOException) {
      bytes.size.toLong()
    }

    try {
      val decoded = TransitionPlanJsonCodec.decodeSnapshotBytes(bytes)
      snapshot = decoded
      fileSizeBytes = reportedSize
      health = InstalledPlanHealth.HEALTHY
      lastErrorCode = null
      lastErrorMessage = null
      loaded = true
    } catch (e: InstalledPlanException) {
      // Keep the corrupt file untouched on disk and fail closed.
      loaded = true
      fileSizeBytes = reportedSize
      health = InstalledPlanHealth.CORRUPT
      lastErrorCode = PlanErrorCode.PLAN_STORAGE_CORRUPT
      lastErrorMessage = e.message
    }
  }

  private fun assertReadableAndValid() {
    when (health) {
      InstalledPlanHealth.CORRUPT -> {
        throw InstalledPlanException(
          PlanErrorCode.PLAN_STORAGE_CORRUPT,
          lastErrorMessage ?: "Installed plan storage is corrupt",
          health = InstalledPlanHealth.CORRUPT,
        )
      }
      InstalledPlanHealth.IO_ERROR -> {
        throw InstalledPlanException(
          PlanErrorCode.PLAN_STORAGE_IO_ERROR,
          lastErrorMessage ?: "Installed plan storage encountered an I/O error",
          health = InstalledPlanHealth.IO_ERROR,
        )
      }
      InstalledPlanHealth.HEALTHY -> {
        snapshot.validate()?.let { reason ->
          health = InstalledPlanHealth.CORRUPT
          lastErrorCode = PlanErrorCode.PLAN_STORAGE_CORRUPT
          lastErrorMessage = reason
          throw InstalledPlanException(
            PlanErrorCode.PLAN_STORAGE_CORRUPT,
            reason,
            health = InstalledPlanHealth.CORRUPT,
          )
        }
      }
    }
  }

  private fun commitSnapshot(candidate: InstalledPlanSnapshot, encodedBytes: ByteArray) {
    try {
      fileIO.writeAtomic(encodedBytes)
    } catch (e: NativeJournalException) {
      throw InstalledPlanException(
        PlanErrorCode.PLAN_TOO_LARGE,
        e.message,
        health = health,
        cause = e,
      )
    } catch (e: IOException) {
      // Do not mutate committed in-memory snapshot; reload from disk on next call.
      loaded = false
      health = InstalledPlanHealth.IO_ERROR
      lastErrorCode = PlanErrorCode.PLAN_STORAGE_IO_ERROR
      lastErrorMessage = e.message ?: "Failed to write installed plan file"
      throw InstalledPlanException(
        PlanErrorCode.PLAN_STORAGE_IO_ERROR,
        lastErrorMessage!!,
        health = InstalledPlanHealth.IO_ERROR,
        cause = e,
      )
    }

    snapshot = candidate
    fileSizeBytes = encodedBytes.size.toLong()
    health = InstalledPlanHealth.HEALTHY
    lastErrorCode = null
    lastErrorMessage = null
    loaded = true
  }

  private fun buildStatus(): InstalledPlanStatus {
    return when (health) {
      InstalledPlanHealth.HEALTHY -> {
        val activePlan = snapshot.plan
        InstalledPlanStatus(
          health = health,
          active = snapshot.active,
          planId = activePlan?.planId,
          planGeneration = activePlan?.planGeneration,
          currentSegmentIndex = if (snapshot.active) snapshot.currentSegmentIndex else null,
          segmentCount = activePlan?.segments?.size,
          highestPlanGeneration = snapshot.highestPlanGeneration,
          activeAlarmArmed = snapshot.activeAlarmArmed,
          fileSizeBytes = fileSizeBytes,
        )
      }
      InstalledPlanHealth.CORRUPT, InstalledPlanHealth.IO_ERROR -> InstalledPlanStatus(
        health = health,
        active = false,
        planId = null,
        planGeneration = null,
        currentSegmentIndex = null,
        segmentCount = null,
        highestPlanGeneration = null,
        activeAlarmArmed = false,
        fileSizeBytes = fileSizeBytes,
        errorCode = lastErrorCode,
        errorMessage = lastErrorMessage,
      )
    }
  }

  private fun validateReason(reason: String): String? {
    if (reason.isBlank()) {
      return "reason must be non-blank"
    }
    if (reason != reason.trim()) {
      return "reason must not have leading or trailing whitespace"
    }
    if (reason.length > InstalledPlanConstants.MAX_REASON_LENGTH) {
      return "reason length (${reason.length}) exceeds max (${InstalledPlanConstants.MAX_REASON_LENGTH})"
    }
    return null
  }
}
