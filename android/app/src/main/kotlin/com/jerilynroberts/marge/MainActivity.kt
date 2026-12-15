package com.jerilynroberts.marge

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Lets Dart tell the side-by-side QA build (com.jerilynroberts.marge.qa,
        // -PMARGE_QA=true) from production, e.g. to show the Crashlytics
        // "Test crash" tools only in debug/QA. Read-only; nothing else.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "marge/build_info")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "applicationId" -> result.success(packageName)
                    else -> result.notImplemented()
                }
            }
    }
}
