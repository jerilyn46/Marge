import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:marge/online/friends_models.dart';
import 'package:marge/online/online_errors.dart';
import 'package:marge/online/username_rules.dart';

/// Quoted strings between `// BEGIN name` and `// END name` in friends.ts.
List<String> tsList(String src, String name) {
  final m = RegExp('// BEGIN $name\\n([\\s\\S]*?)// END $name').firstMatch(src);
  expect(m, isNotNull, reason: 'marker $name missing in friends.ts');
  return RegExp('"([^"]*)"')
      .allMatches(m!.group(1)!)
      .map((x) => x.group(1)!)
      .toList();
}

void main() {
  group('UsernameRules.problem', () {
    test('valid names (case kept, any mix)', () {
      for (final ok in ['Jeri_46', 'abc', 'A' * 16, 'spicy_dice', 'margeret']) {
        expect(UsernameRules.problem(ok), isNull, reason: ok);
      }
    });
    test('length 3–16', () {
      expect(UsernameRules.problem('ab'), 'Use 3–16 characters.');
      expect(UsernameRules.problem('a' * 17), 'Use 3–16 characters.');
      expect(UsernameRules.problem('  ab  '), 'Use 3–16 characters.');
    });
    test('letters, digits, underscore only', () {
      for (final bad in ['jeri lyn', 'jeri-lyn', 'jéri', 'a.b.c', 'x@y']) {
        expect(UsernameRules.problem(bad), 'Letters, numbers and _ only.');
      }
    });
    test('reserved, any case, and reserved prefixes', () {
      for (final r in ['Admin', 'MARGE', 'support', 'adminBob', 'marge_x']) {
        expect(
          UsernameRules.problem(r),
          'That username is reserved.',
          reason: r,
        );
      }
    });
    test('offensive incl. leet / underscores', () {
      for (final r in ['Fuckface', 'sh1t_head', 'b_i_t_c_h', 'n4zi_fan']) {
        expect(
          UsernameRules.problem(r),
          "That username isn't allowed.",
          reason: r,
        );
      }
    });
  });

  test('lists match the server (functions/src/friends.ts)', () {
    final src = File('functions/src/friends.ts').readAsStringSync();
    expect(UsernameRules.reserved, tsList(src, 'RESERVED_USERNAMES'));
    expect(UsernameRules.reservedPrefixes, tsList(src, 'RESERVED_PREFIXES'));
    expect(UsernameRules.blockedSubstrings, tsList(src, 'BLOCKED_SUBSTRINGS'));
    expect(src, contains('USERNAME_MIN = ${UsernameRules.min}'));
    expect(src, contains('USERNAME_MAX = ${UsernameRules.max}'));
    expect(src, contains('SEARCH_MIN = ${UsernameRules.searchMin}'));
  });

  test('suggestFrom table name', () {
    expect(UsernameRules.suggestFrom('Jerilyn R.'), 'Jerilyn_R');
    expect(
      UsernameRules.suggestFrom('Ångström Player Name!!'),
      'ngstrm_Player_Na',
    );
  });

  test('searchPrefix: min 3, lowercase, safe chars', () {
    expect(UsernameRules.searchPrefix(' JeR '), 'jer');
    expect(UsernameRules.searchPrefix('je'), isNull);
    expect(UsernameRules.searchPrefix('a b c'), isNull);
  });

  test('GameInvite.live drops expired, newest first', () {
    final now = DateTime(2026, 12, 10, 8);
    GameInvite inv(String id, int min) => GameInvite(
      id: id,
      fromUid: 'u',
      fromUsername: 'ana',
      roomId: 'r',
      roomCode: 'ABC234',
      expiresAt: now.add(Duration(minutes: min)),
    );
    final live = GameInvite.live([
      inv('old', -1),
      inv('a', 3),
      inv('b', 9),
    ], now);
    expect(live.map((i) => i.id), ['b', 'a']);
    expect(GameInvite.fromMap('x', {'roomId': 'r'}), isNull);
  });

  test('FriendEntry label', () {
    expect(
      const FriendEntry(uid: 'u', username: 'ana_2', displayName: 'Ana').label,
      'Ana (ana_2)',
    );
    expect(
      const FriendEntry(uid: 'u', username: 'Ana', displayName: 'ana').label,
      'Ana',
    );
    expect(const FriendEntry(uid: 'u', username: '').label, 'Player');
  });

  test('friendly errors for friends callables', () {
    String f(String code, String msg) =>
        OnlineErrors.forCode(code, serverMessage: msg);
    expect(f('already-exists', 'Username taken'), 'That username is taken.');
    expect(f('not-found', 'Invite expired'), 'That invite has expired.');
    expect(
      f('not-found', 'No player with that username'),
      'No player with that username.',
    );
    expect(f('not-found', 'No room with that code'), OnlineErrors.notActive);
    expect(
      f('failed-precondition', 'Pick a username first'),
      'Pick a username first.',
    );
    expect(
      f('resource-exhausted', 'Too many requests, slow down'),
      contains('Try again'),
    );
    expect(f('resource-exhausted', 'Room full'), 'That room is full.');
    expect(
      f('permission-denied', 'Not your friend'),
      'You can only invite your online friends.',
    );
    expect(
      f('invalid-argument', 'Username not allowed'),
      contains("isn't allowed"),
    );
  });
}
