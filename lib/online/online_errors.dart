import 'dart:async';
import 'dart:io';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

/// Player-facing text for anything that goes wrong in the online screens.
///
/// Never shows a stack trace or `toString()` of an exception: the detail is
/// logged with [debugPrint] and the player gets one short, plain sentence.
class OnlineErrors {
  OnlineErrors._();

  static const notActive = "That room code isn't active.";
  static const network = "Can't reach the server. Check your connection.";
  static const generic = 'Something went wrong. Please try again.';

  /// Maps [error] to a friendly message and logs the raw detail.
  static String friendly(Object error, {String where = 'online'}) {
    debugPrint('marge-online[$where]: $error');
    return message(error);
  }

  /// Pure mapping (no logging) so it is unit-testable.
  @visibleForTesting
  static String message(Object error) {
    if (error is FirebaseFunctionsException) {
      return forCode(error.code, serverMessage: error.message);
    }
    if (error is FirebaseException) {
      return forCode(error.code, serverMessage: error.message);
    }
    if (error is SocketException ||
        error is TimeoutException ||
        error is HttpException) {
      return network;
    }
    return generic;
  }

  /// [code] is a Firebase error code (`not-found`, `unavailable`, ...).
  /// [serverMessage] is the HttpsError text from our Cloud Functions; it is
  /// only used to pick a sentence, never shown as-is.
  static String forCode(String code, {String? serverMessage}) {
    final m = (serverMessage ?? '').toLowerCase();
    switch (code) {
      case 'not-found':
        if (m.contains('invite expired')) return 'That invite has expired.';
        if (m.contains('no player with that username')) {
          return 'No player with that username.';
        }
        if (m.contains('request not found')) {
          return 'That friend request is gone.';
        }
        return notActive;
      case 'failed-precondition':
        if (m.contains('not enough online gems') ||
            m.contains('lacks the ante')) {
          return "Not enough online gems for this table's ante.";
        }
        if (m.contains('room not open')) {
          return 'That game has already started or closed.';
        }
        if (m.contains('pick a username first')) {
          return 'Pick a username first.';
        }
        if (m.contains('unblock them first')) {
          return 'You blocked that player. Unblock them first.';
        }
        if (m.contains('in another match')) {
          return 'A player is still in another online match.';
        }
        if (m.contains('match not running')) {
          return 'This match has ended.';
        }
        if (m.contains('not your turn')) return "It's not your turn.";
        if (m.contains('cannot bank a miss')) {
          return "You can't bank a miss — roll again.";
        }
        return "That can't be done right now.";
      case 'permission-denied':
        if (m.contains('not your friend')) {
          return 'You can only invite your online friends.';
        }
        return m.contains('host only')
            ? 'Only the host can do that.'
            : "You're not seated at this table.";
      case 'resource-exhausted':
        if (m.contains('too many')) {
          return "You're doing that a lot. Try again in a little while.";
        }
        return 'That room is full.';
      case 'aborted':
        return 'The table just changed. Try again.';
      case 'already-exists':
        if (m.contains('username taken')) return 'That username is taken.';
        if (m.contains('recently released')) {
          return 'That username was recently released by another player. Try another.';
        }
        if (m.contains('friend already at this table')) {
          return 'Your friend is already at this table.';
        }
        return 'You are already at this table.';
      case 'invalid-argument':
        if (m.contains('username')) {
          return "That username isn't allowed. Use 3–16 letters, numbers or _.";
        }
        if (m.contains('at least 3 letters')) {
          return 'Type at least 3 letters of a username.';
        }
        if (m.contains("that's you")) return "That's you!";
        return "That didn't look right. Check it and try again.";
      case 'unauthenticated':
        return "Couldn't sign you in for online play. Try again.";
      case 'unavailable':
      case 'deadline-exceeded':
      case 'network-request-failed':
      case 'internal':
        return network;
      default:
        return generic;
    }
  }
}
