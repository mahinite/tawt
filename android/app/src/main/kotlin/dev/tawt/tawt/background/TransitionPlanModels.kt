package dev.tawt.tawt.background

import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import java.nio.charset.StandardCharsets
import java.util.Collections

/**
 * Shared constants for Tawt's Stage D3 installed plan store and control channel.
 *
 * Pure Kotlin (zero Android API dependencies) so JVM unit tests exercise the
 * exact same validation limits, file names, and channel constants as runtime.
 */
object InstalledPlanConstants {
  const val SCHEMA_VERSION: Int = 1
  const val STORAGE_DIR_NAME: String = JournalConstants.STORAGE_DIR_NAME
  const val PLAN_FILE_NAME: String = "installed_plan.v1.json"
  const val MAX_SEGMENTS: Int = 128
  const val MAX_SEGMENT_INDEX: Int = JournalConstants.MAX_SEGMENT_INDEX
  const val MAX_HORIZON_MS: Long = 86_400_000L
  const val MAX_DURATION_SECONDS: Int = 90 * 60
  const val MAX_ID_LENGTH: Int = JournalConstants.MAX_ID_LENGTH
  const val MAX_REASON_LENGTH: Int = 128
  const val MAX_SERIALIZED_BYTES: Int = JournalConstants.MAX_SERIALIZED_BYTES
  const val MAX_JSON_DEPTH: Int = JournalConstants.MAX_JSON_DEPTH
  const val MAX_JSON_STRING_LENGTH: Int = JournalConstants.MAX_JSON_STRING_LENGTH
  const val NO_PLAN_GENERATION: Long = -1L
  const val NO_SEGMENT_INDEX: Int = -1
}

/** Approved Stage D3 installed-plan and control-channel error codes. */
enum class PlanErrorCode(val code: String) {
  INVALID_ARGUMENT("INVALID_ARGUMENT"),
  INVALID_PLAN("INVALID_PLAN"),
  PLAN_STORAGE_CORRUPT("PLAN_STORAGE_CORRUPT"),
  PLAN_STORAGE_IO_ERROR("PLAN_STORAGE_IO_ERROR"),
  PLAN_STALE_GENERATION("PLAN_STALE_GENERATION"),
  PLAN_GENERATION_CONFLICT("PLAN_GENERATION_CONFLICT"),
  PLAN_TOO_LARGE("PLAN_TOO_LARGE"),
  PLATFORM_UNAVAILABLE("PLATFORM_UNAVAILABLE"),
  SOUND_PICKER_UNAVAILABLE("SOUND_PICKER_UNAVAILABLE"),
  SOUND_PICKER_CANCELLED("SOUND_PICKER_CANCELLED"),
  SOUND_PICKER_BUSY("SOUND_PICKER_BUSY"),
  INTERNAL_ERROR("INTERNAL_ERROR");

  companion object {
    fun tryFromCode(code: String): PlanErrorCode? =
      values().firstOrNull { it.code == code }
  }
}

/** Health status reported for `installed_plan.v1.json`. */
enum class InstalledPlanHealth(val id: String) {
  HEALTHY("healthy"),
  CORRUPT("corrupt"),
  IO_ERROR("ioError");

  companion object {
    fun tryFromId(id: String): InstalledPlanHealth? =
      values().firstOrNull { it.id == id }
  }
}

/** Typed failure thrown by Stage D3 plan validation, codec, store, and control boundaries. */
class InstalledPlanException(
  val errorCode: PlanErrorCode,
  override val message: String,
  val health: InstalledPlanHealth? = null,
  cause: Throwable? = null,
) : RuntimeException(message, cause)

/** Exact mirror of Dart's `TransitionPlanStopReason`. */
enum class TransitionPlanStopReason(val id: String) {
  AUTO_START_DISABLED("autoStartDisabled"),
  PLAN_EXHAUSTED("planExhausted");

  companion object {
    fun tryFromId(id: String): TransitionPlanStopReason? =
      values().firstOrNull { it.id == id }
  }
}

/**
 * Exact mirror of Dart's `TransitionSegment`.
 *
 * Native code only reads these precomputed timestamps and metadata; it never
 * recomputes durations, modes, or cycle transitions.
 */
data class TransitionSegment(
  val segmentIndex: Int,
  val segmentId: String,
  val mode: NativeTimerMode,
  val cycleCount: Int,
  val startMs: Long,
  val endMs: Long,
  val durationSeconds: Int,
  val autoStartNext: Boolean,
)

/** Exact mirror of Dart's `TerminalPausedState`. */
data class TerminalPausedState(
  val mode: NativeTimerMode,
  val cycleCount: Int,
  val remainingSeconds: Int,
  val stopReason: TransitionPlanStopReason,
)

/**
 * Immutable, strictly validated mirror of Dart's Stage A `TransitionPlan` v1.
 */
class TransitionPlan(
  val schemaVersion: Int = InstalledPlanConstants.SCHEMA_VERSION,
  val planId: String,
  val planGeneration: Long,
  val createdAtMs: Long,
  val sourceAggregateRevision: Long,
  val soundEnabled: Boolean,
  segments: List<TransitionSegment>,
  val terminalState: TerminalPausedState,
) {
  val segments: List<TransitionSegment> = Collections.unmodifiableList(ArrayList(segments))

  /**
   * Returns a human-readable validation error if any invariant mirroring Dart's
   * `TransitionPlan.validate` fails, or `null` if valid.
   */
  fun validate(): String? {
    if (schemaVersion != InstalledPlanConstants.SCHEMA_VERSION) {
      return "Unsupported schemaVersion: $schemaVersion"
    }
    validateId(planId, "planId")?.let { return it }
    if (planGeneration < 0L) {
      return "planGeneration must be non-negative"
    }
    if (createdAtMs < 0L) {
      return "createdAtMs must be non-negative"
    }
    if (sourceAggregateRevision < 0L) {
      return "sourceAggregateRevision must be non-negative"
    }
    if (segments.isEmpty()) {
      return "segments must be non-empty"
    }
    if (segments.size > InstalledPlanConstants.MAX_SEGMENTS) {
      return "segments length (${segments.size}) exceeds maxSegments (${InstalledPlanConstants.MAX_SEGMENTS})"
    }

    val seenIds = HashSet<String>(segments.size)
    for (i in segments.indices) {
      val segment = segments[i]
      if (segment.segmentIndex != i) {
        return "segmentIndex mismatch at index $i: ${segment.segmentIndex}"
      }
      validateId(segment.segmentId, "segments[$i].segmentId")?.let { return it }
      if (!seenIds.add(segment.segmentId)) {
        return "Duplicate segmentId: ${segment.segmentId}"
      }
      if (segment.cycleCount < 0) {
        return "cycleCount must be non-negative at index $i"
      }
      if (segment.startMs < 0L || segment.endMs < 0L) {
        return "Segment timestamps must be non-negative at index $i"
      }
      if (segment.endMs <= segment.startMs) {
        return "endMs must be > startMs at index $i"
      }
      if (segment.durationSeconds <= 0 ||
        segment.durationSeconds > InstalledPlanConstants.MAX_DURATION_SECONDS
      ) {
        return "durationSeconds out of range at index $i: ${segment.durationSeconds}"
      }

      val expectedSpanMs = segment.durationSeconds.toLong() * 1_000L
      val actualSpanMs = segment.endMs - segment.startMs
      if (actualSpanMs != expectedSpanMs) {
        return "Duration/timestamp mismatch at index $i: span=${actualSpanMs}ms, expected=${expectedSpanMs}ms"
      }

      if (i > 0) {
        val prev = segments[i - 1]
        if (segment.startMs != prev.endMs) {
          return "Non-contiguous timestamps between index ${i - 1} and $i"
        }
        validateTransitionPair(
          fromMode = prev.mode,
          fromCycleCount = prev.cycleCount,
          toMode = segment.mode,
          toCycleCount = segment.cycleCount,
          label = "segment ${i - 1} -> $i",
        )?.let { return it }
      }

      val isLast = i == segments.lastIndex
      if (!isLast && !segment.autoStartNext) {
        return "Non-final segment $i must have autoStartNext == true"
      }
      if (isLast && segment.autoStartNext) {
        return "Final segment $i must have autoStartNext == false"
      }
    }

    val horizonSpanMs = segments.last().endMs - segments.first().startMs
    if (horizonSpanMs > InstalledPlanConstants.MAX_HORIZON_MS) {
      return "Plan horizon exceeds maxHorizonMs (${InstalledPlanConstants.MAX_HORIZON_MS} ms)"
    }

    if (terminalState.cycleCount < 0) {
      return "terminalState.cycleCount must be non-negative"
    }
    if (terminalState.remainingSeconds <= 0 ||
      terminalState.remainingSeconds > InstalledPlanConstants.MAX_DURATION_SECONDS
    ) {
      return "terminalState.remainingSeconds out of range: ${terminalState.remainingSeconds}"
    }
    if (terminalState.stopReason == TransitionPlanStopReason.AUTO_START_DISABLED &&
      segments.size != 1
    ) {
      return "autoStartDisabled requires exactly 1 segment, got ${segments.size}"
    }

    val last = segments.last()
    validateTransitionPair(
      fromMode = last.mode,
      fromCycleCount = last.cycleCount,
      toMode = terminalState.mode,
      toCycleCount = terminalState.cycleCount,
      label = "final segment -> terminalState",
    )?.let { return it }

    return null
  }

  override fun equals(other: Any?): Boolean {
    if (this === other) return true
    if (other !is TransitionPlan) return false
    return schemaVersion == other.schemaVersion &&
      planId == other.planId &&
      planGeneration == other.planGeneration &&
      createdAtMs == other.createdAtMs &&
      sourceAggregateRevision == other.sourceAggregateRevision &&
      soundEnabled == other.soundEnabled &&
      segments == other.segments &&
      terminalState == other.terminalState
  }

  override fun hashCode(): Int {
    var result = schemaVersion
    result = 31 * result + planId.hashCode()
    result = 31 * result + planGeneration.hashCode()
    result = 31 * result + createdAtMs.hashCode()
    result = 31 * result + sourceAggregateRevision.hashCode()
    result = 31 * result + soundEnabled.hashCode()
    result = 31 * result + segments.hashCode()
    result = 31 * result + terminalState.hashCode()
    return result
  }

  override fun toString(): String =
    "TransitionPlan(schemaVersion=$schemaVersion, planId=$planId, " +
      "planGeneration=$planGeneration, createdAtMs=$createdAtMs, " +
      "sourceAggregateRevision=$sourceAggregateRevision, soundEnabled=$soundEnabled, " +
      "segments=${segments.size}, terminalState=$terminalState)"

  companion object {
    private fun validateTransitionPair(
      fromMode: NativeTimerMode,
      fromCycleCount: Int,
      toMode: NativeTimerMode,
      toCycleCount: Int,
      label: String,
    ): String? {
      if (fromMode == NativeTimerMode.POMODORO) {
        if (toMode == NativeTimerMode.POMODORO) {
          return "Invalid mode transition ($label): pomodoro -> pomodoro"
        }
        if (toCycleCount != fromCycleCount) {
          return "Invalid cycleCount transition ($label): expected $fromCycleCount, got $toCycleCount"
        }
        return null
      }

      if (toMode != NativeTimerMode.POMODORO) {
        return "Invalid mode transition ($label): ${fromMode.id} -> ${toMode.id}"
      }
      if (toCycleCount != fromCycleCount + 1) {
        return "Invalid cycleCount transition ($label): expected ${fromCycleCount + 1}, got $toCycleCount"
      }
      return null
    }
  }
}

/**
 * Durable envelope stored in `noBackupFilesDir/tawt_bg/installed_plan.v1.json`.
 *
 * In D3 `activeAlarmArmed` is always `false` because `AlarmManager` scheduling
 * belongs to Stage D4.
 */
data class InstalledPlanSnapshot(
  val schemaVersion: Int = InstalledPlanConstants.SCHEMA_VERSION,
  val active: Boolean = false,
  val plan: TransitionPlan? = null,
  val currentSegmentIndex: Int = InstalledPlanConstants.NO_SEGMENT_INDEX,
  val highestPlanGeneration: Long = InstalledPlanConstants.NO_PLAN_GENERATION,
  val activeAlarmArmed: Boolean = false,
) {
  fun validate(): String? {
    if (schemaVersion != InstalledPlanConstants.SCHEMA_VERSION) {
      return "Unsupported installed plan snapshot schemaVersion: $schemaVersion"
    }
    if (highestPlanGeneration < InstalledPlanConstants.NO_PLAN_GENERATION) {
      return "highestPlanGeneration must be >= ${InstalledPlanConstants.NO_PLAN_GENERATION}, got $highestPlanGeneration"
    }
    if (active) {
      val installedPlan = plan
        ?: return "active installed plan snapshot must contain a non-null plan"
      installedPlan.validate()?.let { return it }
      if (currentSegmentIndex !in 0..installedPlan.segments.lastIndex) {
        return "currentSegmentIndex ($currentSegmentIndex) out of range (0..${installedPlan.segments.lastIndex})"
      }
      if (highestPlanGeneration < installedPlan.planGeneration) {
        return "highestPlanGeneration ($highestPlanGeneration) < plan.planGeneration (${installedPlan.planGeneration})"
      }
      return null
    }

    if (plan != null) {
      return "inactive installed plan snapshot must have null plan"
    }
    if (currentSegmentIndex != InstalledPlanConstants.NO_SEGMENT_INDEX) {
      return "inactive installed plan snapshot must have currentSegmentIndex == ${InstalledPlanConstants.NO_SEGMENT_INDEX}"
    }
    if (activeAlarmArmed) {
      return "inactive installed plan snapshot must have activeAlarmArmed == false"
    }
    return null
  }

  companion object {
    fun empty(): InstalledPlanSnapshot = InstalledPlanSnapshot()
  }
}

/** Diagnostic snapshot describing `installed_plan.v1.json` status. */
data class InstalledPlanStatus(
  val health: InstalledPlanHealth,
  val active: Boolean,
  val planId: String?,
  val planGeneration: Long?,
  val currentSegmentIndex: Int?,
  val segmentCount: Int?,
  val highestPlanGeneration: Long?,
  val activeAlarmArmed: Boolean,
  val fileSizeBytes: Long,
  val errorCode: PlanErrorCode? = null,
  val errorMessage: String? = null,
  val schemaVersion: Int = InstalledPlanConstants.SCHEMA_VERSION,
) {
  fun toChannelMap(): Map<String, Any?> = mapOf(
    "schemaVersion" to schemaVersion,
    "health" to health.id,
    "active" to active,
    "planId" to planId,
    "planGeneration" to planGeneration,
    "currentSegmentIndex" to currentSegmentIndex,
    "segmentCount" to segmentCount,
    "highestPlanGeneration" to highestPlanGeneration,
    "activeAlarmArmed" to activeAlarmArmed,
    "fileSizeBytes" to fileSizeBytes,
    "errorCode" to errorCode?.code,
    "errorMessage" to errorMessage,
  )
}

/** Result returned from `installPlan` on `dev.tawt.tawt/background_control/v1`. */
data class InstallPlanResult(
  val installed: Boolean,
  val status: InstalledPlanStatus,
) {
  fun toChannelMap(): Map<String, Any?> = mapOf(
    "installed" to installed,
    "installedPlan" to status.toChannelMap(),
  )
}

/** Result returned from `cancelPlan` on `dev.tawt.tawt/background_control/v1`. */
data class CancelPlanResult(
  val cancelled: Boolean,
  val wasActive: Boolean,
  val reason: String,
  val status: InstalledPlanStatus,
) {
  fun toChannelMap(): Map<String, Any?> = mapOf(
    "cancelled" to cancelled,
    "wasActive" to wasActive,
    "reason" to reason,
    "installedPlan" to status.toChannelMap(),
  )
}

/**
 * Zero-dependency strict JSON encoder/decoder for [TransitionPlan] and
 * [InstalledPlanSnapshot].
 *
 * Mirrors Stage B's `StrictJsonCodec` hardening rules:
 * - Strict UTF-8 decoding (`CodingErrorAction.REPORT`)
 * - Bounded byte length, nesting depth, and string length
 * - Exact key sets (missing or unknown keys rejected)
 * - Duplicate object key rejection
 * - Strict integer-only JSON numbers (rejects floats, exponents, leading zeros)
 * - Strict trailing-garbage rejection
 */
object TransitionPlanJsonCodec {
  private val PLAN_KEYS = setOf(
    "schemaVersion",
    "planId",
    "planGeneration",
    "createdAtMs",
    "sourceAggregateRevision",
    "soundEnabled",
    "segments",
    "terminalState",
  )

  private val SEGMENT_KEYS = setOf(
    "segmentIndex",
    "segmentId",
    "mode",
    "cycleCount",
    "startMs",
    "endMs",
    "durationSeconds",
    "autoStartNext",
  )

  private val TERMINAL_STATE_KEYS = setOf(
    "mode",
    "cycleCount",
    "remainingSeconds",
    "stopReason",
  )

  private val SNAPSHOT_KEYS = setOf(
    "schemaVersion",
    "active",
    "plan",
    "currentSegmentIndex",
    "highestPlanGeneration",
    "activeAlarmArmed",
  )

  fun encodePlan(plan: TransitionPlan): String {
    plan.validate()?.let { reason ->
      throw InstalledPlanException(PlanErrorCode.INVALID_PLAN, reason)
    }
    val sb = StringBuilder(512)
    appendPlan(sb, plan)
    val encoded = sb.toString()
    val byteSize = encoded.toByteArray(StandardCharsets.UTF_8).size
    if (byteSize > InstalledPlanConstants.MAX_SERIALIZED_BYTES) {
      throw InstalledPlanException(
        PlanErrorCode.PLAN_TOO_LARGE,
        "Serialized plan size ($byteSize bytes) exceeds limit (${InstalledPlanConstants.MAX_SERIALIZED_BYTES})",
      )
    }
    return encoded
  }

  fun decodePlan(json: String): TransitionPlan {
    val bytes = json.toByteArray(StandardCharsets.UTF_8)
    if (bytes.size > InstalledPlanConstants.MAX_SERIALIZED_BYTES) {
      throw InstalledPlanException(
        PlanErrorCode.PLAN_TOO_LARGE,
        "Plan JSON size (${bytes.size} bytes) exceeds limit (${InstalledPlanConstants.MAX_SERIALIZED_BYTES})",
      )
    }
    val parser = PlanJsonParser(json)
    val root = parser.parseRootObject()
    val plan = decodePlanObject(root)
    plan.validate()?.let { reason ->
      throw InstalledPlanException(PlanErrorCode.INVALID_PLAN, reason)
    }
    return plan
  }

  fun encodeSnapshotBytes(snapshot: InstalledPlanSnapshot): ByteArray {
    snapshot.validate()?.let { reason ->
      throw InstalledPlanException(
        PlanErrorCode.PLAN_STORAGE_CORRUPT,
        "Installed plan snapshot failed validation: $reason",
        health = InstalledPlanHealth.CORRUPT,
      )
    }
    val sb = StringBuilder(512)
    sb.append('{')
    appendField(sb, "schemaVersion", snapshot.schemaVersion, first = true)
    appendBooleanField(sb, "active", snapshot.active)
    sb.append(",\"plan\":")
    if (snapshot.plan == null) {
      sb.append("null")
    } else {
      appendPlan(sb, snapshot.plan)
    }
    appendField(sb, "currentSegmentIndex", snapshot.currentSegmentIndex)
    appendLongField(sb, "highestPlanGeneration", snapshot.highestPlanGeneration)
    appendBooleanField(sb, "activeAlarmArmed", snapshot.activeAlarmArmed)
    sb.append('}')

    val bytes = sb.toString().toByteArray(StandardCharsets.UTF_8)
    if (bytes.size > InstalledPlanConstants.MAX_SERIALIZED_BYTES) {
      throw InstalledPlanException(
        PlanErrorCode.PLAN_TOO_LARGE,
        "Serialized installed plan snapshot (${bytes.size} bytes) exceeds limit (${InstalledPlanConstants.MAX_SERIALIZED_BYTES})",
      )
    }
    return bytes
  }

  fun decodeSnapshotBytes(bytes: ByteArray): InstalledPlanSnapshot {
    if (bytes.size > InstalledPlanConstants.MAX_SERIALIZED_BYTES) {
      throw InstalledPlanException(
        PlanErrorCode.PLAN_STORAGE_CORRUPT,
        "Installed plan file size (${bytes.size} bytes) exceeds limit (${InstalledPlanConstants.MAX_SERIALIZED_BYTES})",
        health = InstalledPlanHealth.CORRUPT,
      )
    }
    val text = try {
      val decoder = StandardCharsets.UTF_8.newDecoder()
        .onMalformedInput(CodingErrorAction.REPORT)
        .onUnmappableCharacter(CodingErrorAction.REPORT)
      decoder.decode(ByteBuffer.wrap(bytes)).toString()
    } catch (e: CharacterCodingException) {
      throw InstalledPlanException(
        PlanErrorCode.PLAN_STORAGE_CORRUPT,
        "Installed plan file is not valid UTF-8",
        health = InstalledPlanHealth.CORRUPT,
        cause = e,
      )
    }

    val parser = PlanJsonParser(text, corruptError = PlanErrorCode.PLAN_STORAGE_CORRUPT, corruptHealth = InstalledPlanHealth.CORRUPT)
    val root = parser.parseRootObject()
    assertExactKeys(root, SNAPSHOT_KEYS, "installedPlanSnapshot", PlanErrorCode.PLAN_STORAGE_CORRUPT, InstalledPlanHealth.CORRUPT)

    val schemaVersion = requireInt(root, "schemaVersion", "installedPlanSnapshot", PlanErrorCode.PLAN_STORAGE_CORRUPT, InstalledPlanHealth.CORRUPT)
    val active = requireBoolean(root, "active", "installedPlanSnapshot", PlanErrorCode.PLAN_STORAGE_CORRUPT, InstalledPlanHealth.CORRUPT)
    val rawPlan = root["plan"]
    val plan = if (rawPlan == null) {
      null
    } else {
      val planMap = asJsonObject(rawPlan, "installedPlanSnapshot.plan", PlanErrorCode.PLAN_STORAGE_CORRUPT, InstalledPlanHealth.CORRUPT)
      try {
        decodePlanObject(planMap)
      } catch (e: InstalledPlanException) {
        throw InstalledPlanException(
          PlanErrorCode.PLAN_STORAGE_CORRUPT,
          e.message,
          health = InstalledPlanHealth.CORRUPT,
          cause = e,
        )
      }
    }
    val currentSegmentIndex = requireInt(root, "currentSegmentIndex", "installedPlanSnapshot", PlanErrorCode.PLAN_STORAGE_CORRUPT, InstalledPlanHealth.CORRUPT)
    val highestPlanGeneration = requireLong(root, "highestPlanGeneration", "installedPlanSnapshot", PlanErrorCode.PLAN_STORAGE_CORRUPT, InstalledPlanHealth.CORRUPT)
    val activeAlarmArmed = requireBoolean(root, "activeAlarmArmed", "installedPlanSnapshot", PlanErrorCode.PLAN_STORAGE_CORRUPT, InstalledPlanHealth.CORRUPT)

    val snapshot = InstalledPlanSnapshot(
      schemaVersion = schemaVersion,
      active = active,
      plan = plan,
      currentSegmentIndex = currentSegmentIndex,
      highestPlanGeneration = highestPlanGeneration,
      activeAlarmArmed = activeAlarmArmed,
    )
    snapshot.validate()?.let { reason ->
      throw InstalledPlanException(
        PlanErrorCode.PLAN_STORAGE_CORRUPT,
        reason,
        health = InstalledPlanHealth.CORRUPT,
      )
    }
    return snapshot
  }

  private fun decodePlanObject(map: Map<String, Any?>): TransitionPlan {
    assertExactKeys(map, PLAN_KEYS, "plan", PlanErrorCode.INVALID_PLAN, null)

    val schemaVersion = requireInt(map, "schemaVersion", "plan", PlanErrorCode.INVALID_PLAN, null)
    if (schemaVersion != InstalledPlanConstants.SCHEMA_VERSION) {
      throw InstalledPlanException(
        PlanErrorCode.INVALID_PLAN,
        "Unsupported plan schemaVersion: $schemaVersion",
      )
    }
    val planId = requireString(map, "planId", "plan", PlanErrorCode.INVALID_PLAN, null)
    val planGeneration = requireLong(map, "planGeneration", "plan", PlanErrorCode.INVALID_PLAN, null)
    val createdAtMs = requireLong(map, "createdAtMs", "plan", PlanErrorCode.INVALID_PLAN, null)
    val sourceAggregateRevision = requireLong(map, "sourceAggregateRevision", "plan", PlanErrorCode.INVALID_PLAN, null)
    val soundEnabled = requireBoolean(map, "soundEnabled", "plan", PlanErrorCode.INVALID_PLAN, null)

    val rawSegments = map["segments"] as? List<*>
      ?: throw InstalledPlanException(PlanErrorCode.INVALID_PLAN, "plan.segments must be a JSON array")
    if (rawSegments.isEmpty()) {
      throw InstalledPlanException(PlanErrorCode.INVALID_PLAN, "plan.segments must be non-empty")
    }
    if (rawSegments.size > InstalledPlanConstants.MAX_SEGMENTS) {
      throw InstalledPlanException(
        PlanErrorCode.INVALID_PLAN,
        "plan.segments length (${rawSegments.size}) exceeds maxSegments (${InstalledPlanConstants.MAX_SEGMENTS})",
      )
    }

    val segments = ArrayList<TransitionSegment>(rawSegments.size)
    for (i in rawSegments.indices) {
      val item = asJsonObject(rawSegments[i], "plan.segments[$i]", PlanErrorCode.INVALID_PLAN, null)
      segments.add(decodeSegment(item, "plan.segments[$i]"))
    }

    val terminalObj = asJsonObject(map["terminalState"], "plan.terminalState", PlanErrorCode.INVALID_PLAN, null)
    val terminalState = decodeTerminalState(terminalObj)

    return TransitionPlan(
      schemaVersion = schemaVersion,
      planId = planId,
      planGeneration = planGeneration,
      createdAtMs = createdAtMs,
      sourceAggregateRevision = sourceAggregateRevision,
      soundEnabled = soundEnabled,
      segments = segments,
      terminalState = terminalState,
    )
  }

  private fun decodeSegment(map: Map<String, Any?>, path: String): TransitionSegment {
    assertExactKeys(map, SEGMENT_KEYS, path, PlanErrorCode.INVALID_PLAN, null)
    val modeRaw = requireString(map, "mode", path, PlanErrorCode.INVALID_PLAN, null)
    val mode = NativeTimerMode.tryFromId(modeRaw)
      ?: throw InstalledPlanException(PlanErrorCode.INVALID_PLAN, "$path.mode is invalid: '$modeRaw'")

    return TransitionSegment(
      segmentIndex = requireInt(map, "segmentIndex", path, PlanErrorCode.INVALID_PLAN, null),
      segmentId = requireString(map, "segmentId", path, PlanErrorCode.INVALID_PLAN, null),
      mode = mode,
      cycleCount = requireInt(map, "cycleCount", path, PlanErrorCode.INVALID_PLAN, null),
      startMs = requireLong(map, "startMs", path, PlanErrorCode.INVALID_PLAN, null),
      endMs = requireLong(map, "endMs", path, PlanErrorCode.INVALID_PLAN, null),
      durationSeconds = requireInt(map, "durationSeconds", path, PlanErrorCode.INVALID_PLAN, null),
      autoStartNext = requireBoolean(map, "autoStartNext", path, PlanErrorCode.INVALID_PLAN, null),
    )
  }

  private fun decodeTerminalState(map: Map<String, Any?>): TerminalPausedState {
    assertExactKeys(map, TERMINAL_STATE_KEYS, "plan.terminalState", PlanErrorCode.INVALID_PLAN, null)
    val modeRaw = requireString(map, "mode", "plan.terminalState", PlanErrorCode.INVALID_PLAN, null)
    val mode = NativeTimerMode.tryFromId(modeRaw)
      ?: throw InstalledPlanException(
        PlanErrorCode.INVALID_PLAN,
        "plan.terminalState.mode is invalid: '$modeRaw'",
      )
    val stopReasonRaw = requireString(map, "stopReason", "plan.terminalState", PlanErrorCode.INVALID_PLAN, null)
    val stopReason = TransitionPlanStopReason.tryFromId(stopReasonRaw)
      ?: throw InstalledPlanException(
        PlanErrorCode.INVALID_PLAN,
        "plan.terminalState.stopReason is invalid: '$stopReasonRaw'",
      )

    return TerminalPausedState(
      mode = mode,
      cycleCount = requireInt(map, "cycleCount", "plan.terminalState", PlanErrorCode.INVALID_PLAN, null),
      remainingSeconds = requireInt(map, "remainingSeconds", "plan.terminalState", PlanErrorCode.INVALID_PLAN, null),
      stopReason = stopReason,
    )
  }

  private fun appendPlan(sb: StringBuilder, plan: TransitionPlan) {
    sb.append('{')
    appendField(sb, "schemaVersion", plan.schemaVersion, first = true)
    appendStringField(sb, "planId", plan.planId)
    appendLongField(sb, "planGeneration", plan.planGeneration)
    appendLongField(sb, "createdAtMs", plan.createdAtMs)
    appendLongField(sb, "sourceAggregateRevision", plan.sourceAggregateRevision)
    appendBooleanField(sb, "soundEnabled", plan.soundEnabled)
    sb.append(",\"segments\":[")
    for (i in plan.segments.indices) {
      if (i > 0) sb.append(',')
      appendSegment(sb, plan.segments[i])
    }
    sb.append("],\"terminalState\":")
    appendTerminalState(sb, plan.terminalState)
    sb.append('}')
  }

  private fun appendSegment(sb: StringBuilder, segment: TransitionSegment) {
    sb.append('{')
    appendField(sb, "segmentIndex", segment.segmentIndex, first = true)
    appendStringField(sb, "segmentId", segment.segmentId)
    appendStringField(sb, "mode", segment.mode.id)
    appendField(sb, "cycleCount", segment.cycleCount)
    appendLongField(sb, "startMs", segment.startMs)
    appendLongField(sb, "endMs", segment.endMs)
    appendField(sb, "durationSeconds", segment.durationSeconds)
    appendBooleanField(sb, "autoStartNext", segment.autoStartNext)
    sb.append('}')
  }

  private fun appendTerminalState(sb: StringBuilder, terminal: TerminalPausedState) {
    sb.append('{')
    appendStringField(sb, "mode", terminal.mode.id, first = true)
    appendField(sb, "cycleCount", terminal.cycleCount)
    appendField(sb, "remainingSeconds", terminal.remainingSeconds)
    appendStringField(sb, "stopReason", terminal.stopReason.id)
    sb.append('}')
  }

  private fun appendField(sb: StringBuilder, name: String, value: Int, first: Boolean = false) {
    if (!first) sb.append(',')
    appendJsonString(sb, name)
    sb.append(':')
    sb.append(value)
  }

  private fun appendLongField(sb: StringBuilder, name: String, value: Long, first: Boolean = false) {
    if (!first) sb.append(',')
    appendJsonString(sb, name)
    sb.append(':')
    sb.append(value)
  }

  private fun appendBooleanField(sb: StringBuilder, name: String, value: Boolean, first: Boolean = false) {
    if (!first) sb.append(',')
    appendJsonString(sb, name)
    sb.append(':')
    sb.append(if (value) "true" else "false")
  }

  private fun appendStringField(sb: StringBuilder, name: String, value: String, first: Boolean = false) {
    if (!first) sb.append(',')
    appendJsonString(sb, name)
    sb.append(':')
    appendJsonString(sb, value)
  }

  private fun appendJsonString(sb: StringBuilder, value: String) {
    sb.append('"')
    for (ch in value) {
      when (ch) {
        '"' -> sb.append("\\\"")
        '\\' -> sb.append("\\\\")
        '\b' -> sb.append("\\b")
        '\u000C' -> sb.append("\\f")
        '\n' -> sb.append("\\n")
        '\r' -> sb.append("\\r")
        '\t' -> sb.append("\\t")
        else -> {
          if (ch.code < 0x20) {
            sb.append(String.format("\\u%04x", ch.code))
          } else {
            sb.append(ch)
          }
        }
      }
    }
    sb.append('"')
  }

  @Suppress("UNCHECKED_CAST")
  private fun asJsonObject(
    value: Any?,
    path: String,
    errorCode: PlanErrorCode,
    health: InstalledPlanHealth?,
  ): Map<String, Any?> {
    if (value !is Map<*, *>) {
      throw InstalledPlanException(errorCode, "$path must be a JSON object", health = health)
    }
    return value as Map<String, Any?>
  }

  private fun assertExactKeys(
    map: Map<String, Any?>,
    expected: Set<String>,
    path: String,
    errorCode: PlanErrorCode,
    health: InstalledPlanHealth?,
  ) {
    for (key in map.keys) {
      if (key !in expected) {
        throw InstalledPlanException(errorCode, "Unexpected key '$key' in $path", health = health)
      }
    }
    for (key in expected) {
      if (!map.containsKey(key)) {
        throw InstalledPlanException(errorCode, "Missing required key '$key' in $path", health = health)
      }
    }
  }

  private fun requireString(
    map: Map<String, Any?>,
    key: String,
    path: String,
    errorCode: PlanErrorCode,
    health: InstalledPlanHealth?,
  ): String {
    val value = map[key]
    if (value !is String) {
      throw InstalledPlanException(errorCode, "$path.$key must be a string", health = health)
    }
    return value
  }

  private fun requireBoolean(
    map: Map<String, Any?>,
    key: String,
    path: String,
    errorCode: PlanErrorCode,
    health: InstalledPlanHealth?,
  ): Boolean {
    val value = map[key]
    if (value !is Boolean) {
      throw InstalledPlanException(errorCode, "$path.$key must be a boolean", health = health)
    }
    return value
  }

  private fun requireLong(
    map: Map<String, Any?>,
    key: String,
    path: String,
    errorCode: PlanErrorCode,
    health: InstalledPlanHealth?,
  ): Long {
    val value = map[key]
    if (value !is Long) {
      throw InstalledPlanException(errorCode, "$path.$key must be an integer", health = health)
    }
    return value
  }

  private fun requireInt(
    map: Map<String, Any?>,
    key: String,
    path: String,
    errorCode: PlanErrorCode,
    health: InstalledPlanHealth?,
  ): Int {
    val value = requireLong(map, key, path, errorCode, health)
    if (value < Int.MIN_VALUE.toLong() || value > Int.MAX_VALUE.toLong()) {
      throw InstalledPlanException(errorCode, "$path.$key overflows 32-bit integer: $value", health = health)
    }
    return value.toInt()
  }

  private class PlanJsonParser(
    private val input: String,
    private val corruptError: PlanErrorCode = PlanErrorCode.INVALID_PLAN,
    private val corruptHealth: InstalledPlanHealth? = null,
  ) {
    private var index = 0

    fun parseRootObject(): Map<String, Any?> {
      skipWhitespace()
      if (index >= input.length || input[index] != '{') {
        fail("Expected JSON object at root")
      }
      val root = parseObject(depth = 1)
      skipWhitespace()
      if (index != input.length) {
        fail("Unexpected trailing content at position $index")
      }
      return root
    }

    private fun parseValue(depth: Int): Any? {
      skipWhitespace()
      if (index >= input.length) {
        fail("Unexpected end of JSON input")
      }
      return when (input[index]) {
        '{' -> parseObject(depth + 1)
        '[' -> parseArray(depth + 1)
        '"' -> parseString()
        't' -> parseLiteral("true", true)
        'f' -> parseLiteral("false", false)
        'n' -> parseLiteral("null", null)
        '-', in '0'..'9' -> parseInteger()
        else -> fail("Unexpected token '${input[index]}' at position $index")
      }
    }

    private fun parseObject(depth: Int): Map<String, Any?> {
      if (depth > InstalledPlanConstants.MAX_JSON_DEPTH) {
        fail("JSON nesting depth exceeds limit (${InstalledPlanConstants.MAX_JSON_DEPTH})")
      }
      expect('{')
      skipWhitespace()
      val result = LinkedHashMap<String, Any?>()
      if (peek('}')) {
        index++
        return result
      }
      while (true) {
        skipWhitespace()
        if (!peek('"')) {
          fail("Expected string object key at position $index")
        }
        val key = parseString()
        if (result.containsKey(key)) {
          fail("Duplicate JSON key '$key'")
        }
        skipWhitespace()
        expect(':')
        val value = parseValue(depth)
        result[key] = value
        skipWhitespace()
        when {
          peek(',') -> {
            index++
            skipWhitespace()
            if (peek('}')) {
              fail("Trailing comma in JSON object at position $index")
            }
          }
          peek('}') -> {
            index++
            return result
          }
          else -> fail("Expected ',' or '}' in JSON object at position $index")
        }
      }
    }

    private fun parseArray(depth: Int): List<Any?> {
      if (depth > InstalledPlanConstants.MAX_JSON_DEPTH) {
        fail("JSON nesting depth exceeds limit (${InstalledPlanConstants.MAX_JSON_DEPTH})")
      }
      expect('[')
      skipWhitespace()
      val items = ArrayList<Any?>()
      if (peek(']')) {
        index++
        return items
      }
      while (true) {
        items.add(parseValue(depth))
        skipWhitespace()
        when {
          peek(',') -> {
            index++
            skipWhitespace()
            if (peek(']')) {
              fail("Trailing comma in JSON array at position $index")
            }
          }
          peek(']') -> {
            index++
            return items
          }
          else -> fail("Expected ',' or ']' in JSON array at position $index")
        }
      }
    }

    private fun parseString(): String {
      expect('"')
      val sb = StringBuilder()
      while (index < input.length) {
        val ch = input[index++]
        when (ch) {
          '"' -> return sb.toString()
          '\\' -> {
            if (index >= input.length) {
              fail("Unterminated escape sequence in JSON string")
            }
            when (val esc = input[index++]) {
              '"' -> sb.append('"')
              '\\' -> sb.append('\\')
              '/' -> sb.append('/')
              'b' -> sb.append('\b')
              'f' -> sb.append('\u000C')
              'n' -> sb.append('\n')
              'r' -> sb.append('\r')
              't' -> sb.append('\t')
              'u' -> sb.append(parseUnicodeEscape())
              else -> fail("Invalid escape sequence '\\$esc'")
            }
          }
          else -> {
            if (ch.code < 0x20) {
              fail("Unescaped control character in JSON string")
            }
            sb.append(ch)
          }
        }
        if (sb.length > InstalledPlanConstants.MAX_JSON_STRING_LENGTH) {
          fail("JSON string exceeds max length (${InstalledPlanConstants.MAX_JSON_STRING_LENGTH})")
        }
      }
      fail("Unterminated JSON string")
    }

    private fun parseUnicodeEscape(): Char {
      if (index + 4 > input.length) {
        fail("Incomplete unicode escape sequence")
      }
      var codePoint = 0
      repeat(4) {
        val hex = input[index++]
        val digit = when (hex) {
          in '0'..'9' -> hex - '0'
          in 'a'..'f' -> hex - 'a' + 10
          in 'A'..'F' -> hex - 'A' + 10
          else -> fail("Invalid hex digit '$hex' in unicode escape")
        }
        codePoint = (codePoint shl 4) or digit
      }
      return codePoint.toChar()
    }

    private fun parseInteger(): Long {
      val start = index
      if (peek('-')) {
        index++
      }
      if (index >= input.length || !input[index].isDigit()) {
        fail("Invalid JSON number at position $start")
      }
      val firstDigit = input[index]
      index++
      if (firstDigit == '0') {
        if (index < input.length && input[index].isDigit()) {
          fail("Leading zeros are not allowed in JSON numbers")
        }
      } else {
        while (index < input.length && input[index].isDigit()) {
          index++
        }
      }
      if (index < input.length && (input[index] == '.' || input[index] == 'e' || input[index] == 'E')) {
        fail("Non-integer JSON numbers are not allowed")
      }
      val raw = input.substring(start, index)
      return raw.toLongOrNull() ?: fail("JSON integer out of range: $raw")
    }

    private fun parseLiteral(literal: String, value: Any?): Any? {
      if (!input.startsWith(literal, startIndex = index)) {
        fail("Invalid JSON literal at position $index")
      }
      index += literal.length
      return value
    }

    private fun skipWhitespace() {
      while (index < input.length) {
        when (input[index]) {
          ' ', '\t', '\r', '\n' -> index++
          else -> return
        }
      }
    }

    private fun peek(expected: Char): Boolean = index < input.length && input[index] == expected

    private fun expect(expected: Char) {
      if (index >= input.length || input[index] != expected) {
        fail("Expected '$expected' at position $index")
      }
      index++
    }

    private fun fail(message: String): Nothing {
      throw InstalledPlanException(corruptError, message, health = corruptHealth)
    }
  }
}
