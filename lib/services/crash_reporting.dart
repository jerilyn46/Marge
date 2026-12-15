import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Crash reporting (Firebase Crashlytics, project marge-online).
///
/// Started after the first frame (see main.dart) so nothing Firebase-related
/// runs before the lobby paints. Offline players get crash reports too: this
/// initialises Firebase itself instead of waiting for "Play online". Every
/// step is wrapped so a missing google-services.json or a failed init only
/// turns reporting off; the app keeps running.
class CrashReporting {
  CrashReporting._();

  static bool _ready = false;

  /// True once Firebase + Crashlytics are set up.
  static bool get isReady => _ready;

  /// Native side: the installed applicationId (QA builds end in ".qa").
  static const MethodChannel buildInfoChannel = MethodChannel(
    'marge/build_info',
  );

  static const bool _qaDartDefine = bool.fromEnvironment('MARGE_QA');

  /// Collection is off in debug builds (developer noise) and on in
  /// release/profile builds, including QA release builds.
  static bool collectionEnabledFor({required bool debugMode}) => !debugMode;

  /// Initialise Firebase (if needed) and wire the crash handlers.
  /// Never throws.
  static Future<bool> start() async {
    if (_ready) return true;
    if (kIsWeb) return false;
    try {
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp();
      }
      final crashlytics = FirebaseCrashlytics.instance;
      // Persists across runs, so set it explicitly every start.
      await crashlytics.setCrashlyticsCollectionEnabled(
        collectionEnabledFor(debugMode: kDebugMode),
      );

      final previousOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        // Keep the normal console output (debug builds, logs).
        previousOnError?.call(details);
        unawaited(crashlytics.recordFlutterFatalError(details));
      };
      PlatformDispatcher.instance.onError = (error, stack) {
        unawaited(crashlytics.recordError(error, stack, fatal: true));
        return true;
      };
      _ready = true;
      return true;
    } catch (e, st) {
      debugPrint('crash-reporting: init failed (reporting off): $e\n$st');
      return false;
    }
  }

  /// Whether the debug/QA "Test crash" tools are shown.
  /// Debug builds: yes. QA release builds (com.jerilynroberts.marge.qa, built
  /// with -PMARGE_QA=true): yes. Production release: never.
  static bool testToolsVisible({
    required bool debugMode,
    required bool qaBuild,
  }) => debugMode || qaBuild;

  /// Asks Android for the applicationId and checks for the ".qa" suffix.
  /// Also honours --dart-define=MARGE_QA=true. False on any failure.
  static Future<bool> isQaBuild() async {
    if (_qaDartDefine) return true;
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return false;
    }
    try {
      final id = await buildInfoChannel.invokeMethod<String>('applicationId');
      return id != null && id.endsWith('.qa');
    } catch (e) {
      debugPrint('crash-reporting: QA check failed: $e');
      return false;
    }
  }

  /// Non-fatal test report (app keeps running).
  static Future<void> recordTestNonFatal() async {
    if (!_ready) return;
    await FirebaseCrashlytics.instance.recordError(
      Exception('Marge test non-fatal (debug/QA tools)'),
      StackTrace.current,
      reason: 'Test non-fatal from Settings',
      fatal: false,
    );
  }

  /// Forces a native crash. The report is uploaded on the next app start.
  static void forceTestCrash() {
    FirebaseCrashlytics.instance.crash();
  }
}
