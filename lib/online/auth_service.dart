import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

import 'app_check.dart';
import 'online_flags.dart';
import 'online_errors.dart';

/// Lazily initialises Firebase and signs in anonymously.
///
/// Firebase is never touched at app startup — only when the player opens
/// "Play online (invite)" — so offline/hotseat play is unaffected when
/// google-services.json is missing.
class OnlineAuthService {
  OnlineAuthService._();
  static final OnlineAuthService instance = OnlineAuthService._();

  bool _ready = false;
  String? lastError;

  /// Firebase is initialised (no side effects, unlike [ensureFirebase]).
  bool get isReady => _ready;

  Future<bool> ensureFirebase() async {
    if (_ready) return true;
    try {
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp();
      }
      if (kFriendsEnabled) await FriendsAppCheck.activate();
      _ready = true;
      return true;
    } catch (e) {
      debugPrint('marge-online[firebase-init]: $e');
      lastError = 'Online play isn\'t available in this build.';
      return false;
    }
  }

  /// The persisted anonymous uid from an earlier session, without creating a
  /// new account (FirebaseAuth keeps the user on disk across app restarts).
  /// Null if Firebase is unavailable or this device never played online.
  Future<String?> existingUid() async {
    if (!await ensureFirebase()) return null;
    final auth = FirebaseAuth.instance;
    if (auth.currentUser != null) return auth.currentUser!.uid;
    try {
      // On a cold start the persisted user can arrive a moment after init.
      final u = await auth.authStateChanges().first.timeout(
        const Duration(seconds: 3),
      );
      return u?.uid;
    } catch (e) {
      debugPrint('marge-online[existing-uid]: $e');
      return auth.currentUser?.uid;
    }
  }

  /// Returns the anonymous uid, or null if Firebase is unavailable.
  /// Reuses the persisted user, so the uid is stable across restarts.
  Future<String?> signInAnonymously() async {
    if (!await ensureFirebase()) return null;
    final auth = FirebaseAuth.instance;
    final existing = await existingUid();
    if (existing != null) return existing;
    try {
      final cred = await auth.signInAnonymously();
      return cred.user?.uid;
    } catch (e) {
      lastError = OnlineErrors.friendly(e, where: 'sign-in');
      return null;
    }
  }

  /// Seat label: optional name, else "Player" + short uid suffix.
  static String seatLabel(String? name, String uid) {
    final n = name?.trim() ?? '';
    if (n.isNotEmpty) return n.length > 20 ? n.substring(0, 20) : n;
    final tail = uid.length >= 4 ? uid.substring(0, 4).toUpperCase() : uid;
    return 'Player $tail';
  }

  /// Server half of "Delete my online data": the `deleteOnlineData` callable
  /// deletes users/{uid}, the gem ledger, #51 friends data, removes the uid
  /// from rooms and finally deletes the Firebase Auth user itself (Admin SDK),
  /// which also drops any linked Google identity. The device-side half (push
  /// token, local sign-out, Google sign-out) is GoogleLinkService.deleteMyOnlineData.
  Future<bool> deleteServerAccount() async {
    if (!await ensureFirebase()) return false;
    if (FirebaseAuth.instance.currentUser == null) return true;
    try {
      await FirebaseFunctions.instance.httpsCallable('deleteOnlineData').call();
      return true;
    } catch (e) {
      lastError = OnlineErrors.friendly(e, where: 'delete-data');
      return false;
    }
  }
}
