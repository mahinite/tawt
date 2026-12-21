package dev.tawt.tawt.background

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException

/** Approved method names exposed on `dev.tawt.tawt/background_events/v1`. */
object BackgroundEventsChannelMethods {
  const val GET_PENDING_EVENTS: String = "getPendingEvents"
  const val ACKNOWLEDGE_EVENTS: String = "acknowledgeEvents"
  const val HAS_PENDING_EVENTS: String = "hasPendingEvents"
  const val GET_JOURNAL_STATUS: String = "getJournalStatus"
}

/**
 * Pure-Kotlin result sink decoupled from Flutter's `MethodChannel.Result` so
 * request validation, response shaping, and error mapping are directly testable
 * on the JVM without Android framework stubs.
 */
interface ChannelReply {
  fun success(result: Any?)
  fun error(code: String, message: String, details: Map<String, Any?>?)
  fun notImplemented()
}

/**
 * Pure-Kotlin dispatcher for `dev.tawt.tawt/background_events/v1`.
 *
 * Security & reliability invariants:
 * - Accesses the journal exclusively through [BackgroundExecutionCoordinator].
 * - Rejects unknown methods with [ChannelReply.notImplemented].
 * - Rejects malformed, extra-key, missing-key, or wrong-typed arguments strictly
 *   with [JournalErrorCode.INVALID_ARGUMENT].
 * - Never exposes mutating append, bounds-registration, or raw file methods.
 * - Never leaks unexpected native exceptions across the channel boundary.
 */
class BackgroundEventsChannelDispatcher(
  private val coordinator: BackgroundExecutionCoordinator,
) {
  fun dispatch(method: String, arguments: Any?, reply: ChannelReply) {
    try {
      when (method) {
        BackgroundEventsChannelMethods.GET_PENDING_EVENTS -> {
          requireNoArguments(arguments, method)
          val batch = coordinator.readPendingEvents()
          reply.success(serializePendingBatch(batch))
        }

        BackgroundEventsChannelMethods.ACKNOWLEDGE_EVENTS -> {
          val throughEventSeq = requireAcknowledgeSequence(arguments)
          val result = coordinator.acknowledgeThrough(throughEventSeq)
          reply.success(serializeAckResult(result))
        }

        BackgroundEventsChannelMethods.HAS_PENDING_EVENTS -> {
          requireNoArguments(arguments, method)
          reply.success(coordinator.hasPendingEvents())
        }

        BackgroundEventsChannelMethods.GET_JOURNAL_STATUS -> {
          requireNoArguments(arguments, method)
          val status = coordinator.getJournalStatus()
          reply.success(serializeJournalStatus(status))
        }

        else -> reply.notImplemented()
      }
    } catch (e: NativeJournalException) {
      reply.error(
        code = e.errorCode.code,
        message = e.message,
        details = serializeErrorDetails(e),
      )
    } catch (_: Exception) {
      // Never leak unexpected internal exception details or stack traces.
      reply.error(
        code = JournalErrorCode.JOURNAL_IO_ERROR.code,
        message = "Unexpected native background journal error",
        details = mapOf("errorCode" to JournalErrorCode.JOURNAL_IO_ERROR.code),
      )
    }
  }

  private fun requireNoArguments(arguments: Any?, method: String) {
    if (arguments == null) {
      return
    }
    if (arguments is Map<*, *> && arguments.isEmpty()) {
      return
    }
    throw NativeJournalException(
      JournalErrorCode.INVALID_ARGUMENT,
      "Method '$method' does not accept arguments",
    )
  }

  private fun requireAcknowledgeSequence(arguments: Any?): Long {
    if (arguments !is Map<*, *>) {
      throw NativeJournalException(
        JournalErrorCode.INVALID_ARGUMENT,
        "acknowledgeEvents requires a Map containing 'throughEventSeq'",
      )
    }
    for (key in arguments.keys) {
      if (key !is String) {
        throw NativeJournalException(
          JournalErrorCode.INVALID_ARGUMENT,
          "acknowledgeEvents argument keys must be strings",
        )
      }
      if (key != KEY_THROUGH_EVENT_SEQ) {
        throw NativeJournalException(
          JournalErrorCode.INVALID_ARGUMENT,
          "Unexpected argument '$key' for acknowledgeEvents",
        )
      }
    }
    if (!arguments.containsKey(KEY_THROUGH_EVENT_SEQ)) {
      throw NativeJournalException(
        JournalErrorCode.INVALID_ARGUMENT,
        "Missing required argument 'throughEventSeq'",
      )
    }

    val rawValue = arguments[KEY_THROUGH_EVENT_SEQ]
    val value = when (rawValue) {
      is Int -> rawValue.toLong()
      is Long -> rawValue
      else -> throw NativeJournalException(
        JournalErrorCode.INVALID_ARGUMENT,
        "throughEventSeq must be an exact integer",
      )
    }
    if (value < 0L) {
      throw NativeJournalException(
        JournalErrorCode.INVALID_ARGUMENT,
        "throughEventSeq must be non-negative, got $value",
      )
    }
    return value
  }

  private fun serializePendingBatch(batch: PendingEventsBatch): Map<String, Any?> {
    return mapOf(
      "schemaVersion" to batch.schemaVersion,
      "lastAssignedEventSeq" to batch.lastAssignedEventSeq,
      "lastAckedEventSeq" to batch.lastAckedEventSeq,
      "health" to batch.health.id,
      "events" to batch.events.map(::serializeEventRecord),
    )
  }

  private fun serializeEventRecord(event: NativeEventRecord): Map<String, Any?> {
    return mapOf(
      "schemaVersion" to event.schemaVersion,
      "eventSeq" to event.eventSeq,
      "eventId" to event.eventId,
      "type" to event.type.id,
      "planId" to event.planId,
      "planGeneration" to event.planGeneration,
      "segmentId" to event.segmentId,
      "segmentIndex" to event.segmentIndex,
      "expectedMode" to event.expectedMode?.id,
      "expectedCycleCount" to event.expectedCycleCount,
      "scheduledAtMs" to event.scheduledAtMs,
      "occurredAtMs" to event.occurredAtMs,
    )
  }

  private fun serializeAckResult(result: AcknowledgeEventsResult): Map<String, Any?> {
    return mapOf(
      "schemaVersion" to result.schemaVersion,
      "ackedThroughEventSeq" to result.ackedThroughEventSeq,
      "removedCount" to result.removedCount,
      "remainingCount" to result.remainingCount,
      "health" to result.health.id,
    )
  }

  private fun serializeJournalStatus(status: JournalStatus): Map<String, Any?> {
    return mapOf(
      "schemaVersion" to status.schemaVersion,
      "health" to status.health.id,
      "pendingCount" to status.pendingCount,
      "fileSizeBytes" to status.fileSizeBytes,
      "maxEvents" to status.maxEvents,
      "maxBytes" to status.maxBytes,
      "lastAssignedEventSeq" to status.lastAssignedEventSeq,
      "lastAckedEventSeq" to status.lastAckedEventSeq,
      "acceptedPlanGeneration" to status.acceptedPlanGeneration,
      "errorCode" to status.errorCode?.code,
      "errorMessage" to status.errorMessage,
    )
  }

  private fun serializeErrorDetails(exception: NativeJournalException): Map<String, Any?> {
    val details = LinkedHashMap<String, Any?>()
    details["errorCode"] = exception.errorCode.code
    exception.health?.let { details["health"] = it.id }
    exception.pendingCount?.let { details["pendingCount"] = it }
    return details
  }

  private companion object {
    const val KEY_THROUGH_EVENT_SEQ = "throughEventSeq"
  }
}

/**
 * Android [MethodChannel.MethodCallHandler] for `dev.tawt.tawt/background_events/v1`.
 *
 * Offloads all coordinator/disk work to a dedicated single-thread
 * [ExecutorService] and posts replies back on the main thread as required by
 * Flutter's platform channel contract.
 */
class BackgroundEventsChannelHandler(
  coordinator: BackgroundExecutionCoordinator,
  private val executor: ExecutorService = Executors.newSingleThreadExecutor { runnable ->
    Thread(runnable, "tawt-bg-events-channel").apply { isDaemon = true }
  },
  private val mainHandler: Handler = Handler(Looper.getMainLooper()),
) : MethodChannel.MethodCallHandler {
  private val dispatcher = BackgroundEventsChannelDispatcher(coordinator)

  override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
    val method = call.method
    val arguments = call.arguments
    try {
      executor.execute {
        dispatcher.dispatch(
          method = method,
          arguments = arguments,
          reply = object : ChannelReply {
            override fun success(value: Any?) {
              postToMain { result.success(value) }
            }

            override fun error(code: String, message: String, details: Map<String, Any?>?) {
              postToMain { result.error(code, message, details) }
            }

            override fun notImplemented() {
              postToMain { result.notImplemented() }
            }
          },
        )
      }
    } catch (_: RejectedExecutionException) {
      postToMain {
        result.error(
          JournalErrorCode.JOURNAL_IO_ERROR.code,
          "Background events channel handler is shutting down",
          mapOf("errorCode" to JournalErrorCode.JOURNAL_IO_ERROR.code),
        )
      }
    }
  }

  /** Stops accepting new channel tasks without terminating the shared coordinator. */
  fun dispose() {
    executor.shutdown()
  }

  private fun postToMain(action: () -> Unit) {
    if (Looper.myLooper() == Looper.getMainLooper()) {
      action()
    } else {
      mainHandler.post(action)
    }
  }
}
