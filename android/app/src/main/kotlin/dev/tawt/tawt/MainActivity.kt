package dev.tawt.tawt

import android.content.Intent
import android.graphics.Color
import android.os.Build
import android.os.Bundle
import android.view.View
import android.view.WindowInsetsController
import android.view.WindowManager
import dev.tawt.tawt.background.AndroidBackgroundControlPlatformBridge
import dev.tawt.tawt.background.AndroidLegacyNotificationCleanup
import dev.tawt.tawt.background.BackgroundControlChannelHandler
import dev.tawt.tawt.background.BackgroundControlConstants
import dev.tawt.tawt.background.BackgroundEventsChannelHandler
import dev.tawt.tawt.background.BackgroundExecutionCoordinator
import dev.tawt.tawt.background.JournalConstants
import dev.tawt.tawt.background.SystemSoundType
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
  private var backgroundEventsChannel: MethodChannel? = null
  private var backgroundEventsHandler: BackgroundEventsChannelHandler? = null
  private var backgroundControlChannel: MethodChannel? = null
  private var backgroundControlHandler: BackgroundControlChannelHandler? = null
  private var controlPlatformBridge: AndroidBackgroundControlPlatformBridge? = null
  private var restoredPendingSoundType: SystemSoundType? = null

  override fun onCreate(savedInstanceState: Bundle?) {
    super.onCreate(savedInstanceState)
    restoredPendingSoundType = savedInstanceState
      ?.getString(STATE_PENDING_SOUND_TYPE)
      ?.let { SystemSoundType.tryFromId(it) }
    setupEdgeToEdge()
  }

  override fun onSaveInstanceState(outState: Bundle) {
    super.onSaveInstanceState(outState)
    val activeType = controlPlatformBridge?.getPendingPickerType() ?: restoredPendingSoundType
    if (activeType != null) {
      outState.putString(STATE_PENDING_SOUND_TYPE, activeType.id)
    }
  }

  @Suppress("DEPRECATION")
  override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
    if (controlPlatformBridge?.handleActivityResult(requestCode, resultCode, data) == true) {
      restoredPendingSoundType = null
      return
    }
    super.onActivityResult(requestCode, resultCode, data)
  }

  override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine)
    detachBackgroundEventsChannel()
    detachBackgroundControlChannel()

    val coordinator = BackgroundExecutionCoordinator.getInstance(applicationContext)
    val eventsHandler = BackgroundEventsChannelHandler(coordinator)
    val eventsChannel = MethodChannel(
      flutterEngine.dartExecutor.binaryMessenger,
      JournalConstants.CHANNEL_NAME,
    )
    eventsChannel.setMethodCallHandler(eventsHandler)
    backgroundEventsChannel = eventsChannel
    backgroundEventsHandler = eventsHandler

    val platformBridge = AndroidBackgroundControlPlatformBridge(
      context = applicationContext,
      activity = this,
    ).apply {
      restorePendingPickerType(restoredPendingSoundType)
    }
    controlPlatformBridge = platformBridge

    val controlHandler = BackgroundControlChannelHandler(
      coordinator = coordinator,
      legacyCleaner = AndroidLegacyNotificationCleanup(applicationContext),
      platformBridge = platformBridge,
    )
    val controlChannel = MethodChannel(
      flutterEngine.dartExecutor.binaryMessenger,
      BackgroundControlConstants.CHANNEL_NAME,
    )
    controlChannel.setMethodCallHandler(controlHandler)
    backgroundControlChannel = controlChannel
    backgroundControlHandler = controlHandler
  }

  override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
    detachBackgroundControlChannel()
    detachBackgroundEventsChannel()
    super.cleanUpFlutterEngine(flutterEngine)
  }

  private fun detachBackgroundEventsChannel() {
    backgroundEventsChannel?.setMethodCallHandler(null)
    backgroundEventsChannel = null
    backgroundEventsHandler?.dispose()
    backgroundEventsHandler = null
  }

  private fun detachBackgroundControlChannel() {
    backgroundControlChannel?.setMethodCallHandler(null)
    backgroundControlChannel = null
    backgroundControlHandler?.dispose()
    backgroundControlHandler = null
    controlPlatformBridge = null
  }

  private companion object {
    const val STATE_PENDING_SOUND_TYPE = "tawt_pending_sound_picker_type"
  }

  private fun setupEdgeToEdge() {
    window.setStatusBarColor(Color.TRANSPARENT)
    window.setNavigationBarColor(Color.TRANSPARENT)

    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
      window.isNavigationBarContrastEnforced = false
    }

    // Allow the app to render into the display cutout area on short edges (top/bottom in portrait,
    // left/right in landscape). This prevents the black letterbox strip on the camera-cutout side
    // in landscape orientation on devices like the Nothing Phone (3a).
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
      window.attributes.layoutInDisplayCutoutMode =
          WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
    }

    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
      window.setDecorFitsSystemWindows(false)
      val controller = window.insetsController
      controller?.systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
    } else {
      window.decorView.systemUiVisibility = View.SYSTEM_UI_FLAG_LAYOUT_STABLE or
          View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or
          View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
    }
  }
}
