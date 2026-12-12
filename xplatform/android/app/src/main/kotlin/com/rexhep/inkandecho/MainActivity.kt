package com.rexhep.inkandecho

import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : AudioServiceActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        NativeAudioDecoderPlugin.registerWith(flutterEngine)
        AlignmentNotificationPlugin.registerWith(flutterEngine)
        FreeSpacePlugin.registerWith(flutterEngine)
    }
}
