package dev.tawt.tawt.background

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Shared constants for Tawt's Stage D6 system sound selection and persistent
 * completion alarm playback.
 *
 * The safety timeout is fixed at 5 minutes (`300_000L` ms) with no
 * user-configurable timeout setting (implementation_plan.md Section 5.5).
 */
object SystemSoundConstants {
  const val SILENT_URI: String = "silent"
  const val PREFS_NAME: String = "tawt_sound_preferences"
  const val KEY_NOTIFICATION_SOUND_URI: String = "notificationSoundUri"
  const val KEY_ALARM_SOUND_URI: String = "alarmSoundUri"
  const val SAFETY_TIMEOUT_MS: Long = 300_000L
}

/** Pure-Kotlin store for the two approved Stage D6 sound URIs. */
interface SoundPreferencesStore {
  fun getNotificationSoundUri(): String?
  fun setNotificationSoundUri(uri: String?)
  fun getAlarmSoundUri(): String?
  fun setAlarmSoundUri(uri: String?)
}

/** Android [SoundPreferencesStore] backed by app-private `SharedPreferences`. */
class AndroidSoundPreferencesStore(
  context: Context,
) : SoundPreferencesStore {
  private val prefs = context.applicationContext.getSharedPreferences(
    SystemSoundConstants.PREFS_NAME,
    Context.MODE_PRIVATE,
  )

  override fun getNotificationSoundUri(): String? =
    normalizeStoredUri(prefs.getString(SystemSoundConstants.KEY_NOTIFICATION_SOUND_URI, null))

  override fun setNotificationSoundUri(uri: String?) {
    val normalized = normalizeStoredUri(uri)
    prefs.edit().apply {
      if (normalized == null) remove(SystemSoundConstants.KEY_NOTIFICATION_SOUND_URI)
      else putString(SystemSoundConstants.KEY_NOTIFICATION_SOUND_URI, normalized)
    }.apply()
  }

  override fun getAlarmSoundUri(): String? =
    normalizeStoredUri(prefs.getString(SystemSoundConstants.KEY_ALARM_SOUND_URI, null))

  override fun setAlarmSoundUri(uri: String?) {
    val normalized = normalizeStoredUri(uri)
    prefs.edit().apply {
      if (normalized == null) remove(SystemSoundConstants.KEY_ALARM_SOUND_URI)
      else putString(SystemSoundConstants.KEY_ALARM_SOUND_URI, normalized)
    }.apply()
  }

  private fun normalizeStoredUri(raw: String?): String? {
    if (raw == null || raw.isBlank()) return null
    return raw
  }
}

/** Classification of audio behavior for a single accepted boundary transition. */
enum class CompletionAudioKind {
  NONE,
  TRANSITION_ONCE,
  PERSISTENT_ALARM,
  COMPLETION_ONCE,
}

/** Pure-Kotlin policy mapping an accepted segment boundary to its D6 audio action. */
object CompletionAudioPolicy {
  fun classify(
    plan: TransitionPlan,
    segmentIndex: Int,
    isLateRecovery: Boolean = false,
  ): CompletionAudioKind {
    if (isLateRecovery || !plan.soundEnabled) {
      return CompletionAudioKind.NONE
    }
    if (segmentIndex !in plan.segments.indices) {
      return CompletionAudioKind.NONE
    }
    val segment = plan.segments[segmentIndex]
    if (segment.autoStartNext) {
      return CompletionAudioKind.TRANSITION_ONCE
    }
    return when (plan.terminalState.stopReason) {
      TransitionPlanStopReason.AUTO_START_DISABLED -> CompletionAudioKind.PERSISTENT_ALARM
      TransitionPlanStopReason.PLAN_EXHAUSTED -> CompletionAudioKind.COMPLETION_ONCE
    }
  }
}

/** Lifecycle state of [AlarmAudioController]. */
enum class AlarmAudioState {
  IDLE,
  PLAYING_ALARM,
  STOPPED_DISMISSED,
  STOPPED_TIMEOUT,
  STOPPED_INTERRUPTED,
  STOPPED_FAILED,
}

/** Reason why a persistent alarm stopped playing. */
enum class AlarmStopReason {
  USER_DISMISSED,
  SAFETY_TIMEOUT,
  INTERRUPTED,
  PLAYBACK_ERROR,
}

/** Outcome of [AlarmAudioController.startPersistentAlarm]. */
enum class AlarmAudioStartOutcome {
  STARTED,
  SKIPPED_SOUND_DISABLED,
  SKIPPED_SILENT,
  SKIPPED_DUPLICATE,
  FAILED,
}

data class AlarmAudioStartResult(
  val outcome: AlarmAudioStartOutcome,
  val resolvedUri: String? = null,
  val errorMessage: String? = null,
)

/** Outcome of [AlarmAudioController.dismissAlarm]. */
enum class AlarmDismissOutcome {
  DISMISSED,
  NOT_PLAYING,
  IGNORED_STALE_ALARM,
}

/** Handle returned by [AlarmTimeoutScheduler.schedule]. */
interface TimeoutHandle {
  fun cancel()
}

/** Pure-Kotlin timeout scheduler abstraction for JVM tests. */
interface AlarmTimeoutScheduler {
  fun schedule(delayMs: Long, onTimeout: () -> Unit): TimeoutHandle
}

/** Android [AlarmTimeoutScheduler] backed by a main-thread [Handler]. */
class AndroidAlarmTimeoutScheduler(
  private val handler: Handler = Handler(Looper.getMainLooper()),
) : AlarmTimeoutScheduler {
  override fun schedule(delayMs: Long, onTimeout: () -> Unit): TimeoutHandle {
    val cancelled = AtomicBoolean(false)
    val runnable = Runnable {
      if (!cancelled.get()) {
        onTimeout()
      }
    }
    handler.postDelayed(runnable, delayMs)
    return object : TimeoutHandle {
      override fun cancel() {
        if (cancelled.compareAndSet(false, true)) {
          handler.removeCallbacks(runnable)
        }
      }
    }
  }
}

/** Pure-Kotlin playback gateway so [AlarmAudioController] is JVM unit-testable. */
interface AlarmPlaybackGateway {
  fun startLoopingAlarm(preferredUri: String?, onPlaybackError: (String) -> Unit): Boolean
  fun stopAndRelease()
}

/**
 * Android [AlarmPlaybackGateway] playing looping alarm audio on `USAGE_ALARM`
 * with transient audio focus (`AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK`).
 *
 * Falls back cleanly across: preferred custom URI -> system default alarm URI ->
 * system default notification URI. Never claims to bypass DND or silent volume.
 */
class AndroidAlarmPlaybackGateway(
  context: Context,
) : AlarmPlaybackGateway {
  private val appContext: Context = context.applicationContext
  private val audioManager: AudioManager? =
    appContext.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
  private val lock = Any()

  private var mediaPlayer: MediaPlayer? = null
  private var focusRequest: AudioFocusRequest? = null
  private var legacyFocusListener: AudioManager.OnAudioFocusChangeListener? = null

  override fun startLoopingAlarm(preferredUri: String?, onPlaybackError: (String) -> Unit): Boolean {
    synchronized(lock) {
      stopAndReleaseLocked()
      val candidateUris = buildCandidateUris(preferredUri)
      if (candidateUris.isEmpty()) {
        return false
      }

      val audioAttrs = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_ALARM)
        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
        .build()

      if (!requestAudioFocusLocked(audioAttrs)) {
        // Focus denied (e.g., active high-priority call); still avoid silent leaks.
        return false
      }

      for (uri in candidateUris) {
        val player = tryPrepareAndStart(uri, audioAttrs, onPlaybackError)
        if (player != null) {
          mediaPlayer = player
          return true
        }
      }

      abandonAudioFocusLocked()
      return false
    }
  }

  override fun stopAndRelease() {
    synchronized(lock) {
      stopAndReleaseLocked()
    }
  }

  private fun buildCandidateUris(preferredUri: String?): List<Uri> {
    val ordered = LinkedHashSet<Uri>()
    if (!preferredUri.isNullOrBlank() && preferredUri != SystemSoundConstants.SILENT_URI) {
      try {
        ordered.add(Uri.parse(preferredUri))
      } catch (_: Exception) {
        // Fall through to default URIs.
      }
    }
    try {
      RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)?.let { ordered.add(it) }
    } catch (_: Exception) {
      // Fall through to notification default.
    }
    try {
      RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)?.let { ordered.add(it) }
    } catch (_: Exception) {
      // No fallback URI available.
    }
    return ordered.toList()
  }

  private fun tryPrepareAndStart(
    uri: Uri,
    audioAttrs: AudioAttributes,
    onPlaybackError: (String) -> Unit,
  ): MediaPlayer? {
    val player = MediaPlayer()
    return try {
      player.setAudioAttributes(audioAttrs)
      player.setDataSource(appContext, uri)
      player.isLooping = true
      player.setOnErrorListener { _, what, extra ->
        stopAndRelease()
        onPlaybackError("MediaPlayer error (what=$what, extra=$extra)")
        true
      }
      player.prepare()
      player.start()
      player
    } catch (_: Exception) {
      try {
        player.release()
      } catch (_: Exception) {
        // Ignore release error after failed start.
      }
      null
    }
  }

  private fun requestAudioFocusLocked(audioAttrs: AudioAttributes): Boolean {
    val manager = audioManager ?: return true
    val listener = AudioManager.OnAudioFocusChangeListener { focusChange ->
      if (focusChange == AudioManager.AUDIOFOCUS_LOSS) {
        stopAndRelease()
      }
    }
    return try {
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
        val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
          .setAudioAttributes(audioAttrs)
          .setOnAudioFocusChangeListener(listener)
          .build()
        focusRequest = request
        val result = manager.requestAudioFocus(request)
        result == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
      } else {
        legacyFocusListener = listener
        @Suppress("DEPRECATION")
        val result = manager.requestAudioFocus(
          listener,
          AudioManager.STREAM_ALARM,
          AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK,
        )
        result == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
      }
    } catch (_: Exception) {
      false
    }
  }

  private fun abandonAudioFocusLocked() {
    val manager = audioManager ?: return
    try {
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
        focusRequest?.let { manager.abandonAudioFocusRequest(it) }
        focusRequest = null
      } else {
        legacyFocusListener?.let {
          @Suppress("DEPRECATION")
          manager.abandonAudioFocus(it)
        }
        legacyFocusListener = null
      }
    } catch (_: Exception) {
      focusRequest = null
      legacyFocusListener = null
    }
  }

  private fun stopAndReleaseLocked() {
    val player = mediaPlayer
    mediaPlayer = null
    if (player != null) {
      try {
        if (player.isPlaying) {
          player.stop()
        }
      } catch (_: Exception) {
        // Player may already be stopped/in error state.
      }
      try {
        player.reset()
      } catch (_: Exception) {
        // Ignore reset failures on teardown.
      }
      try {
        player.release()
      } catch (_: Exception) {
        // Ignore release failures on teardown.
      }
    }
    abandonAudioFocusLocked()
  }
}

/** Callback invoked when an active persistent alarm terminates. */
fun interface AlarmStoppedListener {
  fun onAlarmStopped(
    reason: AlarmStopReason,
    planId: String?,
    planGeneration: Long?,
    segmentIndex: Int?,
  )
}

/**
 * Pure-Kotlin state machine coordinating persistent completion alarm playback,
 * duplicate boundary suppression, audio resource cleanup, and the fixed
 * 5-minute safety timeout (Stage D6).
 *
 * Guarantees:
 * - Same `(planId, planGeneration, segmentIndex)` boundary never starts audio twice.
 * - Sound disabled (`soundEnabled == false`) or explicit `"silent"` URI never plays.
 * - At the fixed 5-minute timeout, stops playback, releases audio focus, and notifies
 *   [onAlarmStopped] without auto-resuming or auto-advancing the timer.
 * - `dismissAlarm` checks ownership when `(expectedPlanId, expectedPlanGeneration)`
 *   are supplied so a stale notification action cannot silence a newer plan's alarm.
 */
class AlarmAudioController(
  private val soundPreferences: SoundPreferencesStore,
  private val playbackGateway: AlarmPlaybackGateway,
  private val timeoutScheduler: AlarmTimeoutScheduler = AndroidAlarmTimeoutScheduler(),
  private val safetyTimeoutMs: Long = SystemSoundConstants.SAFETY_TIMEOUT_MS,
) {
  private val lock = Any()

  @Volatile
  private var state: AlarmAudioState = AlarmAudioState.IDLE

  @Volatile
  private var lastError: String? = null

  private var activePlanId: String? = null
  private var activePlanGeneration: Long? = null
  private var activeSegmentIndex: Int? = null
  private var activePlaybackToken: Long = 0L
  private var activeTimeoutHandle: TimeoutHandle? = null
  private var lastTriggeredBoundaryKeys = LinkedHashSet<String>()
  private var stoppedListener: AlarmStoppedListener? = null

  fun setOnAlarmStoppedListener(listener: AlarmStoppedListener?) {
    synchronized(lock) {
      stoppedListener = listener
    }
  }

  fun getState(): AlarmAudioState = state

  fun getLastError(): String? = lastError

  fun isAlarmPlaying(): Boolean = state == AlarmAudioState.PLAYING_ALARM

  fun getActiveAlarmPlanId(): String? = synchronized(lock) { activePlanId }

  fun getActiveAlarmPlanGeneration(): Long? = synchronized(lock) { activePlanGeneration }

  /**
   * Claims a one-time boundary alert slot for `(planId, planGeneration, segmentIndex)`.
   * Returns `true` only on the first call for that exact boundary so repeated or
   * crash-recovered deliveries never emit duplicate transition/completion alerts.
   */
  fun tryClaimBoundaryAudioSlot(
    planId: String,
    planGeneration: Long,
    segmentIndex: Int,
  ): Boolean = synchronized(lock) {
    val key = boundaryKey(planId, planGeneration, segmentIndex)
    if (lastTriggeredBoundaryKeys.contains(key)) {
      return false
    }
    recordBoundaryKeyLocked(key)
    true
  }

  fun startPersistentAlarm(
    planId: String,
    planGeneration: Long,
    segmentIndex: Int,
    soundEnabled: Boolean,
  ): AlarmAudioStartResult {
    if (!soundEnabled) {
      return AlarmAudioStartResult(AlarmAudioStartOutcome.SKIPPED_SOUND_DISABLED)
    }
    val preferredUri = soundPreferences.getAlarmSoundUri()
    if (preferredUri == SystemSoundConstants.SILENT_URI) {
      return AlarmAudioStartResult(
        outcome = AlarmAudioStartOutcome.SKIPPED_SILENT,
        resolvedUri = SystemSoundConstants.SILENT_URI,
      )
    }

    val token: Long
    synchronized(lock) {
      val key = boundaryKey(planId, planGeneration, segmentIndex)
      if (lastTriggeredBoundaryKeys.contains(key)) {
        return AlarmAudioStartResult(AlarmAudioStartOutcome.SKIPPED_DUPLICATE)
      }
      stopCurrentLocked(nextState = AlarmAudioState.STOPPED_INTERRUPTED)
      recordBoundaryKeyLocked(key)
      token = ++activePlaybackToken
    }

    val started = try {
      playbackGateway.startLoopingAlarm(preferredUri) { errorMessage ->
        handlePlaybackError(token, errorMessage)
      }
    } catch (e: Exception) {
      lastError = e.message ?: "Failed to start alarm playback"
      synchronized(lock) {
        if (activePlaybackToken == token) {
          state = AlarmAudioState.STOPPED_FAILED
          clearActiveMetadataLocked()
        }
      }
      safeStopAndRelease()
      return AlarmAudioStartResult(
        outcome = AlarmAudioStartOutcome.FAILED,
        resolvedUri = preferredUri,
        errorMessage = lastError,
      )
    }

    if (!started) {
      lastError = "Alarm audio source unavailable or audio focus denied"
      synchronized(lock) {
        if (activePlaybackToken == token) {
          state = AlarmAudioState.STOPPED_FAILED
          clearActiveMetadataLocked()
        }
      }
      safeStopAndRelease()
      return AlarmAudioStartResult(
        outcome = AlarmAudioStartOutcome.FAILED,
        resolvedUri = preferredUri,
        errorMessage = lastError,
      )
    }

    synchronized(lock) {
      if (activePlaybackToken != token) {
        // Dismissed/interrupted while starting.
        safeStopAndRelease()
        return AlarmAudioStartResult(AlarmAudioStartOutcome.SKIPPED_DUPLICATE)
      }
      state = AlarmAudioState.PLAYING_ALARM
      lastError = null
      activePlanId = planId
      activePlanGeneration = planGeneration
      activeSegmentIndex = segmentIndex
      activeTimeoutHandle = timeoutScheduler.schedule(safetyTimeoutMs) {
        handleSafetyTimeout(token)
      }
    }

    return AlarmAudioStartResult(
      outcome = AlarmAudioStartOutcome.STARTED,
      resolvedUri = preferredUri,
    )
  }

  /**
   * Dismisses an actively playing alarm. If `(expectedPlanId, expectedPlanGeneration)`
   * are provided and do not match the currently ringing alarm, returns
   * [AlarmDismissOutcome.IGNORED_STALE_ALARM] without interrupting the active alarm.
   */
  fun dismissAlarm(
    expectedPlanId: String? = null,
    expectedPlanGeneration: Long? = null,
  ): AlarmDismissOutcome {
    val listener: AlarmStoppedListener?
    val planId: String?
    val planGeneration: Long?
    val segmentIndex: Int?
    synchronized(lock) {
      if (state != AlarmAudioState.PLAYING_ALARM) {
        return AlarmDismissOutcome.NOT_PLAYING
      }
      if (expectedPlanId != null && expectedPlanGeneration != null &&
        (activePlanId != expectedPlanId || activePlanGeneration != expectedPlanGeneration)
      ) {
        return AlarmDismissOutcome.IGNORED_STALE_ALARM
      }
      planId = activePlanId
      planGeneration = activePlanGeneration
      segmentIndex = activeSegmentIndex
      listener = stoppedListener
      stopCurrentLocked(nextState = AlarmAudioState.STOPPED_DISMISSED)
    }
    listener?.onAlarmStopped(
      reason = AlarmStopReason.USER_DISMISSED,
      planId = planId,
      planGeneration = planGeneration,
      segmentIndex = segmentIndex,
    )
    return AlarmDismissOutcome.DISMISSED
  }

  /** Stops any active alarm immediately for Pause, Stop, cancel, replace, reboot, or task removal. */
  fun stopForInterruption() {
    synchronized(lock) {
      if (state == AlarmAudioState.PLAYING_ALARM || activeTimeoutHandle != null) {
        stopCurrentLocked(nextState = AlarmAudioState.STOPPED_INTERRUPTED)
      } else {
        safeStopAndRelease()
      }
    }
  }

  private fun handleSafetyTimeout(token: Long) {
    val listener: AlarmStoppedListener?
    val planId: String?
    val planGeneration: Long?
    val segmentIndex: Int?
    synchronized(lock) {
      if (activePlaybackToken != token || state != AlarmAudioState.PLAYING_ALARM) {
        return
      }
      planId = activePlanId
      planGeneration = activePlanGeneration
      segmentIndex = activeSegmentIndex
      listener = stoppedListener
      stopCurrentLocked(nextState = AlarmAudioState.STOPPED_TIMEOUT)
    }
    listener?.onAlarmStopped(
      reason = AlarmStopReason.SAFETY_TIMEOUT,
      planId = planId,
      planGeneration = planGeneration,
      segmentIndex = segmentIndex,
    )
  }

  private fun handlePlaybackError(token: Long, errorMessage: String) {
    val listener: AlarmStoppedListener?
    val planId: String?
    val planGeneration: Long?
    val segmentIndex: Int?
    synchronized(lock) {
      if (activePlaybackToken != token || state != AlarmAudioState.PLAYING_ALARM) {
        return
      }
      lastError = errorMessage
      planId = activePlanId
      planGeneration = activePlanGeneration
      segmentIndex = activeSegmentIndex
      listener = stoppedListener
      stopCurrentLocked(nextState = AlarmAudioState.STOPPED_FAILED)
    }
    listener?.onAlarmStopped(
      reason = AlarmStopReason.PLAYBACK_ERROR,
      planId = planId,
      planGeneration = planGeneration,
      segmentIndex = segmentIndex,
    )
  }

  private fun stopCurrentLocked(nextState: AlarmAudioState) {
    activePlaybackToken++
    activeTimeoutHandle?.cancel()
    activeTimeoutHandle = null
    clearActiveMetadataLocked()
    state = nextState
    safeStopAndRelease()
  }

  private fun clearActiveMetadataLocked() {
    activePlanId = null
    activePlanGeneration = null
    activeSegmentIndex = null
  }

  private fun safeStopAndRelease() {
    try {
      playbackGateway.stopAndRelease()
    } catch (_: Exception) {
      // Never propagate teardown errors.
    }
  }

  private fun recordBoundaryKeyLocked(key: String) {
    lastTriggeredBoundaryKeys.add(key)
    while (lastTriggeredBoundaryKeys.size > MAX_REMEMBERED_BOUNDARIES) {
      val iterator = lastTriggeredBoundaryKeys.iterator()
      if (iterator.hasNext()) {
        iterator.next()
        iterator.remove()
      }
    }
  }

  private fun boundaryKey(planId: String, planGeneration: Long, segmentIndex: Int): String =
    "$planId:$planGeneration:$segmentIndex"

  private companion object {
    const val MAX_REMEMBERED_BOUNDARIES = 64
  }
}
