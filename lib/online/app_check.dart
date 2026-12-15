import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:flutter/foundation.dart';

/// QA builds (side-by-side `com.jerilynroberts.marge.qa`) pass
/// `--dart-define=MARGE_QA=true` so they use the App Check debug provider.
const bool kMargeQaBuild = bool.fromEnvironment(
  'MARGE_QA',
  defaultValue: false,
);

/// Firebase App Check for the friends callables (search, friend requests,
/// username claims). The server starts in monitor-only mode
/// (FRIENDS_APP_CHECK=monitor), so a missing token never breaks anyone until
/// the console setup is done and enforcement is switched on.
///
/// Provider: Play Integrity in release; the debug provider for debug builds
/// and QA builds (register the printed debug token in the console).
class FriendsAppCheck {
  FriendsAppCheck._();

  static bool _activated = false;

  static bool get useDebugProvider => kDebugMode || kMargeQaBuild;

  /// Never throws. Call after Firebase.initializeApp().
  static Future<void> activate() async {
    if (_activated) return;
    _activated = true;
    try {
      await FirebaseAppCheck.instance.activate(
        providerAndroid: useDebugProvider
            ? const AndroidDebugProvider()
            : const AndroidPlayIntegrityProvider(),
      );
    } catch (e) {
      debugPrint('marge-friends[app-check]: $e');
    }
  }
}
