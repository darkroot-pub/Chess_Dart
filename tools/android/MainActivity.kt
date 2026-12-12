package com.darkroot.darkchess

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var reel: ReelBridge? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        reel = ReelBridge(this, flutterEngine.dartExecutor.binaryMessenger)
    }
}
