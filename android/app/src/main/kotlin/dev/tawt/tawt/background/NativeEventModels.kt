package dev.tawt.tawt.background

import java.util.Collections

/**
 * Shared constants for Tawt's native Stage B background event journal.
 *
 * Kept pure Kotlin (zero Android API dependencies) so JVM unit tests exercise
 * the exact same limits and invariants as Android runtime code.
 */
object JournalConstants {
  const val SCHEMA_VERSION: Int = 1
  const val MAX_PENDING_EVENTS: Int = 512
  const val MAX_SERIALIZED_BYTES: Int = 524_288
  const val MAX_RECENT_INTERRUPTION_IDS: Int = 64
  const val MAX_ID_LENGTH: Int = 128
  const val MAX_SEGMENT_INDEX: Int = 127
  const val MAX_JSON_DEPTH: Int = 8
  const val MAX_JSON_STRING_LENGTH: Int = 1_024
  const val STORAGE_DIR_NAME: String = "tawt_bg"
  const val JOURNAL_FILE_NAME: String = "event_journal.v1.json"
  const val CHANNEL_NAME: String = "dev.tawt.tawt/background_events/v1"
}

/** Approved Stage B journal and MethodChannel error codes. */
enum class JournalErrorCode(val code: String) {
  INVALID_ARGUMENT("INVALID_ARGUMENT"),
  INVALID_ACK_SEQUENCE("INVALID_ACK_SEQUENCE"),
  JOURNAL_CORRUPT("JOURNAL_CORRUPT"),
  JOURNAL_FULL("JOURNAL_FULL"),
  JOURNAL_IO_ERROR("JOURNAL_IO_ERROR"),
  DUPLICATE_EVENT_ID("DUPLICATE_EVENT_ID"),
  DUPLICATE_EVENT("DUPLICATE_EVENT"),
  STALE_PLAN_EVENT("STALE_PLAN_EVENT"),
  PLAN_ID_CONFLICT("PLAN_ID_CONFLICT"),
  PLAN_ALREADY_EXHAUSTED("PLAN_ALREADY_EXHAUSTED"),
  INVALID_EVENT_ORDER("INVALID_EVENT_ORDER"),
  PLAN_BOUNDS_NOT_REGISTERED("PLAN_BOUNDS_NOT_REGISTERED"),
  INVALID_SEGMENT_INDEX("INVALID_SEGMENT_INDEX"),
  PLAN_BLOCKED_BY_PENDING_EVENTS("PLAN_BLOCKED_BY_PENDING_EVENTS");

  companion object {
    fun tryFromCode(code: String): JournalErrorCode? =
      values().firstOrNull { it.code == code }
  }
}

/** Typed failure thrown by journal validation, codec, and coordinator boundaries. */
class NativeJournalException(
  val errorCode: JournalErrorCode,
  override val message: String,
  val health: JournalHealth? = null,
  val pendingCount: Int? = null,
  cause: Throwable? = null,
) : RuntimeException(message, cause)

/** Health status reported for the native background event journal. */
enum class JournalHealth(val id: String) {
  HEALTHY("healthy"),
  FULL("full"),
  CORRUPT("corrupt"),
  IO_ERROR("ioError");

  companion object {
    fun tryFromId(id: String): JournalHealth? =
      values().firstOrNull { it.id == id }
  }
}

/**
 * Strict mirror of Dart's `TimerMode`.
 *
 * Unknown values always return `null` rather than defaulting to [POMODORO].
 */
enum class NativeTimerMode(val id: String) {
  POMODORO("pomodoro"),
  SHORT_BREAK("shortBreak"),
  LONG_BREAK("longBreak");

  companion object {
    fun tryFromId(id: String): NativeTimerMode? =
      values().firstOrNull { it.id == id }
  }
}

/** Supported Stage B event types (producers arrive in Stage D). */
enum class NativeEventType(
  val id: String,
  val isDeterministicPlanEvent: Boolean,
) {
  BOUNDARY_REACHED("boundaryReached", true),
  PLAN_EXHAUSTED("planExhausted", true),
  TRANSITION_EXECUTED("transitionExecuted", true),
  INTERRUPTED_BY_TASK_REMOVED("interruptedByTaskRemoved", false),
  INTERRUPTED_BY_REBOOT("interruptedByReboot", false),
  ALARM_PERMISSION_LOST("alarmPermissionLost", false);

  companion object {
    fun tryFromId(id: String): NativeEventType? =
      values().firstOrNull { it.id == id }
  }
}

/** Immutable native event record stored inside [JournalSnapshot.events]. */
data class NativeEventRecord(
  val schemaVersion: Int = JournalConstants.SCHEMA_VERSION,
  val eventSeq: Long,
  val eventId: String,
  val type: NativeEventType,
  val planId: String? = null,
  val planGeneration: Long? = null,
  val segmentId: String? = null,
  val segmentIndex: Int? = null,
  val expectedMode: NativeTimerMode? = null,
  val expectedCycleCount: Int? = null,
  val scheduledAtMs: Long? = null,
  val occurredAtMs: Long,
) {
  /** Returns a validation error message if any invariant is violated, or `null` if valid. */
  fun validate(): String? {
    if (schemaVersion != JournalConstants.SCHEMA_VERSION) {
      return "Unsupported event schemaVersion: $schemaVersion"
    }
    if (eventSeq < 1L) {
      return "eventSeq must be >= 1, got $eventSeq"
    }
    validateId(eventId, "eventId")?.let { return it }

    if (occurredAtMs < 0L) {
      return "occurredAtMs must be non-negative, got $occurredAtMs"
    }
    if (scheduledAtMs != null && scheduledAtMs < 0L) {
      return "scheduledAtMs must be non-negative, got $scheduledAtMs"
    }
    if (planId != null) {
      validateId(planId, "planId")?.let { return it }
    }
    if (planGeneration != null && planGeneration < 0L) {
      return "planGeneration must be non-negative, got $planGeneration"
    }
    if (segmentId != null) {
      validateId(segmentId, "segmentId")?.let { return it }
    }
    if (segmentIndex != null && segmentIndex !in 0..JournalConstants.MAX_SEGMENT_INDEX) {
      return "segmentIndex out of range (0..${JournalConstants.MAX_SEGMENT_INDEX}): $segmentIndex"
    }
    if (expectedCycleCount != null && expectedCycleCount < 0) {
      return "expectedCycleCount must be non-negative, got $expectedCycleCount"
    }

    if (type.isDeterministicPlanEvent) {
      if (planId == null || planGeneration == null) {
        return "${type.id} requires both planId and planGeneration"
      }
      if (segmentId == null || segmentIndex == null) {
        return "${type.id} requires both segmentId and segmentIndex"
      }
      if (expectedMode == null || expectedCycleCount == null) {
        return "${type.id} requires both expectedMode and expectedCycleCount"
      }
      if (scheduledAtMs == null) {
        return "${type.id} requires scheduledAtMs"
      }
    } else {
      if ((planId == null) != (planGeneration == null)) {
        return "${type.id} requires planId and planGeneration to be both null or both non-null"
      }
      if ((segmentId == null) != (segmentIndex == null)) {
        return "${type.id} requires segmentId and segmentIndex to be both null or both non-null"
      }
      if ((expectedMode == null) != (expectedCycleCount == null)) {
        return "${type.id} requires expectedMode and expectedCycleCount to be both null or both non-null"
      }
    }

    return null
  }
}

/**
 * Durable, monotonic plan-scoped execution cursor stored atomically inside
 * [JournalSnapshot] to prevent duplicate deterministic plan events after
 * acknowledgement, premature exhaustion, and post-exhaustion boundaries.
 */
data class AcceptedPlanState(
  val planId: String? = null,
  val planGeneration: Long = -1L,
  val finalSegmentIndex: Int? = null,
  val lastAcceptedBoundarySegmentIndex: Int = -1,
  val planExhaustedAccepted: Boolean = false,
  val lastAcceptedTransitionSegmentIndex: Int = -1,
) {
  /** Returns a validation error message if any invariant is violated, or `null` if valid. */
  fun validate(): String? {
    if (planGeneration < -1L) {
      return "acceptedPlanState.planGeneration must be >= -1, got $planGeneration"
    }
    if (planGeneration == -1L) {
      if (planId != null) {
        return "acceptedPlanState.planId must be null when planGeneration == -1"
      }
      if (finalSegmentIndex != null) {
        return "acceptedPlanState.finalSegmentIndex must be null when planGeneration == -1"
      }
      if (lastAcceptedBoundarySegmentIndex != -1) {
        return "acceptedPlanState.lastAcceptedBoundarySegmentIndex must be -1 when planGeneration == -1"
      }
      if (planExhaustedAccepted) {
        return "acceptedPlanState.planExhaustedAccepted must be false when planGeneration == -1"
      }
      if (lastAcceptedTransitionSegmentIndex != -1) {
        return "acceptedPlanState.lastAcceptedTransitionSegmentIndex must be -1 when planGeneration == -1"
      }
      return null
    }

    if (planId == null) {
      return "acceptedPlanState.planId must be non-null when planGeneration >= 0"
    }
    validateId(planId, "acceptedPlanState.planId")?.let { return it }

    if (lastAcceptedBoundarySegmentIndex < -1) {
      return "acceptedPlanState.lastAcceptedBoundarySegmentIndex must be >= -1"
    }
    if (lastAcceptedTransitionSegmentIndex < -1) {
      return "acceptedPlanState.lastAcceptedTransitionSegmentIndex must be >= -1"
    }

    if (finalSegmentIndex == null) {
      if (lastAcceptedBoundarySegmentIndex != -1) {
        return "acceptedPlanState.lastAcceptedBoundarySegmentIndex must be -1 when finalSegmentIndex is null"
      }
      if (lastAcceptedTransitionSegmentIndex != -1) {
        return "acceptedPlanState.lastAcceptedTransitionSegmentIndex must be -1 when finalSegmentIndex is null"
      }
      if (planExhaustedAccepted) {
        return "acceptedPlanState.planExhaustedAccepted must be false when finalSegmentIndex is null"
      }
      return null
    }

    if (finalSegmentIndex !in 0..JournalConstants.MAX_SEGMENT_INDEX) {
      return "acceptedPlanState.finalSegmentIndex out of range (0..${JournalConstants.MAX_SEGMENT_INDEX}): $finalSegmentIndex"
    }
    if (lastAcceptedBoundarySegmentIndex > finalSegmentIndex) {
      return "acceptedPlanState.lastAcceptedBoundarySegmentIndex ($lastAcceptedBoundarySegmentIndex) exceeds finalSegmentIndex ($finalSegmentIndex)"
    }
    if (lastAcceptedTransitionSegmentIndex > finalSegmentIndex) {
      return "acceptedPlanState.lastAcceptedTransitionSegmentIndex ($lastAcceptedTransitionSegmentIndex) exceeds finalSegmentIndex ($finalSegmentIndex)"
    }
    if (planExhaustedAccepted && lastAcceptedBoundarySegmentIndex != finalSegmentIndex) {
      return "acceptedPlanState.planExhaustedAccepted requires lastAcceptedBoundarySegmentIndex == finalSegmentIndex"
    }

    return null
  }

  /**
   * Returns a new [AcceptedPlanState] with registered bounds for
   * ([newPlanId], [newPlanGeneration], [newFinalSegmentIndex]), or throws
   * [NativeJournalException] if registration violates monotonicity or would
   * overwrite already-registered bounds.
   */
  fun registerBounds(
    newPlanId: String,
    newPlanGeneration: Long,
    newFinalSegmentIndex: Int,
  ): AcceptedPlanState {
    validateId(newPlanId, "planId")?.let {
      throw NativeJournalException(JournalErrorCode.INVALID_ARGUMENT, it)
    }
    if (newPlanGeneration < 0L) {
      throw NativeJournalException(
        JournalErrorCode.INVALID_ARGUMENT,
        "planGeneration must be non-negative, got $newPlanGeneration",
      )
    }
    if (newFinalSegmentIndex !in 0..JournalConstants.MAX_SEGMENT_INDEX) {
      throw NativeJournalException(
        JournalErrorCode.INVALID_SEGMENT_INDEX,
        "finalSegmentIndex out of range (0..${JournalConstants.MAX_SEGMENT_INDEX}): $newFinalSegmentIndex",
      )
    }
    if (newPlanGeneration < planGeneration) {
      throw NativeJournalException(
        JournalErrorCode.STALE_PLAN_EVENT,
        "Cannot register stale planGeneration $newPlanGeneration < current $planGeneration",
      )
    }
    if (newPlanGeneration == planGeneration) {
      if (newPlanId != planId) {
        throw NativeJournalException(
          JournalErrorCode.PLAN_ID_CONFLICT,
          "Conflicting planId '$newPlanId' for planGeneration $planGeneration (expected '$planId')",
        )
      }
      if (finalSegmentIndex != null) {
        throw NativeJournalException(
          JournalErrorCode.INVALID_EVENT_ORDER,
          "Plan bounds already registered for '$planId' generation $planGeneration",
        )
      }
      return copy(finalSegmentIndex = newFinalSegmentIndex)
    }

    return AcceptedPlanState(
      planId = newPlanId,
      planGeneration = newPlanGeneration,
      finalSegmentIndex = newFinalSegmentIndex,
      lastAcceptedBoundarySegmentIndex = -1,
      planExhaustedAccepted = false,
      lastAcceptedTransitionSegmentIndex = -1,
    )
  }

  /**
   * Validates [event] against this plan cursor and returns the updated
   * [AcceptedPlanState] if accepted, or throws [NativeJournalException].
   *
   * Does not check [JournalSnapshot.events] pending duplicates or
   * [JournalSnapshot.recentAcceptedInterruptionIds]; callers enforce those
   * separately at the snapshot level.
   */
  fun applyEvent(event: NativeEventRecord): AcceptedPlanState {
    event.validate()?.let {
      throw NativeJournalException(JournalErrorCode.INVALID_ARGUMENT, it)
    }

    val eventPlanId = event.planId
    val eventPlanGen = event.planGeneration

    if (!event.type.isDeterministicPlanEvent) {
      if (eventPlanGen == null || eventPlanId == null) {
        return this
      }
      if (eventPlanGen < planGeneration) {
        throw NativeJournalException(
          JournalErrorCode.STALE_PLAN_EVENT,
          "Event planGeneration $eventPlanGen is older than accepted $planGeneration",
        )
      }
      if (eventPlanGen == planGeneration && eventPlanId != planId) {
        throw NativeJournalException(
          JournalErrorCode.PLAN_ID_CONFLICT,
          "Conflicting planId '$eventPlanId' for planGeneration $eventPlanGen (expected '$planId')",
        )
      }
      if (eventPlanGen > planGeneration) {
        return AcceptedPlanState(
          planId = eventPlanId,
          planGeneration = eventPlanGen,
          finalSegmentIndex = null,
          lastAcceptedBoundarySegmentIndex = -1,
          planExhaustedAccepted = false,
          lastAcceptedTransitionSegmentIndex = -1,
        )
      }
      return this
    }

    val segIndex = event.segmentIndex!!
    val reqPlanId = eventPlanId!!
    val reqPlanGen = eventPlanGen!!

    if (reqPlanGen < planGeneration) {
      throw NativeJournalException(
        JournalErrorCode.STALE_PLAN_EVENT,
        "Event planGeneration $reqPlanGen is older than accepted $planGeneration",
      )
    }
    if (reqPlanGen == planGeneration && reqPlanId != planId) {
      throw NativeJournalException(
        JournalErrorCode.PLAN_ID_CONFLICT,
        "Conflicting planId '$reqPlanId' for planGeneration $reqPlanGen (expected '$planId')",
      )
    }
    val registeredFinal = finalSegmentIndex
    if (reqPlanGen > planGeneration || registeredFinal == null) {
      throw NativeJournalException(
        JournalErrorCode.PLAN_BOUNDS_NOT_REGISTERED,
        "Plan bounds are not registered for '$reqPlanId' generation $reqPlanGen",
      )
    }

    return when (event.type) {
      NativeEventType.BOUNDARY_REACHED -> {
        if (planExhaustedAccepted) {
          throw NativeJournalException(
            JournalErrorCode.PLAN_ALREADY_EXHAUSTED,
            "Plan '$planId' generation $planGeneration is already exhausted",
          )
        }
        if (segIndex > registeredFinal) {
          throw NativeJournalException(
            JournalErrorCode.INVALID_SEGMENT_INDEX,
            "boundaryReached segmentIndex $segIndex exceeds finalSegmentIndex $registeredFinal",
          )
        }
        if (segIndex <= lastAcceptedBoundarySegmentIndex) {
          throw NativeJournalException(
            JournalErrorCode.DUPLICATE_EVENT,
            "boundaryReached segmentIndex $segIndex was already accepted (cursor=$lastAcceptedBoundarySegmentIndex)",
          )
        }
        if (segIndex != lastAcceptedBoundarySegmentIndex + 1) {
          throw NativeJournalException(
            JournalErrorCode.INVALID_EVENT_ORDER,
            "Expected boundaryReached segmentIndex ${lastAcceptedBoundarySegmentIndex + 1}, got $segIndex",
          )
        }
        copy(lastAcceptedBoundarySegmentIndex = segIndex)
      }

      NativeEventType.PLAN_EXHAUSTED -> {
        if (planExhaustedAccepted) {
          throw NativeJournalException(
            JournalErrorCode.DUPLICATE_EVENT,
            "planExhausted was already accepted for '$planId' generation $planGeneration",
          )
        }
        if (segIndex > registeredFinal) {
          throw NativeJournalException(
            JournalErrorCode.INVALID_SEGMENT_INDEX,
            "planExhausted segmentIndex $segIndex exceeds finalSegmentIndex $registeredFinal",
          )
        }
        if (segIndex != registeredFinal) {
          throw NativeJournalException(
            JournalErrorCode.INVALID_EVENT_ORDER,
            "planExhausted segmentIndex $segIndex does not match finalSegmentIndex $registeredFinal",
          )
        }
        if (lastAcceptedBoundarySegmentIndex != registeredFinal) {
          throw NativeJournalException(
            JournalErrorCode.INVALID_EVENT_ORDER,
            "Final boundaryReached ($registeredFinal) must be accepted before planExhausted (cursor=$lastAcceptedBoundarySegmentIndex)",
          )
        }
        copy(planExhaustedAccepted = true)
      }

      NativeEventType.TRANSITION_EXECUTED -> {
        if (planExhaustedAccepted) {
          throw NativeJournalException(
            JournalErrorCode.PLAN_ALREADY_EXHAUSTED,
            "Plan '$planId' generation $planGeneration is already exhausted",
          )
        }
        if (segIndex > registeredFinal) {
          throw NativeJournalException(
            JournalErrorCode.INVALID_SEGMENT_INDEX,
            "transitionExecuted segmentIndex $segIndex exceeds finalSegmentIndex $registeredFinal",
          )
        }
        if (segIndex <= lastAcceptedTransitionSegmentIndex) {
          throw NativeJournalException(
            JournalErrorCode.DUPLICATE_EVENT,
            "transitionExecuted segmentIndex $segIndex was already accepted (cursor=$lastAcceptedTransitionSegmentIndex)",
          )
        }
        copy(lastAcceptedTransitionSegmentIndex = segIndex)
      }

      else -> error("Unreachable non-plan event type: ${event.type}")
    }
  }

  companion object {
    val EMPTY: AcceptedPlanState = AcceptedPlanState()
  }
}

/**
 * Immutable persisted envelope representing the complete native event journal
 * snapshot (`event_journal.v1.json`).
 *
 * Copies list arguments defensively so callers cannot mutate snapshots after
 * construction or validation.
 */
class JournalSnapshot(
  val schemaVersion: Int = JournalConstants.SCHEMA_VERSION,
  val lastAssignedEventSeq: Long = 0L,
  val lastAckedEventSeq: Long = 0L,
  val acceptedPlanState: AcceptedPlanState = AcceptedPlanState.EMPTY,
  recentAcceptedInterruptionIds: List<String> = emptyList(),
  events: List<NativeEventRecord> = emptyList(),
) {
  val recentAcceptedInterruptionIds: List<String> =
    Collections.unmodifiableList(ArrayList(recentAcceptedInterruptionIds))

  val events: List<NativeEventRecord> =
    Collections.unmodifiableList(ArrayList(events))

  fun copy(
    schemaVersion: Int = this.schemaVersion,
    lastAssignedEventSeq: Long = this.lastAssignedEventSeq,
    lastAckedEventSeq: Long = this.lastAckedEventSeq,
    acceptedPlanState: AcceptedPlanState = this.acceptedPlanState,
    recentAcceptedInterruptionIds: List<String> = this.recentAcceptedInterruptionIds,
    events: List<NativeEventRecord> = this.events,
  ): JournalSnapshot = JournalSnapshot(
    schemaVersion = schemaVersion,
    lastAssignedEventSeq = lastAssignedEventSeq,
    lastAckedEventSeq = lastAckedEventSeq,
    acceptedPlanState = acceptedPlanState,
    recentAcceptedInterruptionIds = recentAcceptedInterruptionIds,
    events = events,
  )

  /**
   * Validates all structural, sequence-contiguity, deduplication, and
   * capacity invariants (excluding serialized UTF-8 byte length, enforced by
   * [StrictJsonCodec]).
   */
  fun validate(): String? {
    if (schemaVersion != JournalConstants.SCHEMA_VERSION) {
      return "Unsupported journal schemaVersion: $schemaVersion"
    }
    if (lastAssignedEventSeq < 0L) {
      return "lastAssignedEventSeq must be non-negative, got $lastAssignedEventSeq"
    }
    if (lastAckedEventSeq < 0L) {
      return "lastAckedEventSeq must be non-negative, got $lastAckedEventSeq"
    }
    if (lastAckedEventSeq > lastAssignedEventSeq) {
      return "lastAckedEventSeq ($lastAckedEventSeq) must be <= lastAssignedEventSeq ($lastAssignedEventSeq)"
    }

    val expectedPendingCount = lastAssignedEventSeq - lastAckedEventSeq
    if (expectedPendingCount > JournalConstants.MAX_PENDING_EVENTS.toLong()) {
      return "Pending event count ($expectedPendingCount) exceeds MAX_PENDING_EVENTS (${JournalConstants.MAX_PENDING_EVENTS})"
    }
    if (events.size.toLong() != expectedPendingCount) {
      return "Contiguous sequence count mismatch: expected $expectedPendingCount pending events, found ${events.size}"
    }

    val seenPendingEventIds = HashSet<String>(events.size)
    for (i in events.indices) {
      val event = events[i]
      event.validate()?.let { return "events[$i] invalid: $it" }

      val expectedSeq = lastAckedEventSeq + 1L + i.toLong()
      if (event.eventSeq != expectedSeq) {
        return "Non-contiguous eventSeq at events[$i]: expected $expectedSeq, found ${event.eventSeq}"
      }
      if (!seenPendingEventIds.add(event.eventId)) {
        return "Duplicate pending eventId: ${event.eventId}"
      }
    }

    acceptedPlanState.validate()?.let { return it }

    if (recentAcceptedInterruptionIds.size > JournalConstants.MAX_RECENT_INTERRUPTION_IDS) {
      return "recentAcceptedInterruptionIds size (${recentAcceptedInterruptionIds.size}) exceeds MAX_RECENT_INTERRUPTION_IDS (${JournalConstants.MAX_RECENT_INTERRUPTION_IDS})"
    }
    val seenInterruptionIds = HashSet<String>(recentAcceptedInterruptionIds.size)
    for (i in recentAcceptedInterruptionIds.indices) {
      val id = recentAcceptedInterruptionIds[i]
      validateId(id, "recentAcceptedInterruptionIds[$i]")?.let { return it }
      if (!seenInterruptionIds.add(id)) {
        return "Duplicate recentAcceptedInterruptionIds entry: $id"
      }
    }

    return null
  }

  override fun equals(other: Any?): Boolean {
    if (this === other) return true
    if (other !is JournalSnapshot) return false
    return schemaVersion == other.schemaVersion &&
      lastAssignedEventSeq == other.lastAssignedEventSeq &&
      lastAckedEventSeq == other.lastAckedEventSeq &&
      acceptedPlanState == other.acceptedPlanState &&
      recentAcceptedInterruptionIds == other.recentAcceptedInterruptionIds &&
      events == other.events
  }

  override fun hashCode(): Int {
    var result = schemaVersion
    result = 31 * result + lastAssignedEventSeq.hashCode()
    result = 31 * result + lastAckedEventSeq.hashCode()
    result = 31 * result + acceptedPlanState.hashCode()
    result = 31 * result + recentAcceptedInterruptionIds.hashCode()
    result = 31 * result + events.hashCode()
    return result
  }

  override fun toString(): String =
    "JournalSnapshot(schemaVersion=$schemaVersion, lastAssignedEventSeq=$lastAssignedEventSeq, " +
      "lastAckedEventSeq=$lastAckedEventSeq, acceptedPlanState=$acceptedPlanState, " +
      "recentAcceptedInterruptionIds=${recentAcceptedInterruptionIds.size}, events=${events.size})"

  companion object {
    fun empty(): JournalSnapshot = JournalSnapshot()
  }
}

/** Diagnostic snapshot returned by `getJournalStatus`. */
data class JournalStatus(
  val health: JournalHealth,
  val pendingCount: Int,
  val fileSizeBytes: Long,
  val maxEvents: Int = JournalConstants.MAX_PENDING_EVENTS,
  val maxBytes: Int = JournalConstants.MAX_SERIALIZED_BYTES,
  val lastAssignedEventSeq: Long?,
  val lastAckedEventSeq: Long?,
  val acceptedPlanGeneration: Long?,
  val errorCode: JournalErrorCode? = null,
  val errorMessage: String? = null,
  val schemaVersion: Int = JournalConstants.SCHEMA_VERSION,
)

internal fun validateId(value: String, fieldName: String): String? {
  if (value.isBlank()) {
    return "$fieldName must be non-blank"
  }
  if (value != value.trim()) {
    return "$fieldName must not have leading or trailing whitespace"
  }
  if (value.length > JournalConstants.MAX_ID_LENGTH) {
    return "$fieldName length (${value.length}) exceeds max (${JournalConstants.MAX_ID_LENGTH})"
  }
  return null
}
