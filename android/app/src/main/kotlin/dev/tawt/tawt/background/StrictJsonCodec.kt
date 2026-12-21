package dev.tawt.tawt.background

import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import java.nio.charset.StandardCharsets

/**
 * Pure-Kotlin, zero-dependency strict JSON codec for [JournalSnapshot].
 *
 * Enforces:
 * - RFC 8259 syntax without trailing garbage, comments, or trailing commas.
 * - Duplicate object-key rejection at every nesting level.
 * - Strict integer-only numeric decoding (rejects decimals, exponents, `-0`,
 *   leading zeros, and overflow outside `Long`/`Int`).
 * - Exact required/allowed field sets with zero silent defaults.
 * - Strict UTF-8 decoding (rejects malformed byte sequences).
 * - Bounded recursion depth, string length, and UTF-8 serialized byte size.
 */
object StrictJsonCodec {
  private val SNAPSHOT_KEYS = setOf(
    "schemaVersion",
    "lastAssignedEventSeq",
    "lastAckedEventSeq",
    "acceptedPlanState",
    "recentAcceptedInterruptionIds",
    "events",
  )

  private val ACCEPTED_PLAN_STATE_KEYS = setOf(
    "planId",
    "planGeneration",
    "finalSegmentIndex",
    "lastAcceptedBoundarySegmentIndex",
    "planExhaustedAccepted",
    "lastAcceptedTransitionSegmentIndex",
  )

  private val EVENT_KEYS = setOf(
    "schemaVersion",
    "eventSeq",
    "eventId",
    "type",
    "planId",
    "planGeneration",
    "segmentId",
    "segmentIndex",
    "expectedMode",
    "expectedCycleCount",
    "scheduledAtMs",
    "occurredAtMs",
  )

  /** Serializes and validates [snapshot] to UTF-8 JSON bytes within [JournalConstants.MAX_SERIALIZED_BYTES]. */
  fun encodeSnapshotBytes(snapshot: JournalSnapshot): ByteArray {
    val json = encodeSnapshot(snapshot)
    return json.toByteArray(StandardCharsets.UTF_8)
  }

  /** Serializes and validates [snapshot] to a JSON string within [JournalConstants.MAX_SERIALIZED_BYTES]. */
  fun encodeSnapshot(snapshot: JournalSnapshot): String {
    snapshot.validate()?.let {
      throw NativeJournalException(
        JournalErrorCode.JOURNAL_CORRUPT,
        "Refusing to serialize invalid JournalSnapshot: $it",
        health = JournalHealth.CORRUPT,
      )
    }

    val sb = StringBuilder(256 + snapshot.events.size * 220)
    sb.append('{')
    appendIntField(sb, "schemaVersion", snapshot.schemaVersion, first = true)
    appendLongField(sb, "lastAssignedEventSeq", snapshot.lastAssignedEventSeq)
    appendLongField(sb, "lastAckedEventSeq", snapshot.lastAckedEventSeq)

    sb.append(",\"acceptedPlanState\":")
    writeAcceptedPlanState(sb, snapshot.acceptedPlanState)

    sb.append(",\"recentAcceptedInterruptionIds\":[")
    for (i in snapshot.recentAcceptedInterruptionIds.indices) {
      if (i > 0) sb.append(',')
      appendJsonString(sb, snapshot.recentAcceptedInterruptionIds[i])
    }
    sb.append(']')

    sb.append(",\"events\":[")
    for (i in snapshot.events.indices) {
      if (i > 0) sb.append(',')
      writeEventRecord(sb, snapshot.events[i])
    }
    sb.append("]}")

    val encoded = sb.toString()
    val byteLength = encoded.toByteArray(StandardCharsets.UTF_8).size
    if (byteLength > JournalConstants.MAX_SERIALIZED_BYTES) {
      throw NativeJournalException(
        JournalErrorCode.JOURNAL_FULL,
        "Serialized journal size ($byteLength bytes) exceeds MAX_SERIALIZED_BYTES (${JournalConstants.MAX_SERIALIZED_BYTES})",
        health = JournalHealth.FULL,
        pendingCount = snapshot.events.size,
      )
    }
    return encoded
  }

  /** Strictly decodes and validates UTF-8 [bytes] into a [JournalSnapshot]. */
  fun decodeSnapshotBytes(bytes: ByteArray): JournalSnapshot {
    if (bytes.isEmpty()) {
      throw corrupt("Journal file is empty")
    }
    if (bytes.size > JournalConstants.MAX_SERIALIZED_BYTES) {
      throw corrupt(
        "Journal size (${bytes.size} bytes) exceeds MAX_SERIALIZED_BYTES (${JournalConstants.MAX_SERIALIZED_BYTES})",
      )
    }
    val decoder = StandardCharsets.UTF_8.newDecoder()
      .onMalformedInput(CodingErrorAction.REPORT)
      .onUnmappableCharacter(CodingErrorAction.REPORT)
    val decoded = try {
      decoder.decode(ByteBuffer.wrap(bytes)).toString()
    } catch (e: CharacterCodingException) {
      throw corrupt("Journal contains invalid UTF-8 bytes", e)
    }
    return decodeSnapshot(decoded)
  }

  /** Strictly decodes and validates [rawJson] into a [JournalSnapshot]. */
  fun decodeSnapshot(rawJson: String): JournalSnapshot {
    if (rawJson.isBlank()) {
      throw corrupt("Journal JSON payload is empty or blank")
    }
    val byteLength = rawJson.toByteArray(StandardCharsets.UTF_8).size
    if (byteLength > JournalConstants.MAX_SERIALIZED_BYTES) {
      throw corrupt(
        "Journal size ($byteLength bytes) exceeds MAX_SERIALIZED_BYTES (${JournalConstants.MAX_SERIALIZED_BYTES})",
      )
    }

    val rootValue = StrictJsonParser(rawJson).parseRoot()
    val root = rootValue as? JsonValue.Obj
      ?: throw corrupt("Journal root must be a JSON object")

    requireExactKeys(root, SNAPSHOT_KEYS, "journal")

    val schemaVersion = requireInt(root, "schemaVersion", "journal")
    if (schemaVersion != JournalConstants.SCHEMA_VERSION) {
      throw corrupt("Unsupported journal schemaVersion: $schemaVersion")
    }
    val lastAssignedEventSeq = requireLong(root, "lastAssignedEventSeq", "journal")
    val lastAckedEventSeq = requireLong(root, "lastAckedEventSeq", "journal")

    val acceptedObj = root.fields["acceptedPlanState"] as? JsonValue.Obj
      ?: throw corrupt("acceptedPlanState must be a JSON object")
    val acceptedPlanState = decodeAcceptedPlanState(acceptedObj)

    val interruptionArray = root.fields["recentAcceptedInterruptionIds"] as? JsonValue.Arr
      ?: throw corrupt("recentAcceptedInterruptionIds must be a JSON array")
    val interruptionIds = ArrayList<String>(interruptionArray.items.size)
    for (i in interruptionArray.items.indices) {
      val item = interruptionArray.items[i] as? JsonValue.Str
        ?: throw corrupt("recentAcceptedInterruptionIds[$i] must be a JSON string")
      interruptionIds.add(item.value)
    }

    val eventsArray = root.fields["events"] as? JsonValue.Arr
      ?: throw corrupt("events must be a JSON array")
    val events = ArrayList<NativeEventRecord>(eventsArray.items.size)
    for (i in eventsArray.items.indices) {
      val item = eventsArray.items[i] as? JsonValue.Obj
        ?: throw corrupt("events[$i] must be a JSON object")
      events.add(decodeEventRecord(item, "events[$i]"))
    }

    val snapshot = JournalSnapshot(
      schemaVersion = schemaVersion,
      lastAssignedEventSeq = lastAssignedEventSeq,
      lastAckedEventSeq = lastAckedEventSeq,
      acceptedPlanState = acceptedPlanState,
      recentAcceptedInterruptionIds = interruptionIds,
      events = events,
    )

    snapshot.validate()?.let { throw corrupt(it) }
    return snapshot
  }

  private fun decodeAcceptedPlanState(obj: JsonValue.Obj): AcceptedPlanState {
    requireExactKeys(obj, ACCEPTED_PLAN_STATE_KEYS, "acceptedPlanState")

    val planId = requireNullableString(obj, "planId", "acceptedPlanState")
    val planGeneration = requireLong(obj, "planGeneration", "acceptedPlanState")
    val finalSegmentIndex = requireNullableInt(obj, "finalSegmentIndex", "acceptedPlanState")
    val lastBoundary = requireInt(obj, "lastAcceptedBoundarySegmentIndex", "acceptedPlanState")
    val planExhausted = requireBoolean(obj, "planExhaustedAccepted", "acceptedPlanState")
    val lastTransition = requireInt(obj, "lastAcceptedTransitionSegmentIndex", "acceptedPlanState")

    val state = AcceptedPlanState(
      planId = planId,
      planGeneration = planGeneration,
      finalSegmentIndex = finalSegmentIndex,
      lastAcceptedBoundarySegmentIndex = lastBoundary,
      planExhaustedAccepted = planExhausted,
      lastAcceptedTransitionSegmentIndex = lastTransition,
    )
    state.validate()?.let { throw corrupt(it) }
    return state
  }

  private fun decodeEventRecord(obj: JsonValue.Obj, context: String): NativeEventRecord {
    requireExactKeys(obj, EVENT_KEYS, context)

    val schemaVersion = requireInt(obj, "schemaVersion", context)
    if (schemaVersion != JournalConstants.SCHEMA_VERSION) {
      throw corrupt("Unsupported event schemaVersion at $context: $schemaVersion")
    }
    val eventSeq = requireLong(obj, "eventSeq", context)
    val eventId = requireString(obj, "eventId", context)
    val rawType = requireString(obj, "type", context)
    val type = NativeEventType.tryFromId(rawType)
      ?: throw corrupt("Unknown event type at $context: '$rawType'")

    val planId = requireNullableString(obj, "planId", context)
    val planGeneration = requireNullableLong(obj, "planGeneration", context)
    val segmentId = requireNullableString(obj, "segmentId", context)
    val segmentIndex = requireNullableInt(obj, "segmentIndex", context)
    val rawMode = requireNullableString(obj, "expectedMode", context)
    val expectedMode = if (rawMode == null) {
      null
    } else {
      NativeTimerMode.tryFromId(rawMode)
        ?: throw corrupt("Unknown expectedMode at $context: '$rawMode'")
    }
    val expectedCycleCount = requireNullableInt(obj, "expectedCycleCount", context)
    val scheduledAtMs = requireNullableLong(obj, "scheduledAtMs", context)
    val occurredAtMs = requireLong(obj, "occurredAtMs", context)

    val record = NativeEventRecord(
      schemaVersion = schemaVersion,
      eventSeq = eventSeq,
      eventId = eventId,
      type = type,
      planId = planId,
      planGeneration = planGeneration,
      segmentId = segmentId,
      segmentIndex = segmentIndex,
      expectedMode = expectedMode,
      expectedCycleCount = expectedCycleCount,
      scheduledAtMs = scheduledAtMs,
      occurredAtMs = occurredAtMs,
    )
    record.validate()?.let { throw corrupt("$context invalid: $it") }
    return record
  }

  private fun writeAcceptedPlanState(sb: StringBuilder, state: AcceptedPlanState) {
    sb.append('{')
    appendNullableStringField(sb, "planId", state.planId, first = true)
    appendLongField(sb, "planGeneration", state.planGeneration)
    appendNullableIntField(sb, "finalSegmentIndex", state.finalSegmentIndex)
    appendIntField(sb, "lastAcceptedBoundarySegmentIndex", state.lastAcceptedBoundarySegmentIndex)
    appendBooleanField(sb, "planExhaustedAccepted", state.planExhaustedAccepted)
    appendIntField(sb, "lastAcceptedTransitionSegmentIndex", state.lastAcceptedTransitionSegmentIndex)
    sb.append('}')
  }

  private fun writeEventRecord(sb: StringBuilder, event: NativeEventRecord) {
    sb.append('{')
    appendIntField(sb, "schemaVersion", event.schemaVersion, first = true)
    appendLongField(sb, "eventSeq", event.eventSeq)
    appendStringField(sb, "eventId", event.eventId)
    appendStringField(sb, "type", event.type.id)
    appendNullableStringField(sb, "planId", event.planId)
    appendNullableLongField(sb, "planGeneration", event.planGeneration)
    appendNullableStringField(sb, "segmentId", event.segmentId)
    appendNullableIntField(sb, "segmentIndex", event.segmentIndex)
    appendNullableStringField(sb, "expectedMode", event.expectedMode?.id)
    appendNullableIntField(sb, "expectedCycleCount", event.expectedCycleCount)
    appendNullableLongField(sb, "scheduledAtMs", event.scheduledAtMs)
    appendLongField(sb, "occurredAtMs", event.occurredAtMs)
    sb.append('}')
  }

  private fun appendKey(sb: StringBuilder, key: String, first: Boolean) {
    if (!first) sb.append(',')
    appendJsonString(sb, key)
    sb.append(':')
  }

  private fun appendIntField(sb: StringBuilder, key: String, value: Int, first: Boolean = false) {
    appendKey(sb, key, first)
    sb.append(value)
  }

  private fun appendNullableIntField(sb: StringBuilder, key: String, value: Int?, first: Boolean = false) {
    appendKey(sb, key, first)
    if (value == null) sb.append("null") else sb.append(value)
  }

  private fun appendLongField(sb: StringBuilder, key: String, value: Long, first: Boolean = false) {
    appendKey(sb, key, first)
    sb.append(value)
  }

  private fun appendNullableLongField(sb: StringBuilder, key: String, value: Long?, first: Boolean = false) {
    appendKey(sb, key, first)
    if (value == null) sb.append("null") else sb.append(value)
  }

  private fun appendBooleanField(sb: StringBuilder, key: String, value: Boolean, first: Boolean = false) {
    appendKey(sb, key, first)
    sb.append(if (value) "true" else "false")
  }

  private fun appendStringField(sb: StringBuilder, key: String, value: String, first: Boolean = false) {
    appendKey(sb, key, first)
    appendJsonString(sb, value)
  }

  private fun appendNullableStringField(sb: StringBuilder, key: String, value: String?, first: Boolean = false) {
    appendKey(sb, key, first)
    if (value == null) sb.append("null") else appendJsonString(sb, value)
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
            sb.append("\\u")
            sb.append(ch.code.toString(16).padStart(4, '0'))
          } else {
            sb.append(ch)
          }
        }
      }
    }
    sb.append('"')
  }

  private fun requireExactKeys(obj: JsonValue.Obj, expected: Set<String>, context: String) {
    for (key in expected) {
      if (!obj.fields.containsKey(key)) {
        throw corrupt("Missing required field '$key' in $context")
      }
    }
    for (key in obj.fields.keys) {
      if (key !in expected) {
        throw corrupt("Unexpected field '$key' in $context")
      }
    }
  }

  private fun requireLong(obj: JsonValue.Obj, key: String, context: String): Long {
    val value = obj.fields[key]
    if (value !is JsonValue.IntNum) {
      throw corrupt("Field '$key' in $context must be an integer")
    }
    return value.value
  }

  private fun requireNullableLong(obj: JsonValue.Obj, key: String, context: String): Long? {
    val value = obj.fields[key]
    if (value is JsonValue.Null) return null
    if (value !is JsonValue.IntNum) {
      throw corrupt("Field '$key' in $context must be an integer or null")
    }
    return value.value
  }

  private fun requireInt(obj: JsonValue.Obj, key: String, context: String): Int {
    val longVal = requireLong(obj, key, context)
    if (longVal < Int.MIN_VALUE.toLong() || longVal > Int.MAX_VALUE.toLong()) {
      throw corrupt("Field '$key' in $context is out of 32-bit Int range: $longVal")
    }
    return longVal.toInt()
  }

  private fun requireNullableInt(obj: JsonValue.Obj, key: String, context: String): Int? {
    val longVal = requireNullableLong(obj, key, context) ?: return null
    if (longVal < Int.MIN_VALUE.toLong() || longVal > Int.MAX_VALUE.toLong()) {
      throw corrupt("Field '$key' in $context is out of 32-bit Int range: $longVal")
    }
    return longVal.toInt()
  }

  private fun requireBoolean(obj: JsonValue.Obj, key: String, context: String): Boolean {
    val value = obj.fields[key]
    if (value !is JsonValue.Bool) {
      throw corrupt("Field '$key' in $context must be a boolean")
    }
    return value.value
  }

  private fun requireString(obj: JsonValue.Obj, key: String, context: String): String {
    val value = obj.fields[key]
    if (value !is JsonValue.Str) {
      throw corrupt("Field '$key' in $context must be a string")
    }
    return value.value
  }

  private fun requireNullableString(obj: JsonValue.Obj, key: String, context: String): String? {
    val value = obj.fields[key]
    if (value is JsonValue.Null) return null
    if (value !is JsonValue.Str) {
      throw corrupt("Field '$key' in $context must be a string or null")
    }
    return value.value
  }

  private fun corrupt(message: String, cause: Throwable? = null): NativeJournalException =
    NativeJournalException(
      errorCode = JournalErrorCode.JOURNAL_CORRUPT,
      message = message,
      health = JournalHealth.CORRUPT,
      cause = cause,
    )

  private sealed interface JsonValue {
    data object Null : JsonValue
    data class Bool(val value: Boolean) : JsonValue
    data class IntNum(val value: Long) : JsonValue
    data class Str(val value: String) : JsonValue
    data class Arr(val items: List<JsonValue>) : JsonValue
    data class Obj(val fields: Map<String, JsonValue>) : JsonValue
  }

  private class StrictJsonParser(private val input: String) {
    private var pos: Int = 0

    fun parseRoot(): JsonValue {
      skipWhitespace()
      val value = parseValue(depth = 0)
      skipWhitespace()
      if (pos != input.length) {
        throw corrupt("Unexpected trailing content at index $pos")
      }
      return value
    }

    private fun parseValue(depth: Int): JsonValue {
      if (depth > JournalConstants.MAX_JSON_DEPTH) {
        throw corrupt("JSON nesting depth exceeds maximum (${JournalConstants.MAX_JSON_DEPTH})")
      }
      if (pos >= input.length) {
        throw corrupt("Unexpected end of JSON input at index $pos")
      }
      return when (val ch = input[pos]) {
        '{' -> parseObject(depth)
        '[' -> parseArray(depth)
        '"' -> JsonValue.Str(parseString())
        't' -> parseLiteral("true", JsonValue.Bool(true))
        'f' -> parseLiteral("false", JsonValue.Bool(false))
        'n' -> parseLiteral("null", JsonValue.Null)
        '-', in '0'..'9' -> JsonValue.IntNum(parseStrictLong())
        else -> throw corrupt("Unexpected character '$ch' at index $pos")
      }
    }

    private fun parseObject(depth: Int): JsonValue.Obj {
      expect('{')
      skipWhitespace()
      val fields = LinkedHashMap<String, JsonValue>()
      if (peek() == '}') {
        pos++
        return JsonValue.Obj(fields)
      }
      while (true) {
        skipWhitespace()
        if (peek() != '"') {
          throw corrupt("Expected quoted object key at index $pos")
        }
        val key = parseString()
        if (fields.containsKey(key)) {
          throw corrupt("Duplicate JSON object key '$key'")
        }
        skipWhitespace()
        expect(':')
        skipWhitespace()
        fields[key] = parseValue(depth + 1)
        skipWhitespace()
        when (peek()) {
          ',' -> {
            pos++
            skipWhitespace()
            if (peek() == '}') {
              throw corrupt("Trailing comma in JSON object at index $pos")
            }
          }
          '}' -> {
            pos++
            return JsonValue.Obj(fields)
          }
          else -> throw corrupt("Expected ',' or '}' in JSON object at index $pos")
        }
      }
    }

    private fun parseArray(depth: Int): JsonValue.Arr {
      expect('[')
      skipWhitespace()
      val items = ArrayList<JsonValue>()
      if (peek() == ']') {
        pos++
        return JsonValue.Arr(items)
      }
      while (true) {
        skipWhitespace()
        items.add(parseValue(depth + 1))
        skipWhitespace()
        when (peek()) {
          ',' -> {
            pos++
            skipWhitespace()
            if (peek() == ']') {
              throw corrupt("Trailing comma in JSON array at index $pos")
            }
          }
          ']' -> {
            pos++
            return JsonValue.Arr(items)
          }
          else -> throw corrupt("Expected ',' or ']' in JSON array at index $pos")
        }
      }
    }

    private fun parseString(): String {
      expect('"')
      val sb = StringBuilder()
      while (pos < input.length) {
        val ch = input[pos++]
        if (ch == '"') {
          return sb.toString()
        }
        if (ch.code < 0x20) {
          throw corrupt("Unescaped control character in JSON string at index ${pos - 1}")
        }
        val decoded = if (ch == '\\') parseEscape() else ch
        if (sb.length >= JournalConstants.MAX_JSON_STRING_LENGTH) {
          throw corrupt(
            "JSON string length exceeds maximum (${JournalConstants.MAX_JSON_STRING_LENGTH})",
          )
        }
        sb.append(decoded)
      }
      throw corrupt("Unterminated JSON string")
    }

    private fun parseEscape(): Char {
      if (pos >= input.length) {
        throw corrupt("Unterminated escape sequence in JSON string")
      }
      return when (val esc = input[pos++]) {
        '"' -> '"'
        '\\' -> '\\'
        '/' -> '/'
        'b' -> '\b'
        'f' -> '\u000C'
        'n' -> '\n'
        'r' -> '\r'
        't' -> '\t'
        'u' -> parseUnicodeEscape()
        else -> throw corrupt("Invalid JSON escape '\\$esc' at index ${pos - 1}")
      }
    }

    private fun parseUnicodeEscape(): Char {
      if (pos + 4 > input.length) {
        throw corrupt("Truncated \\u escape sequence at index $pos")
      }
      var value = 0
      for (i in 0 until 4) {
        val hex = input[pos++]
        val digit = when (hex) {
          in '0'..'9' -> hex - '0'
          in 'a'..'f' -> hex - 'a' + 10
          in 'A'..'F' -> hex - 'A' + 10
          else -> throw corrupt("Invalid hex digit '$hex' in \\u escape at index ${pos - 1}")
        }
        value = (value shl 4) or digit
      }
      return value.toChar()
    }

    private fun parseStrictLong(): Long {
      val start = pos
      val negative = peek() == '-'
      if (negative) {
        pos++
      }
      if (pos >= input.length) {
        throw corrupt("Incomplete JSON integer at index $start")
      }
      val firstDigit = input[pos]
      if (firstDigit !in '0'..'9') {
        throw corrupt("Invalid JSON integer at index $start")
      }
      if (firstDigit == '0') {
        pos++
        if (negative) {
          throw corrupt("Negative zero '-0' is not allowed at index $start")
        }
        if (pos < input.length && input[pos] in '0'..'9') {
          throw corrupt("Leading zeros are not allowed in JSON integer at index $start")
        }
      } else {
        while (pos < input.length && input[pos] in '0'..'9') {
          pos++
        }
      }

      // Reject decimal fractions and scientific exponents: all journal numbers are exact integers.
      if (pos < input.length && (input[pos] == '.' || input[pos] == 'e' || input[pos] == 'E')) {
        throw corrupt("Floating-point or scientific number is not allowed at index $start")
      }

      val token = input.substring(start, pos)
      return token.toLongOrNull()
        ?: throw corrupt("Integer value out of 64-bit Long range at index $start: '$token'")
    }

    private fun <T : JsonValue> parseLiteral(expected: String, result: T): T {
      if (!input.startsWith(expected, pos)) {
        throw corrupt("Invalid JSON literal at index $pos")
      }
      pos += expected.length
      return result
    }

    private fun skipWhitespace() {
      while (pos < input.length) {
        when (input[pos]) {
          ' ', '\t', '\n', '\r' -> pos++
          else -> return
        }
      }
    }

    private fun expect(expected: Char) {
      if (pos >= input.length || input[pos] != expected) {
        throw corrupt("Expected '$expected' at index $pos")
      }
      pos++
    }

    private fun peek(): Char? = if (pos < input.length) input[pos] else null
  }
}
