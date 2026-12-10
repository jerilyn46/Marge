import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';

import 'auth_service.dart';
import 'online_flags.dart';
import 'turn_push.dart';

// Optional Google account linking for online play.
//
// The anonymous Firebase user is *upgraded* with `linkWithCredential`, so the
// uid (and everything keyed on it: online gems, username, friends) carries
// over. Nothing here is required to play. The email never leaves Firebase
// Auth: it is read from the signed-in user for local display only and is
// never written to Firestore, publicProfiles or search.

/// A Google sign-in / link step failed; [message] is player-friendly.
class GoogleLinkException implements Exception {
  const GoogleLinkException(this.message, {this.code});
  final String message;
  final String? code;
  @override
  String toString() => 'GoogleLinkException($code): $message';
}

/// Local view of the Firebase user.
class LinkStatus {
  const LinkStatus({
    required this.available,
    this.hasUser = false,
    this.linked = false,
    this.email,
  });

  /// Firebase is configured in this build.
  final bool available;

  /// Some Firebase user (anonymous or Google) exists on this device.
  final bool hasUser;

  /// That user has the Google provider attached.
  final bool linked;

  /// Raw Google email, for [maskEmail] only; never stored or sent anywhere.
  final String? email;

  static const unavailable = LinkStatus(available: false);
}

enum LinkResult {
  /// Saved to Google (same uid), or signed in to the saved account.
  linked,

  /// The player closed the Google chooser.
  cancelled,

  /// That Google account already owns a different online account.
  conflict,
}

/// `jerilyn@gmail.com` → `j***@gmail.com`.
String maskEmail(String? email) {
  final e = (email ?? '').trim();
  final at = e.lastIndexOf('@');
  if (at <= 0) return '***';
  return '${String.fromCharCode(e.runes.first)}***${e.substring(at)}';
}

/// Google's side: let the player pick an account, hand back an ID token.
abstract class GoogleIdTokenSource {
  /// The Google ID token, or null if the player cancelled.
  /// Throws [GoogleLinkException] for anything else.
  Future<String?> pickAccount();

  /// Forget the Google account on this device (best effort, never throws).
  Future<void> signOut();
}

/// Firebase Auth's side, narrowed to what linking needs (fakeable in tests).
abstract class LinkAuthPort {
  LinkStatus get status;
  Future<bool> ensureReady();

  /// Link the current anonymous user. Throws [FirebaseAuthException]
  /// (`credential-already-in-use` when the Google account is someone else's).
  Future<void> linkGoogle(String idToken);

  /// Sign in as the Google account's own user (replaces the current user).
  Future<void> signInGoogle(String idToken);

  Future<void> signOut();
}

/// Real [GoogleIdTokenSource] on google_sign_in 7.x (Credential Manager).
class GoogleSignInTokenSource implements GoogleIdTokenSource {
  Future<void>? _init;

  Future<void> _ensureInit() => _init ??= GoogleSignIn.instance.initialize(
    serverClientId: kGoogleWebClientId.isEmpty ? null : kGoogleWebClientId,
  );

  @override
  Future<String?> pickAccount() async {
    try {
      await _ensureInit();
      final account = await GoogleSignIn.instance.authenticate();
      final token = account.authentication.idToken;
      if (token == null || token.isEmpty) {
        throw const GoogleLinkException(
          "Google didn't return a sign-in token. Try again.",
        );
      }
      return token;
    } on GoogleSignInException catch (e) {
      debugPrint('marge-online[google-pick]: ${e.code} ${e.description}');
      switch (e.code) {
        case GoogleSignInExceptionCode.canceled:
        case GoogleSignInExceptionCode.interrupted:
          return null;
        case GoogleSignInExceptionCode.clientConfigurationError:
        case GoogleSignInExceptionCode.providerConfigurationError:
          throw const GoogleLinkException(
            "Google sign-in isn't set up for this build yet.",
            code: 'not-configured',
          );
        default:
          throw const GoogleLinkException(
            "Couldn't reach Google. Check your connection and try again.",
          );
      }
    }
  }

  @override
  Future<void> signOut() async {
    try {
      await _ensureInit();
      await GoogleSignIn.instance.signOut();
    } catch (e) {
      debugPrint('marge-online[google-signout]: $e');
    }
  }
}

/// Real [LinkAuthPort] on FirebaseAuth.
class FirebaseLinkAuthPort implements LinkAuthPort {
  @override
  Future<bool> ensureReady() => OnlineAuthService.instance.ensureFirebase();

  @override
  LinkStatus get status {
    if (!OnlineAuthService.instance.isReady) return LinkStatus.unavailable;
    final u = FirebaseAuth.instance.currentUser;
    if (u == null) return const LinkStatus(available: true);
    final g = u.providerData.where((p) => p.providerId == 'google.com');
    if (g.isEmpty) return const LinkStatus(available: true, hasUser: true);
    return LinkStatus(
      available: true,
      hasUser: true,
      linked: true,
      email: g.first.email ?? u.email,
    );
  }

  @override
  Future<void> linkGoogle(String idToken) async {
    await FirebaseAuth.instance.currentUser!.linkWithCredential(
      GoogleAuthProvider.credential(idToken: idToken),
    );
  }

  @override
  Future<void> signInGoogle(String idToken) async {
    await FirebaseAuth.instance.signInWithCredential(
      GoogleAuthProvider.credential(idToken: idToken),
    );
  }

  @override
  Future<void> signOut() => FirebaseAuth.instance.signOut();
}

/// Link / switch / sign-out logic (UI-free so it can be unit-tested).
class GoogleLinkService {
  GoogleLinkService({
    GoogleIdTokenSource? google,
    LinkAuthPort? auth,
    Future<bool> Function()? deleteServerData,
    Future<void> Function()? forgetDevice,
    bool? enabled,
  }) : _google = google ?? GoogleSignInTokenSource(),
       _auth = auth ?? FirebaseLinkAuthPort(),
       _deleteServerData =
           deleteServerData ?? OnlineAuthService.instance.deleteServerAccount,
       _forgetDevice = forgetDevice ?? TurnPush.instance.forget,
       enabled = enabled ?? kGoogleLinkEnabled;

  static final GoogleLinkService instance = GoogleLinkService();

  final GoogleIdTokenSource _google;
  final LinkAuthPort _auth;
  final Future<bool> Function() _deleteServerData;
  final Future<void> Function() _forgetDevice;

  /// The MARGE_GOOGLE_LINK flag (injectable for tests).
  final bool enabled;

  /// ID token held while the player decides on "Switch to that account".
  String? _pendingToken;
  bool get hasPendingSwitch => _pendingToken != null;

  Future<LinkStatus> loadStatus() async {
    if (!enabled) return LinkStatus.unavailable;
    if (!await _auth.ensureReady()) return LinkStatus.unavailable;
    return _auth.status;
  }

  /// "Sign in with Google".
  ///
  /// * Anonymous user → `linkWithCredential` (same uid, data carries over).
  /// * No user yet (new phone, never played online) → plain sign-in, which
  ///   restores a saved account (or starts a Google-backed one).
  /// * Google account already owns another uid → [LinkResult.conflict]; call
  ///   [switchToLinkedAccount] once the player confirmed, else [cancelSwitch].
  Future<LinkResult> signInWithGoogle() async {
    if (!await _auth.ensureReady()) {
      throw const GoogleLinkException(
        "Online play isn't available in this build.",
      );
    }
    final s = _auth.status;
    if (s.linked) return LinkResult.linked;
    final token = await _google.pickAccount();
    if (token == null) return LinkResult.cancelled;
    try {
      if (s.hasUser) {
        await _auth.linkGoogle(token);
      } else {
        await _auth.signInGoogle(token);
      }
      _pendingToken = null;
      return LinkResult.linked;
    } on FirebaseAuthException catch (e) {
      debugPrint('marge-online[google-link]: ${e.code}');
      if (e.code == 'provider-already-linked') return LinkResult.linked;
      if (e.code == 'credential-already-in-use' ||
          e.code == 'account-exists-with-different-credential') {
        _pendingToken = token;
        return LinkResult.conflict;
      }
      throw GoogleLinkException(_friendlyAuth(e.code), code: e.code);
    }
  }

  /// After the conflict warning was confirmed: leave this device's anonymous
  /// account behind and sign in as the saved account.
  ///
  /// The abandoned anonymous account can never be signed in to again, so its
  /// server data (username, friends, seats, gem balance) is deleted first with
  /// the normal "Delete my online data" callable; that frees a claimed
  /// username and leaves no orphaned records. A cleanup failure never blocks
  /// the switch. Nothing is merged between the two accounts.
  Future<void> switchToLinkedAccount() async {
    final token = _pendingToken;
    if (token == null) {
      throw const GoogleLinkException('Start the sign-in again.');
    }
    final s = _auth.status;
    if (s.hasUser && !s.linked) {
      try {
        await _deleteServerData();
      } catch (e) {
        debugPrint('marge-online[google-switch-cleanup]: $e');
      }
    }
    await _forgetDevice();
    try {
      await _auth.signInGoogle(token);
    } on FirebaseAuthException catch (e) {
      debugPrint('marge-online[google-switch]: ${e.code}');
      throw GoogleLinkException(_friendlyAuth(e.code), code: e.code);
    }
    _pendingToken = null;
  }

  /// The player backed out of the conflict warning.
  Future<void> cancelSwitch() async {
    _pendingToken = null;
    await _google.signOut();
  }

  /// "Sign out": the saved account stays with Google; this device has no
  /// online account until the next online visit starts a fresh anonymous one.
  Future<void> signOut() async {
    if (!await _auth.ensureReady()) return;
    await _forgetDevice();
    await _auth.signOut();
    await _google.signOut();
    _pendingToken = null;
  }

  /// "Delete my online data", covering a linked account: the server callable
  /// deletes the Firestore data and then the Firebase Auth user (which removes
  /// the Google link); this device then signs out of Firebase and of Google.
  Future<bool> deleteMyOnlineData() async {
    final ok = await _deleteAll();
    if (ok) _pendingToken = null;
    return ok;
  }

  Future<bool> _deleteAll() async {
    if (!await _auth.ensureReady()) return false;
    if (!_auth.status.hasUser) {
      if (enabled) await _google.signOut();
      return true;
    }
    if (!await _deleteServerData()) return false;
    await _forgetDevice();
    try {
      await _auth.signOut();
    } catch (e) {
      debugPrint('marge-online[delete-signout]: $e');
    }
    if (enabled) await _google.signOut();
    return true;
  }

  static String _friendlyAuth(String code) {
    switch (code) {
      case 'network-request-failed':
        return "Can't reach the server. Check your connection.";
      case 'user-disabled':
        return 'That account is disabled.';
      case 'invalid-credential':
      case 'operation-not-allowed':
        return "Google sign-in isn't set up for this build yet.";
      default:
        return 'Something went wrong. Please try again.';
    }
  }
}
