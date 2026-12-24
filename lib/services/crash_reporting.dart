import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

  /// SharedPreferences key for the Settings "Send crash reports" toggle.
  static const String sendCrashReportsKey = 'send_crash_reports_v1';

  /// The player's "Send crash reports" choice (Settings). Default on.
  /// Loaded from prefs before [runApp] (see main.dart) and read again by
  /// [start], so the saved choice applies at startup.
  static final ValueNotifier<bool> sendCrashReports = ValueNotifier<bool>(true);

  /// Test hook: pretend a build is / is not debug. Null = [kDebugMode].
  @visibleForTesting
  static bool? debugModeOverride;

  /// Test hook: receives the value passed to
  /// setCrashlyticsCollectionEnabled, so tests can check the wiring
  /// without Firebase.
  @visibleForTesting
  static Future<void> Function(bool enabled)? applyCollectionOverride;

  static bool get _debugMode => debugModeOverride ?? kDebugMode;

  /// Collection is off in debug builds (developer noise) and on in
  /// release/profile builds, including QA release builds, unless the player
  /// turned off "Send crash reports".
  static bool collectionEnabledFor({
    required bool debugMode,
    bool userOptIn = true,
  }) => !debugMode && userOptIn;

  /// Reads the saved "Send crash reports" choice (default on). Never throws.
  static Future<bool> loadSendCrashReportsPreference({
    SharedPreferences? prefs,
  }) async {
    var value = true;
    try {
      final p = prefs ?? await SharedPreferences.getInstance();
      value = p.getBool(sendCrashReportsKey) ?? true;
    } catch (e) {
      debugPrint('crash-reporting: preference load failed (default on): $e');
    }
    sendCrashReports.value = value;
    return value;
  }

  /// Saves the "Send crash reports" choice and applies it to Crashlytics
  /// right away (when Crashlytics is ready). Never throws.
  static Future<void> setSendCrashReports(bool enabled) async {
    sendCrashReports.value = enabled;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool(sendCrashReportsKey, enabled);
    } catch (e) {
      debugPrint('crash-reporting: preference save failed: $e');
    }
    if (_ready || applyCollectionOverride != null) {
      await _applyCollection();
    }
  }

  static Future<void> _applyCollection() async {
    final enabled = collectionEnabledFor(
      debugMode: _debugMode,
      userOptIn: sendCrashReports.value,
    );
    final override = applyCollectionOverride;
    if (override != null) {
      await override(enabled);
      return;
    }
    await FirebaseCrashlytics.instance.setCrashlyticsCollectionEnabled(enabled);
  }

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
      // Persists across runs, so set it explicitly every start. Honours the
      // saved "Send crash reports" choice (default on).
      await loadSendCrashReportsPreference();
      await _applyCollection();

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
      // A toggle made while start() was running is applied now.
      await _applyCollection();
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
