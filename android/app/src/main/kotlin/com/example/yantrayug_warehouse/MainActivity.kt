package com.example.yantrayug_warehouse

import android.media.ToneGenerator
import android.media.AudioManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
  private val CHANNEL = "yantrayug/tone"
  private val toneGen by lazy {
    ToneGenerator(AudioManager.STREAM_MUSIC, 85)
  }

  override fun configureFlutterEngine(fe: FlutterEngine) {
    super.configureFlutterEngine(fe)
    MethodChannel(fe.dartExecutor.binaryMessenger, CHANNEL)
      .setMethodCallHandler { call, result ->
        if (call.method == "tone") {
          val type = call.arguments as? String ?: "success"
          try {
            when (type) {
              "success"   -> toneGen.startTone(ToneGenerator.TONE_PROP_BEEP, 100)
              "error"     -> toneGen.startTone(ToneGenerator.TONE_PROP_NACK, 350)
              "warning"   -> toneGen.startTone(ToneGenerator.TONE_PROP_ACK,  200)
              "duplicate" -> toneGen.startTone(ToneGenerator.TONE_CDMA_ABBR_INTERCEPT, 120)
            }
          } catch (_: Exception) {}
          result.success(null)
        } else result.notImplemented()
      }
  }

  override fun onDestroy() {
    super.onDestroy()
    try { toneGen.release() } catch (_: Exception) {}
  }
}
