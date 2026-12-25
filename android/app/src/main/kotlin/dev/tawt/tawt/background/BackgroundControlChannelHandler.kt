package dev.tawt.tawt.background

import android.Manifest
import android.app.Activity
import android.app.AlarmManager
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.atomic.AtomicBoolean

/** Approved method names exposed on `dev.tawt.tawt/background_control/v1` (Stage D2 + D3). */
object BackgroundControlChannelMethods {
  const val INSTALL_PLAN: String = "installPlan"
  const val CANCEL_PLAN: String = "cancelPlan"
  const val GET_BACKGROUND_STATUS: String = "getBackgroundStatus"
  const val CANCEL_LEGACY_NOTIFICATION_1001: String =
    BackgroundControlConstants.METHOD_CANCEL_LEGACY_NOTIFICATION_1001
  const val OPEN_EXACT_ALARM_SETTINGS: String = "openExactAlarmSettings"
  const val REQUEST_NOTIFICATION_PERMISSION: String = "requestNotificationPermission"
  const val PICK_SYSTEM_SOUND: String = "pickSystemSound"
}

/** Valid sound picker types accepted by `pickSystemSound(type)`. */
enum class SystemSoundType(val id: String) {
  NOTIFICATION("notification"),
  ALARM("alarm");

  companion object {
    fun tryFromId(id: String): SystemSoundType? =
      values().firstOrNull { it.id == id }
  }
}

/** Platform permission and capability snapshot returned inside `getBackgroundStatus`. */
data class PlatformBackgroundCapabilities(
  val sdkInt: Int,
  val notificationsEnabled: Boolean,
  val postNotificationsGranted: Boolean,
  val canScheduleExactAlarms: Boolean,
)

/** Result returned by `openExactAlarmSettings`. */
data class ExactAlarmSettingsResult(
  val opened: Boolean,
  val supported: Boolean,
) {
  fun toChannelMap(): Map<String, Any?> = mapOf(
    "opened" to opened,
    "supported" to supported,
  )
}

/** Result returned by `requestNotificationPermission`. */
data class NotificationPermissionResult(
  val granted: Boolean,
  val requested: Boolean,
  val supported: Boolean,
) {
  fun toChannelMap(): Map<String, Any?> = mapOf(
    "granted" to granted,
    "requested" to requested,
    "supported" to supported,
  )
}

/**
 * Pure-Kotlin platform bridge abstraction so [BackgroundControlChannelDispatcher]
 * is unit-testable on the JVM without Android framework stubs.
 */
interface BackgroundControlPlatformBridge {
  fun getCapabilities(): PlatformBackgroundCapabilities
  fun openExactAlarmSettings(): ExactAlarmSettingsResult
  fun requestNotificationPermission(): NotificationPermissionResult

  /**
   * Synchronous fallback hook preserved for existing JVM unit tests.
   * Production Android overrides [pickSystemSoundAsync].
   */
  fun pickSystemSound(type: SystemSoundType): String? {
    throw InstalledPlanException(
      PlanErrorCode.SOUND_PICKER_UNAVAILABLE,
      "System sound picker is unavailable in this environment",
    )
  }

  /**
   * Asynchronous system sound picker bridge (Stage D6).
   * Preserves the existing `{"type": ..., "uri": ...}` success payload and reports
   * cancellation via [PlanErrorCode.SOUND_PICKER_CANCELLED] and duplicate open
   * requests via [PlanErrorCode.SOUND_PICKER_BUSY].
   */
  fun pickSystemSoundAsync(
    type: SystemSoundType,
    onComplete: (resultUri: String?, error: InstalledPlanException?) -> Unit,
  ) {
    try {
      onComplete(pickSystemSound(type), null)
    } catch (e: InstalledPlanException) {
      onComplete(null, e)
    }
  }
}

/**
 * Pure-Kotlin dispatcher for `dev.tawt.tawt/background_control/v1` (Stage D3).
 *
 * Preserves Stage D2's exact `cancelLegacyNotification1001` contract while adding
 * the approved Stage D3 plan-store and OS-capability bridge methods.
 *
 * Security & reliability invariants:
 * - Accesses both the event journal and installed plan store exclusively through
 *   [BackgroundExecutionCoordinator] (single fair lock + clear-journal barrier).
 * - Strictly validates all method argument maps (exact keys, types, ranges).
 * - Returns [ChannelReply.notImplemented] for unknown methods.
 * - Never leaks unexpected native exception messages across the channel.
 */
class BackgroundControlChannelDispatcher(
  private val coordinator: BackgroundExecutionCoordinator,
  private val legacyCleaner: LegacyNotificationCleaner,
  private val platformBridge: BackgroundControlPlatformBridge,
) {
  fun dispatch(method: String, arguments: Any?, reply: ChannelReply) {
    try {
      when (method) {
        BackgroundControlChannelMethods.INSTALL_PLAN -> {
          val planJson = requireInstallPlanJson(arguments)
          val result = coordinator.installPlan(planJson)
          reply.success(result.toChannelMap())
        }

        BackgroundControlChannelMethods.CANCEL_PLAN -> {
          val (planGeneration, reason) = requireCancelPlanArguments(arguments)
          val result = coordinator.cancelPlan(planGeneration = planGeneration, reason = reason)
          reply.success(result.toChannelMap())
        }

        BackgroundControlChannelMethods.GET_BACKGROUND_STATUS -> {
          requireNoArguments(arguments, method)
          val capabilities = platformBridge.getCapabilities()
          val planStatus = coordinator.getInstalledPlanStatus()
          val journalStatus = coordinator.getJournalStatus()
          reply.success(serializeBackgroundStatus(capabilities, planStatus, journalStatus))
        }

        BackgroundControlChannelMethods.CANCEL_LEGACY_NOTIFICATION_1001 -> {
          requireNoArguments(arguments, method)
          try {
            val cleanupResult = legacyCleaner.cancelLegacyNotification1001()
            reply.success(cleanupResult.toChannelMap())
          } catch (_: Exception) {
            reply.error(
              code = BackgroundControlConstants.ERROR_LEGACY_CLEANUP_FAILED,
              message = "Failed to cancel legacy notification 1001",
              details = mapOf("errorCode" to BackgroundControlConstants.ERROR_LEGACY_CLEANUP_FAILED),
            )
          }
        }

        BackgroundControlChannelMethods.OPEN_EXACT_ALARM_SETTINGS -> {
          requireNoArguments(arguments, method)
          val result = platformBridge.openExactAlarmSettings()
          reply.success(result.toChannelMap())
        }

        BackgroundControlChannelMethods.REQUEST_NOTIFICATION_PERMISSION -> {
          requireNoArguments(arguments, method)
          val result = platformBridge.requestNotificationPermission()
          reply.success(result.toChannelMap())
        }

        BackgroundControlChannelMethods.PICK_SYSTEM_SOUND -> {
          val soundType = requireSoundType(arguments)
          val replied = AtomicBoolean(false)
          platformBridge.pickSystemSoundAsync(soundType) { selectedUri, error ->
            if (!replied.compareAndSet(false, true)) {
              return@pickSystemSoundAsync
            }
            if (error != null) {
              val details = LinkedHashMap<String, Any?>()
              details["errorCode"] = error.errorCode.code
              error.health?.let { details["health"] = it.id }
              reply.error(
                code = error.errorCode.code,
                message = error.message,
                details = details,
              )
            } else {
              reply.success(
                mapOf(
                  "type" to soundType.id,
                  "uri" to selectedUri,
                ),
              )
            }
          }
        }

        else -> reply.notImplemented()
      }
    } catch (e: InstalledPlanException) {
      val details = LinkedHashMap<String, Any?>()
      details["errorCode"] = e.errorCode.code
      e.health?.let { details["health"] = it.id }
      reply.error(
        code = e.errorCode.code,
        message = e.message,
        details = details,
      )
    } catch (e: NativeJournalException) {
      val details = LinkedHashMap<String, Any?>()
      details["errorCode"] = e.errorCode.code
      e.health?.let { details["health"] = it.id }
      e.pendingCount?.let { details["pendingCount"] = it }
      reply.error(
        code = e.errorCode.code,
        message = e.message,
        details = details,
      )
    } catch (_: Exception) {
      reply.error(
        code = PlanErrorCode.INTERNAL_ERROR.code,
        message = "Unexpected background control error",
        details = mapOf("errorCode" to PlanErrorCode.INTERNAL_ERROR.code),
      )
    }
  }

  private fun requireNoArguments(arguments: Any?, method: String) {
    if (arguments == null || (arguments is Map<*, *> && arguments.isEmpty())) {
      return
    }
    throw InstalledPlanException(
      PlanErrorCode.INVALID_ARGUMENT,
      "Method '$method' does not accept arguments",
    )
  }

  private fun requireInstallPlanJson(arguments: Any?): String {
    val map = requireArgumentMap(arguments, BackgroundControlChannelMethods.INSTALL_PLAN, setOf(KEY_PLAN_JSON))
    val rawJson = map[KEY_PLAN_JSON]
    if (rawJson !is String || rawJson.isBlank()) {
      throw InstalledPlanException(
        PlanErrorCode.INVALID_ARGUMENT,
        "installPlan requires a non-blank string 'planJson'",
      )
    }
    return rawJson
  }

  private fun requireCancelPlanArguments(arguments: Any?): Pair<Long, String> {
    val map = requireArgumentMap(
      arguments,
      BackgroundControlChannelMethods.CANCEL_PLAN,
      setOf(KEY_PLAN_GENERATION, KEY_REASON),
    )
    val rawGen = map[KEY_PLAN_GENERATION]
    val planGeneration = when (rawGen) {
      is Int -> rawGen.toLong()
      is Long -> rawGen
      else -> throw InstalledPlanException(
        PlanErrorCode.INVALID_ARGUMENT,
        "cancelPlan 'planGeneration' must be an exact integer",
      )
    }
    if (planGeneration < 0L) {
      throw InstalledPlanException(
        PlanErrorCode.INVALID_ARGUMENT,
        "cancelPlan 'planGeneration' must be non-negative, got $planGeneration",
      )
    }
    val rawReason = map[KEY_REASON]
    if (rawReason !is String || rawReason.isBlank() || rawReason != rawReason.trim()) {
      throw InstalledPlanException(
        PlanErrorCode.INVALID_ARGUMENT,
        "cancelPlan 'reason' must be a non-blank trimmed string",
      )
    }
    if (rawReason.length > InstalledPlanConstants.MAX_REASON_LENGTH) {
      throw InstalledPlanException(
        PlanErrorCode.INVALID_ARGUMENT,
        "cancelPlan 'reason' length exceeds max (${InstalledPlanConstants.MAX_REASON_LENGTH})",
      )
    }
    return planGeneration to rawReason
  }

  private fun requireSoundType(arguments: Any?): SystemSoundType {
    val map = requireArgumentMap(
      arguments,
      BackgroundControlChannelMethods.PICK_SYSTEM_SOUND,
      setOf(KEY_SOUND_TYPE),
    )
    val rawType = map[KEY_SOUND_TYPE] as? String
      ?: throw InstalledPlanException(
        PlanErrorCode.INVALID_ARGUMENT,
        "pickSystemSound 'type' must be 'notification' or 'alarm'",
      )
    return SystemSoundType.tryFromId(rawType)
      ?: throw InstalledPlanException(
        PlanErrorCode.INVALID_ARGUMENT,
        "Unsupported pickSystemSound type '$rawType'",
      )
  }

  private fun requireArgumentMap(
    arguments: Any?,
    method: String,
    expectedKeys: Set<String>,
  ): Map<*, *> {
    if (arguments !is Map<*, *>) {
      throw InstalledPlanException(
        PlanErrorCode.INVALID_ARGUMENT,
        "$method requires a Map argument",
      )
    }
    for (key in arguments.keys) {
      if (key !is String) {
        throw InstalledPlanException(
          PlanErrorCode.INVALID_ARGUMENT,
          "$method argument keys must be strings",
        )
      }
      if (key !in expectedKeys) {
        throw InstalledPlanException(
          PlanErrorCode.INVALID_ARGUMENT,
          "Unexpected argument '$key' for $method",
        )
      }
    }
    for (key in expectedKeys) {
      if (!arguments.containsKey(key)) {
        throw InstalledPlanException(
          PlanErrorCode.INVALID_ARGUMENT,
          "Missing required argument '$key' for $method",
        )
      }
    }
    return arguments
  }

  private fun serializeBackgroundStatus(
    capabilities: PlatformBackgroundCapabilities,
    planStatus: InstalledPlanStatus,
    journalStatus: JournalStatus,
  ): Map<String, Any?> {
    return mapOf(
      "schemaVersion" to InstalledPlanConstants.SCHEMA_VERSION,
      "sdkInt" to capabilities.sdkInt,
      "notificationsEnabled" to capabilities.notificationsEnabled,
      "postNotificationsGranted" to capabilities.postNotificationsGranted,
      "canScheduleExactAlarms" to capabilities.canScheduleExactAlarms,
      "installedPlan" to planStatus.toChannelMap(),
      "journal" to mapOf(
        "schemaVersion" to journalStatus.schemaVersion,
        "health" to journalStatus.health.id,
        "pendingCount" to journalStatus.pendingCount,
        "fileSizeBytes" to journalStatus.fileSizeBytes,
        "maxEvents" to journalStatus.maxEvents,
        "maxBytes" to journalStatus.maxBytes,
        "lastAssignedEventSeq" to journalStatus.lastAssignedEventSeq,
        "lastAckedEventSeq" to journalStatus.lastAckedEventSeq,
        "acceptedPlanGeneration" to journalStatus.acceptedPlanGeneration,
        "errorCode" to journalStatus.errorCode?.code,
        "errorMessage" to journalStatus.errorMessage,
      ),
    )
  }

  private companion object {
    const val KEY_PLAN_JSON = "planJson"
    const val KEY_PLAN_GENERATION = "planGeneration"
    const val KEY_REASON = "reason"
    const val KEY_SOUND_TYPE = "type"
  }
}

/**
 * Android implementation of [BackgroundControlPlatformBridge].
 *
 * Uses `applicationContext` for all queries and holds only a [WeakReference]
 * to the host [Activity] for triggering the runtime `POST_NOTIFICATIONS`
 * prompt on API 33+.
 */
class AndroidBackgroundControlPlatformBridge(
  context: Context,
  activity: Activity? = null,
  private val mainHandler: Handler = Handler(Looper.getMainLooper()),
  private val soundPreferences: SoundPreferencesStore = AndroidSoundPreferencesStore(context),
  private val notificationGateway: TimerNotificationGateway? = AndroidTimerNotificationManager(context),
) : BackgroundControlPlatformBridge {
  private val appContext: Context = context.applicationContext
  private var activityRef: WeakReference<Activity>? = activity?.let { WeakReference(it) }
  private val pickerLock = Any()
  private var pendingSoundCallback: ((String?, InstalledPlanException?) -> Unit)? = null
  private var pendingSoundType: SystemSoundType? = null

  fun getPendingPickerType(): SystemSoundType? = synchronized(pickerLock) { pendingSoundType }

  fun restorePendingPickerType(type: SystemSoundType?) {
    synchronized(pickerLock) {
      if (pendingSoundType == null) {
        pendingSoundType = type
      }
    }
  }

  fun clearActivity() {
    activityRef?.clear()
    activityRef = null
    val orphanCallback: ((String?, InstalledPlanException?) -> Unit)?
    synchronized(pickerLock) {
      orphanCallback = pendingSoundCallback
      pendingSoundCallback = null
      pendingSoundType = null
    }
    orphanCallback?.invoke(
      null,
      InstalledPlanException(
        PlanErrorCode.SOUND_PICKER_UNAVAILABLE,
        "Activity detached before sound picker completed",
      ),
    )
  }

  override fun getCapabilities(): PlatformBackgroundCapabilities {
    val sdkInt = Build.VERSION.SDK_INT
    val notificationsEnabled = try {
      NotificationManagerCompat.from(appContext).areNotificationsEnabled()
    } catch (_: Exception) {
      false
    }
    val postNotificationsGranted = if (sdkInt >= Build.VERSION_CODES.TIRAMISU) {
      ContextCompat.checkSelfPermission(
        appContext,
        Manifest.permission.POST_NOTIFICATIONS,
      ) == PackageManager.PERMISSION_GRANTED
    } else {
      notificationsEnabled
    }
    val canScheduleExactAlarms = if (sdkInt >= Build.VERSION_CODES.S) {
      val alarmManager = appContext.getSystemService(Context.ALARM_SERVICE) as? AlarmManager
      try {
        alarmManager?.canScheduleExactAlarms() == true
      } catch (_: Exception) {
        false
      }
    } else {
      true
    }
    return PlatformBackgroundCapabilities(
      sdkInt = sdkInt,
      notificationsEnabled = notificationsEnabled,
      postNotificationsGranted = postNotificationsGranted,
      canScheduleExactAlarms = canScheduleExactAlarms,
    )
  }

  override fun openExactAlarmSettings(): ExactAlarmSettingsResult {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
      return ExactAlarmSettingsResult(opened = false, supported = false)
    }
    val intent = Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM).apply {
      data = Uri.parse("package:${appContext.packageName}")
      addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    }
    return try {
      appContext.startActivity(intent)
      ExactAlarmSettingsResult(opened = true, supported = true)
    } catch (_: ActivityNotFoundException) {
      ExactAlarmSettingsResult(opened = false, supported = true)
    } catch (_: SecurityException) {
      ExactAlarmSettingsResult(opened = false, supported = true)
    }
  }

  override fun requestNotificationPermission(): NotificationPermissionResult {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
      val granted = try {
        NotificationManagerCompat.from(appContext).areNotificationsEnabled()
      } catch (_: Exception) {
        false
      }
      return NotificationPermissionResult(
        granted = granted,
        requested = false,
        supported = false,
      )
    }

    val alreadyGranted = ContextCompat.checkSelfPermission(
      appContext,
      Manifest.permission.POST_NOTIFICATIONS,
    ) == PackageManager.PERMISSION_GRANTED
    if (alreadyGranted) {
      return NotificationPermissionResult(
        granted = true,
        requested = false,
        supported = true,
      )
    }

    val activity = activityRef?.get() ?: return NotificationPermissionResult(
      granted = false,
      requested = false,
      supported = true,
    )
    if (activity.isFinishing || activity.isDestroyed) {
      return NotificationPermissionResult(
        granted = false,
        requested = false,
        supported = true,
      )
    }

    mainHandler.post {
      val current = activityRef?.get()
      if (current != null && !current.isFinishing && !current.isDestroyed) {
        current.requestPermissions(
          arrayOf(Manifest.permission.POST_NOTIFICATIONS),
          REQUEST_CODE_POST_NOTIFICATIONS,
        )
      }
    }
    return NotificationPermissionResult(
      granted = false,
      requested = true,
      supported = true,
    )
  }

  override fun pickSystemSoundAsync(
    type: SystemSoundType,
    onComplete: (resultUri: String?, error: InstalledPlanException?) -> Unit,
  ) {
    val activity = activityRef?.get()
    if (activity == null || activity.isFinishing || activity.isDestroyed) {
      onComplete(
        null,
        InstalledPlanException(
          PlanErrorCode.SOUND_PICKER_UNAVAILABLE,
          "Activity is unavailable to launch the system sound picker",
        ),
      )
      return
    }

    synchronized(pickerLock) {
      if (pendingSoundCallback != null) {
        onComplete(
          null,
          InstalledPlanException(
            PlanErrorCode.SOUND_PICKER_BUSY,
            "A system sound picker is already open",
          ),
        )
        return
      }
      pendingSoundCallback = onComplete
      pendingSoundType = type
    }

    val ringtoneType = when (type) {
      SystemSoundType.NOTIFICATION -> RingtoneManager.TYPE_NOTIFICATION
      SystemSoundType.ALARM -> RingtoneManager.TYPE_ALARM
    }
    val defaultUri = try {
      RingtoneManager.getDefaultUri(ringtoneType)
    } catch (_: Exception) {
      null
    }
    val existingStored = when (type) {
      SystemSoundType.NOTIFICATION -> soundPreferences.getNotificationSoundUri()
      SystemSoundType.ALARM -> soundPreferences.getAlarmSoundUri()
    }
    val existingUri = when (existingStored) {
      SystemSoundConstants.SILENT_URI -> null
      null -> defaultUri
      else -> try {
        Uri.parse(existingStored)
      } catch (_: Exception) {
        defaultUri
      }
    }

    val intent = Intent(RingtoneManager.ACTION_RINGTONE_PICKER).apply {
      putExtra(RingtoneManager.EXTRA_RINGTONE_TYPE, ringtoneType)
      putExtra(
        RingtoneManager.EXTRA_RINGTONE_TITLE,
        if (type == SystemSoundType.ALARM) "Alarm Sound" else "Notification Sound",
      )
      putExtra(RingtoneManager.EXTRA_RINGTONE_SHOW_DEFAULT, true)
      putExtra(RingtoneManager.EXTRA_RINGTONE_SHOW_SILENT, true)
      if (defaultUri != null) {
        putExtra(RingtoneManager.EXTRA_RINGTONE_DEFAULT_URI, defaultUri)
      }
      putExtra(RingtoneManager.EXTRA_RINGTONE_EXISTING_URI, existingUri)
    }

    mainHandler.post {
      val current = activityRef?.get()
      if (current == null || current.isFinishing || current.isDestroyed) {
        completePendingSoundPicker(
          null,
          InstalledPlanException(
            PlanErrorCode.SOUND_PICKER_UNAVAILABLE,
            "Activity became unavailable before launching the system sound picker",
          ),
        )
        return@post
      }
      try {
        current.startActivityForResult(intent, REQUEST_CODE_PICK_SOUND)
      } catch (_: ActivityNotFoundException) {
        completePendingSoundPicker(
          null,
          InstalledPlanException(
            PlanErrorCode.SOUND_PICKER_UNAVAILABLE,
            "No system sound picker is available on this device",
          ),
        )
      } catch (_: SecurityException) {
        completePendingSoundPicker(
          null,
          InstalledPlanException(
            PlanErrorCode.SOUND_PICKER_UNAVAILABLE,
            "System sound picker launch was denied",
          ),
        )
      } catch (_: Exception) {
        completePendingSoundPicker(
          null,
          InstalledPlanException(
            PlanErrorCode.SOUND_PICKER_UNAVAILABLE,
            "Failed to open system sound picker",
          ),
        )
      }
    }
  }

  /**
   * Handles the result delivered to `MainActivity.onActivityResult`.
   * Returns `true` if the request code belonged to Stage D6's sound picker.
   */
  fun handleActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
    if (requestCode != REQUEST_CODE_PICK_SOUND) {
      return false
    }
    val type: SystemSoundType?
    val callback: ((String?, InstalledPlanException?) -> Unit)?
    synchronized(pickerLock) {
      type = pendingSoundType
      callback = pendingSoundCallback
      pendingSoundType = null
      pendingSoundCallback = null
    }
    if (type == null || callback == null) {
      // Activity recreated while picker was open; no live MethodChannel result remains.
      return true
    }

    if (resultCode != Activity.RESULT_OK) {
      // Preserve previously saved selection untouched on cancel.
      callback.invoke(
        null,
        InstalledPlanException(
          PlanErrorCode.SOUND_PICKER_CANCELLED,
          "System sound picker was cancelled",
        ),
      )
      return true
    }

    val pickedUri = extractPickedUri(data)
    val ringtoneType = when (type) {
      SystemSoundType.NOTIFICATION -> RingtoneManager.TYPE_NOTIFICATION
      SystemSoundType.ALARM -> RingtoneManager.TYPE_ALARM
    }
    val defaultUri = try {
      RingtoneManager.getDefaultUri(ringtoneType)
    } catch (_: Exception) {
      null
    }
    val resolvedUri = resolvePickedSoundUri(pickedUri?.toString(), defaultUri?.toString())
    when (type) {
      SystemSoundType.NOTIFICATION -> {
        soundPreferences.setNotificationSoundUri(resolvedUri)
        notificationGateway?.syncTransitionChannel(resolvedUri)
      }
      SystemSoundType.ALARM -> {
        soundPreferences.setAlarmSoundUri(resolvedUri)
      }
    }
    callback.invoke(resolvedUri, null)
    return true
  }

  private fun completePendingSoundPicker(uri: String?, error: InstalledPlanException?) {
    val callback: ((String?, InstalledPlanException?) -> Unit)?
    synchronized(pickerLock) {
      callback = pendingSoundCallback
      pendingSoundCallback = null
      pendingSoundType = null
    }
    callback?.invoke(uri, error)
  }

  private fun extractPickedUri(data: Intent?): Uri? {
    if (data == null) return null
    return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
      data.getParcelableExtra(RingtoneManager.EXTRA_RINGTONE_PICKED_URI, Uri::class.java)
    } else {
      @Suppress("DEPRECATION")
      data.getParcelableExtra(RingtoneManager.EXTRA_RINGTONE_PICKED_URI)
    }
  }

  companion object {
    const val REQUEST_CODE_POST_NOTIFICATIONS: Int = 4301
    const val REQUEST_CODE_PICK_SOUND: Int = 4302

    /**
     * Pure-Kotlin mapping for `EXTRA_RINGTONE_PICKED_URI`:
     * - `null` (user selected Silent with `SHOW_SILENT = true`) -> `"silent"`
     * - matches system default URI -> `null` (system default)
     * - any other URI -> verbatim URI string
     */
    internal fun resolvePickedSoundUri(
      pickedUriString: String?,
      defaultUriString: String?,
    ): String? {
      if (pickedUriString == null || pickedUriString.isBlank()) {
        return SystemSoundConstants.SILENT_URI
      }
      if (defaultUriString != null && pickedUriString == defaultUriString) {
        return null
      }
      return pickedUriString
    }
  }
}

/**
 * Android [MethodChannel.MethodCallHandler] for `dev.tawt.tawt/background_control/v1`.
 *
 * Offloads all coordinator/disk work to a dedicated single-thread daemon
 * [ExecutorService] and posts replies back on the main thread as required by
 * Flutter's platform channel contract.
 */
class BackgroundControlChannelHandler(
  coordinator: BackgroundExecutionCoordinator,
  legacyCleaner: LegacyNotificationCleaner,
  private val platformBridge: BackgroundControlPlatformBridge,
  private val executor: ExecutorService = Executors.newSingleThreadExecutor { runnable ->
    Thread(runnable, "tawt-bg-control-channel").apply { isDaemon = true }
  },
  private val mainHandler: Handler = Handler(Looper.getMainLooper()),
) : MethodChannel.MethodCallHandler {
  private val dispatcher = BackgroundControlChannelDispatcher(
    coordinator = coordinator,
    legacyCleaner = legacyCleaner,
    platformBridge = platformBridge,
  )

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
          PlanErrorCode.INTERNAL_ERROR.code,
          "Background control channel handler is shutting down",
          mapOf("errorCode" to PlanErrorCode.INTERNAL_ERROR.code),
        )
      }
    }
  }

  fun dispose() {
    (platformBridge as? AndroidBackgroundControlPlatformBridge)?.clearActivity()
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
