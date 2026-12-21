package dev.tawt.tawt.background

import java.io.IOException
import java.util.UUID

/**
 * Input payload for appending a new event to [NativeEventJournalStore].
 *
 * `eventSeq` is assigned exclusively by the journal inside the commit path.
 */
data class EventAppendRequest(
  val eventId: String = UUID.randomUUID().toString(),
  val type: NativeEventType,
  val planId: String? = null,
  val planGeneration: Long? = null,
  val segmentId: String? = null,
  val segmentIndex: Int? = null,
  val expectedMode: NativeTimerMode? = null,
  val expectedCycleCount: Int? = null,
  val scheduledAtMs: Long? = null,
  val occurredAtMs: Long,
)

/** Immutable batch returned by [NativeEventJournalStore.readPendingEvents]. */
data class PendingEventsBatch(
  val schemaVersion: Int = JournalConstants.SCHEMA_VERSION,
  val lastAssignedEventSeq: Long,
  val lastAckedEventSeq: Long,
  val health: JournalHealth,
  val events: List<NativeEventRecord>,
)

/** Result returned by [NativeEventJournalStore.acknowledgeThrough]. */
data class AcknowledgeEventsResult(
  val schemaVersion: Int = JournalConstants.SCHEMA_VERSION,
  val ackedThroughEventSeq: Long,
  val removedCount: Int,
  val remainingCount: Int,
  val health: JournalHealth,
)

/**
 * Durable single-snapshot native event journal store.
 *
 * Thread-safety note: this class does not own a lock. Callers in Chunk B3
 * (`BackgroundExecutionCoordinator`) serialize all access through the shared
 * fair `ReentrantLock` so journal mutations and future plan install/cancel
 * barriers execute atomically.
 *
 * Failure guarantees:
 * - Corrupt files remain untouched on disk and fail closed as [JournalHealth.CORRUPT].
 * - Failed writes never mutate in-memory committed state.
 * - Any I/O error after rename invalidates cached state so the next operation
 *   reloads authoritative truth from disk.
 */
class NativeEventJournalStore(
  private val fileIO: AtomicJournalFileIO,
) {
  private var loaded: Boolean = false
  private var snapshot: JournalSnapshot = JournalSnapshot.empty()
  private var health: JournalHealth = JournalHealth.HEALTHY
  private var fileSizeBytes: Long = 0L
  private var lastErrorCode: JournalErrorCode? = null
  private var lastErrorMessage: String? = null

  /**
   * Forces a fresh load and full validation from disk, returning the resulting
   * [JournalStatus] without throwing on corrupt or unreadable storage.
   */
  fun load(): JournalStatus {
    reloadFromDisk()
    return buildStatus()
  }

  /** Returns current journal health, counts, sequence headers, and diagnostics. */
  fun getJournalStatus(): JournalStatus {
    ensureLoaded()
    return buildStatus()
  }

  /** Returns all unacknowledged events in strictly ascending contiguous `eventSeq` order. */
  fun readPendingEvents(): PendingEventsBatch {
    ensureLoaded()
    assertReadableAndValid()
    return PendingEventsBatch(
      lastAssignedEventSeq = snapshot.lastAssignedEventSeq,
      lastAckedEventSeq = snapshot.lastAckedEventSeq,
      health = health,
      events = snapshot.events,
    )
  }

  /** Returns `true` if one or more unacknowledged events remain pending. */
  fun hasPendingEvents(): Boolean {
    return readPendingEvents().events.isNotEmpty()
  }

  /**
   * Verifies the journal is healthy and has zero pending events.
   *
   * Throws [NativeJournalException] with [JournalErrorCode.PLAN_BLOCKED_BY_PENDING_EVENTS]
   * or the active corruption/I/O error code if plan replacement must be blocked.
   */
  fun assertClearForPlanChange() {
    ensureLoaded()
    assertReadableAndValid()
    if (health == JournalHealth.FULL) {
      throw NativeJournalException(
        JournalErrorCode.JOURNAL_FULL,
        "Cannot modify plan while journal is FULL",
        health = JournalHealth.FULL,
        pendingCount = snapshot.events.size,
      )
    }
    if (snapshot.events.isNotEmpty()) {
      throw NativeJournalException(
        JournalErrorCode.PLAN_BLOCKED_BY_PENDING_EVENTS,
        "Cannot modify plan while ${snapshot.events.size} pending event(s) remain unacknowledged",
        health = health,
        pendingCount = snapshot.events.size,
      )
    }
  }

  /**
   * Registers `(planId, planGeneration, finalSegmentIndex)` atomically inside
   * the journal header. Requires a healthy, empty journal so plan replacement
   * cannot discard unacknowledged events.
   */
  fun registerPlanBounds(
    planId: String,
    planGeneration: Long,
    finalSegmentIndex: Int,
  ): AcceptedPlanState {
    assertClearForPlanChange()

    val nextPlanState = snapshot.acceptedPlanState.registerBounds(
      newPlanId = planId,
      newPlanGeneration = planGeneration,
      newFinalSegmentIndex = finalSegmentIndex,
    )
    val candidate = snapshot.copy(acceptedPlanState = nextPlanState)
    validateCandidateOrThrow(candidate)

    val encoded = StrictJsonCodec.encodeSnapshotBytes(candidate)
    commitSnapshot(candidate, encoded)
    return nextPlanState
  }

  /**
   * Validates, assigns the next monotonic `eventSeq`, updates deduplication
   * state (`acceptedPlanState` or `recentAcceptedInterruptionIds`), and
   * atomically persists the new snapshot.
   */
  fun appendEvent(request: EventAppendRequest): NativeEventRecord {
    ensureLoaded()
    assertReadableAndValid()

    if (snapshot.events.size >= JournalConstants.MAX_PENDING_EVENTS) {
      health = JournalHealth.FULL
      throw NativeJournalException(
        JournalErrorCode.JOURNAL_FULL,
        "Pending event capacity reached (${JournalConstants.MAX_PENDING_EVENTS})",
        health = JournalHealth.FULL,
        pendingCount = snapshot.events.size,
      )
    }
    if (snapshot.lastAssignedEventSeq == Long.MAX_VALUE) {
      throw NativeJournalException(
        JournalErrorCode.JOURNAL_FULL,
        "eventSeq counter has reached Long.MAX_VALUE",
        health = JournalHealth.FULL,
        pendingCount = snapshot.events.size,
      )
    }

    val nextSeq = snapshot.lastAssignedEventSeq + 1L
    val newRecord = NativeEventRecord(
      schemaVersion = JournalConstants.SCHEMA_VERSION,
      eventSeq = nextSeq,
      eventId = request.eventId,
      type = request.type,
      planId = request.planId,
      planGeneration = request.planGeneration,
      segmentId = request.segmentId,
      segmentIndex = request.segmentIndex,
      expectedMode = request.expectedMode,
      expectedCycleCount = request.expectedCycleCount,
      scheduledAtMs = request.scheduledAtMs,
      occurredAtMs = request.occurredAtMs,
    )

    newRecord.validate()?.let {
      throw NativeJournalException(JournalErrorCode.INVALID_ARGUMENT, it)
    }

    if (snapshot.events.any { it.eventId == newRecord.eventId }) {
      throw NativeJournalException(
        JournalErrorCode.DUPLICATE_EVENT_ID,
        "Pending event with eventId '${newRecord.eventId}' already exists",
        health = health,
        pendingCount = snapshot.events.size,
      )
    }

    if (!newRecord.type.isDeterministicPlanEvent &&
      snapshot.recentAcceptedInterruptionIds.contains(newRecord.eventId)
    ) {
      throw NativeJournalException(
        JournalErrorCode.DUPLICATE_EVENT,
        "Interruption eventId '${newRecord.eventId}' was already accepted recently",
        health = health,
        pendingCount = snapshot.events.size,
      )
    }

    val nextAcceptedPlanState = snapshot.acceptedPlanState.applyEvent(newRecord)
    val nextInterruptionIds = if (newRecord.type.isDeterministicPlanEvent) {
      snapshot.recentAcceptedInterruptionIds
    } else {
      val updated = ArrayList<String>(snapshot.recentAcceptedInterruptionIds.size + 1)
      updated.addAll(snapshot.recentAcceptedInterruptionIds)
      updated.add(newRecord.eventId)
      if (updated.size > JournalConstants.MAX_RECENT_INTERRUPTION_IDS) {
        updated.removeAt(0)
      }
      updated
    }

    val nextEvents = ArrayList<NativeEventRecord>(snapshot.events.size + 1)
    nextEvents.addAll(snapshot.events)
    nextEvents.add(newRecord)

    val candidate = snapshot.copy(
      lastAssignedEventSeq = nextSeq,
      acceptedPlanState = nextAcceptedPlanState,
      recentAcceptedInterruptionIds = nextInterruptionIds,
      events = nextEvents,
    )
    validateCandidateOrThrow(candidate)

    val encoded = StrictJsonCodec.encodeSnapshotBytes(candidate)
    commitSnapshot(candidate, encoded)
    return newRecord
  }

  /**
   * Cumulatively acknowledges and removes all pending events with
   * `eventSeq <= throughEventSeq`, preserving `lastAssignedEventSeq`,
   * `acceptedPlanState`, and `recentAcceptedInterruptionIds`.
   *
   * Stale acknowledgements (`throughEventSeq <= lastAckedEventSeq`) perform
   * zero disk writes. Remains allowed while [JournalHealth.FULL].
   */
  fun acknowledgeThrough(throughEventSeq: Long): AcknowledgeEventsResult {
    if (throughEventSeq < 0L) {
      throw NativeJournalException(
        JournalErrorCode.INVALID_ARGUMENT,
        "throughEventSeq must be non-negative, got $throughEventSeq",
      )
    }

    ensureLoaded()
    assertReadableAndValid()

    if (throughEventSeq > snapshot.lastAssignedEventSeq) {
      throw NativeJournalException(
        JournalErrorCode.INVALID_ACK_SEQUENCE,
        "throughEventSeq ($throughEventSeq) exceeds lastAssignedEventSeq (${snapshot.lastAssignedEventSeq})",
        health = health,
        pendingCount = snapshot.events.size,
      )
    }

    if (throughEventSeq <= snapshot.lastAckedEventSeq) {
      return AcknowledgeEventsResult(
        ackedThroughEventSeq = snapshot.lastAckedEventSeq,
        removedCount = 0,
        remainingCount = snapshot.events.size,
        health = health,
      )
    }

    val remaining = snapshot.events.filter { it.eventSeq > throughEventSeq }
    val removedCount = snapshot.events.size - remaining.size

    val candidate = snapshot.copy(
      lastAckedEventSeq = throughEventSeq,
      events = remaining,
    )
    validateCandidateOrThrow(candidate)

    val encoded = StrictJsonCodec.encodeSnapshotBytes(candidate)
    commitSnapshot(candidate, encoded)

    return AcknowledgeEventsResult(
      ackedThroughEventSeq = snapshot.lastAckedEventSeq,
      removedCount = removedCount,
      remainingCount = snapshot.events.size,
      health = health,
    )
  }

  private fun ensureLoaded() {
    if (!loaded || health == JournalHealth.IO_ERROR) {
      reloadFromDisk()
    }
  }

  private fun reloadFromDisk() {
    // Preserve an already-detected CORRUPT state without silently clearing it.
    if (loaded && health == JournalHealth.CORRUPT) {
      return
    }

    val bytes = try {
      fileIO.readBytes()
    } catch (e: IOException) {
      loaded = false
      health = JournalHealth.IO_ERROR
      lastErrorCode = JournalErrorCode.JOURNAL_IO_ERROR
      lastErrorMessage = e.message ?: "Failed to read native event journal"
      return
    }

    if (bytes == null) {
      snapshot = JournalSnapshot.empty()
      fileSizeBytes = 0L
      health = JournalHealth.HEALTHY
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
      val decoded = StrictJsonCodec.decodeSnapshotBytes(bytes)
      snapshot = decoded
      fileSizeBytes = reportedSize
      health = computeWritableHealth(decoded, bytes.size)
      lastErrorCode = null
      lastErrorMessage = null
      loaded = true
    } catch (e: NativeJournalException) {
      // Keep the corrupt file intact on disk and fail closed.
      loaded = true
      fileSizeBytes = reportedSize
      health = JournalHealth.CORRUPT
      lastErrorCode = JournalErrorCode.JOURNAL_CORRUPT
      lastErrorMessage = e.message
    }
  }

  private fun assertReadableAndValid() {
    when (health) {
      JournalHealth.CORRUPT -> {
        throw NativeJournalException(
          JournalErrorCode.JOURNAL_CORRUPT,
          lastErrorMessage ?: "Native event journal is corrupt",
          health = JournalHealth.CORRUPT,
        )
      }
      JournalHealth.IO_ERROR -> {
        throw NativeJournalException(
          JournalErrorCode.JOURNAL_IO_ERROR,
          lastErrorMessage ?: "Native event journal encountered an I/O error",
          health = JournalHealth.IO_ERROR,
        )
      }
      JournalHealth.HEALTHY, JournalHealth.FULL -> {
        snapshot.validate()?.let { reason ->
          health = JournalHealth.CORRUPT
          lastErrorCode = JournalErrorCode.JOURNAL_CORRUPT
          lastErrorMessage = reason
          throw NativeJournalException(
            JournalErrorCode.JOURNAL_CORRUPT,
            reason,
            health = JournalHealth.CORRUPT,
          )
        }
      }
    }
  }

  private fun validateCandidateOrThrow(candidate: JournalSnapshot) {
    candidate.validate()?.let { reason ->
      throw NativeJournalException(
        JournalErrorCode.JOURNAL_CORRUPT,
        "Candidate snapshot failed validation: $reason",
        health = JournalHealth.CORRUPT,
      )
    }
  }

  private fun commitSnapshot(candidate: JournalSnapshot, encodedBytes: ByteArray) {
    try {
      fileIO.writeAtomic(encodedBytes)
    } catch (e: NativeJournalException) {
      // Byte-limit rejection before touching disk leaves committed snapshot valid.
      throw e
    } catch (e: IOException) {
      // Do not mutate committed in-memory snapshot; force reload on next call so
      // disk remains authoritative even if a failure happened post-rename.
      loaded = false
      health = JournalHealth.IO_ERROR
      lastErrorCode = JournalErrorCode.JOURNAL_IO_ERROR
      lastErrorMessage = e.message ?: "Failed to commit native event journal"
      throw NativeJournalException(
        JournalErrorCode.JOURNAL_IO_ERROR,
        lastErrorMessage!!,
        health = JournalHealth.IO_ERROR,
        cause = e,
      )
    }

    snapshot = candidate
    fileSizeBytes = encodedBytes.size.toLong()
    health = computeWritableHealth(candidate, encodedBytes.size)
    lastErrorCode = null
    lastErrorMessage = null
    loaded = true
  }

  private fun computeWritableHealth(snap: JournalSnapshot, serializedBytes: Int): JournalHealth {
    return if (
      snap.events.size >= JournalConstants.MAX_PENDING_EVENTS ||
      serializedBytes >= JournalConstants.MAX_SERIALIZED_BYTES
    ) {
      JournalHealth.FULL
    } else {
      JournalHealth.HEALTHY
    }
  }

  private fun buildStatus(): JournalStatus {
    return when (health) {
      JournalHealth.HEALTHY, JournalHealth.FULL -> JournalStatus(
        health = health,
        pendingCount = snapshot.events.size,
        fileSizeBytes = fileSizeBytes,
        lastAssignedEventSeq = snapshot.lastAssignedEventSeq,
        lastAckedEventSeq = snapshot.lastAckedEventSeq,
        acceptedPlanGeneration = snapshot.acceptedPlanState.planGeneration,
      )
      JournalHealth.CORRUPT, JournalHealth.IO_ERROR -> JournalStatus(
        health = health,
        pendingCount = 0,
        fileSizeBytes = fileSizeBytes,
        lastAssignedEventSeq = null,
        lastAckedEventSeq = null,
        acceptedPlanGeneration = null,
        errorCode = lastErrorCode,
        errorMessage = lastErrorMessage,
      )
    }
  }
}
