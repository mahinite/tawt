package dev.tawt.tawt.background

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException

/**
 * Pure-Kotlin dispatcher for `dev.tawt.tawt/background_control/v1` (Stage D2).
 *
 * Exposes only [BackgroundControlConstants.METHOD_CANCEL_LEGACY_NOTIFICATION_1001].
 * All unknown or future D3+ method names return [ChannelReply.notImplemented].
 */
class LegacyNotificationChannelDispatcher(
  private val cleaner: LegacyNotificationCleaner,
) {
  fun dispatch(method: String, arguments: Any?, reply: ChannelReply) {
    try {
      when (method) {
        BackgroundControlConstants.METHOD_CANCEL_LEGACY_NOTIFICATION_1001 -> {
          if (!hasNoArguments(arguments)) {
            reply.error(
              code = BackgroundControlConstants.ERROR_INVALID_ARGUMENT,
              message = "Method '$method' does not accept arguments",
              details = mapOf("errorCode" to BackgroundControlConstants.ERROR_INVALID_ARGUMENT),
            )
            return
          }
          val cleanupResult = cleaner.cancelLegacyNotification1001()
          reply.success(cleanupResult.toChannelMap())
        }

        else -> reply.notImplemented()
      }
    } catch (_: Exception) {
      // Never leak internal exception details or stack traces across the channel.
      reply.error(
        code = BackgroundControlConstants.ERROR_LEGACY_CLEANUP_FAILED,
        message = "Failed to cancel legacy notification 1001",
        details = mapOf("errorCode" to BackgroundControlConstants.ERROR_LEGACY_CLEANUP_FAILED),
      )
    }
  }

  private fun hasNoArguments(arguments: Any?): Boolean =
    arguments == null || (arguments is Map<*, *> && arguments.isEmpty())
}

/**
 * Android [MethodChannel.MethodCallHandler] for `dev.tawt.tawt/background_control/v1`.
 *
 * Mirrors [BackgroundEventsChannelHandler]'s executor + main-thread reply lifecycle.
 */
class LegacyNotificationChannelHandler(
  cleaner: LegacyNotificationCleaner,
  private val executor: ExecutorService = Executors.newSingleThreadExecutor { runnable ->
    Thread(runnable, "tawt-bg-control-channel").apply { isDaemon = true }
  },
  private val mainHandler: Handler = Handler(Looper.getMainLooper()),
) : MethodChannel.MethodCallHandler {
  private val dispatcher = LegacyNotificationChannelDispatcher(cleaner)

  override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
    val method = call.method
    val arguments = call.arguments
    try {
      executor.execute {
        dispatcher.dispatch(
          method = method,
          arguments = arguments,
          reply = object : ChannelReply {
            override fun success(resultValue: Any?) {
              postToMain { result.success(resultValue) }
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
          BackgroundControlConstants.ERROR_LEGACY_CLEANUP_FAILED,
          "Background control channel handler is shutting down",
          mapOf("errorCode" to BackgroundControlConstants.ERROR_LEGACY_CLEANUP_FAILED),
        )
      }
    }
  }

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
