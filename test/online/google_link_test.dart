import 'package:flutter_test/flutter_test.dart';
import 'package:marge/online/google_link.dart';

import 'google_link_fakes.dart';

void main() {
  late FakeGoogle google;
  late FakeAuth auth;
  late List<String> log;
  late bool serverDeleteOk;
  late bool serverDeleteThrows;
  late GoogleLinkService svc;

  setUp(() {
    google = FakeGoogle();
    auth = FakeAuth(uid: 'anon-1');
    log = [];
    serverDeleteOk = true;
    serverDeleteThrows = false;
    svc = GoogleLinkService(
      google: google,
      auth: auth,
      enabled: true,
      deleteServerData: () async {
        log.add('serverDelete:${auth.uid}');
        if (serverDeleteThrows) throw StateError('boom');
        return serverDeleteOk;
      },
      forgetDevice: () async => log.add('forget'),
    );
  });

  group('maskEmail', () {
    test('keeps first letter and domain only', () {
      expect(maskEmail('jerilyn46@gmail.com'), 'j***@gmail.com');
      expect(maskEmail('a@x.io'), 'a***@x.io');
    });
    test('never leaks anything for junk input', () {
      expect(maskEmail(null), '***');
      expect(maskEmail(''), '***');
      expect(maskEmail('no-at-sign'), '***');
      expect(maskEmail('@x.io'), '***');
    });
  });

  group('flag + status', () {
    test('flag off: unavailable, Firebase never touched', () async {
      final off = GoogleLinkService(
        google: google,
        auth: auth,
        enabled: false,
        deleteServerData: () async => true,
        forgetDevice: () async {},
      );
      expect((await off.loadStatus()).available, isFalse);
      expect(google.picks, 0);
    });

    test('anonymous user is not linked; Google user shows email', () async {
      var s = await svc.loadStatus();
      expect(s.available && s.hasUser && !s.linked, isTrue);
      auth.google = true;
      auth.email = 'jerilyn46@gmail.com';
      s = await svc.loadStatus();
      expect(s.linked, isTrue);
      expect(maskEmail(s.email), 'j***@gmail.com');
    });

    test('Firebase unavailable in this build', () async {
      auth.ready = false;
      expect((await svc.loadStatus()).available, isFalse);
      expect(svc.signInWithGoogle(), throwsA(isA<GoogleLinkException>()));
    });
  });

  group('link', () {
    test('anonymous user is linked and keeps its uid', () async {
      expect(await svc.signInWithGoogle(), LinkResult.linked);
      expect(auth.uid, 'anon-1');
      expect(auth.calls, ['link:tok-1']);
      expect(auth.status.linked, isTrue);
    });

    test('cancelling the chooser changes nothing', () async {
      google.token = null;
      expect(await svc.signInWithGoogle(), LinkResult.cancelled);
      expect(auth.calls, isEmpty);
      expect(auth.status.linked, isFalse);
    });

    test(
      'no user yet (new phone): plain sign-in restores the account',
      () async {
        auth.uid = null;
        auth.owners['tok-1'] = ('saved-uid', 'jerilyn46@gmail.com');
        expect(await svc.signInWithGoogle(), LinkResult.linked);
        expect(auth.uid, 'saved-uid');
        expect(auth.calls, ['signIn:tok-1']);
      },
    );

    test('already linked is a no-op', () async {
      auth.google = true;
      expect(await svc.signInWithGoogle(), LinkResult.linked);
      expect(google.picks, 0);
    });

    test('Google config problems surface as a friendly error', () async {
      google.failWith = const GoogleLinkException(
        "Google sign-in isn't set up for this build yet.",
      );
      expect(svc.signInWithGoogle(), throwsA(isA<GoogleLinkException>()));
      expect(auth.calls, isEmpty);
    });

    test('other auth errors are friendly, no raw codes shown', () async {
      auth.failCode = 'network-request-failed';
      try {
        await svc.signInWithGoogle();
        fail('should throw');
      } on GoogleLinkException catch (e) {
        expect(e.message, contains('connection'));
        expect(e.message, isNot(contains('network-request-failed')));
      }
      expect(svc.hasPendingSwitch, isFalse);
    });
  });

  group('credential already in use', () {
    setUp(() {
      auth.owners['tok-1'] = ('saved-uid', 'jerilyn46@gmail.com');
    });

    test('reports a conflict and holds the token, changing nothing', () async {
      expect(await svc.signInWithGoogle(), LinkResult.conflict);
      expect(svc.hasPendingSwitch, isTrue);
      expect(auth.uid, 'anon-1');
      expect(auth.status.linked, isFalse);
      expect(log, isEmpty);
    });

    test('switch: old anonymous data deleted, saved account active', () async {
      await svc.signInWithGoogle();
      await svc.switchToLinkedAccount();
      expect(auth.uid, 'saved-uid');
      expect(auth.status.linked, isTrue);
      // cleanup runs as the old anonymous user, before the sign-in
      expect(log, ['serverDelete:anon-1', 'forget']);
      expect(svc.hasPendingSwitch, isFalse);
    });

    test('switch still happens if cleanup fails', () async {
      await svc.signInWithGoogle();
      serverDeleteThrows = true;
      await svc.switchToLinkedAccount();
      expect(auth.uid, 'saved-uid');
    });

    test('switch with no local user skips cleanup', () async {
      auth.uid = null;
      // no user: sign-in path, not a conflict; force a pending token instead
      auth.uid = 'anon-1';
      await svc.signInWithGoogle();
      auth.uid = null;
      await svc.switchToLinkedAccount();
      expect(log, ['forget']);
      expect(auth.uid, 'saved-uid');
    });

    test('declining leaves the anonymous account alone', () async {
      await svc.signInWithGoogle();
      await svc.cancelSwitch();
      expect(svc.hasPendingSwitch, isFalse);
      expect(auth.uid, 'anon-1');
      expect(google.signOuts, 1);
      expect(log, isEmpty);
      expect(svc.switchToLinkedAccount(), throwsA(isA<GoogleLinkException>()));
    });

    test('failed switch sign-in reports a friendly error', () async {
      await svc.signInWithGoogle();
      auth.failCode = 'user-disabled';
      expect(
        svc.switchToLinkedAccount(),
        throwsA(
          isA<GoogleLinkException>().having(
            (e) => e.message,
            'message',
            'That account is disabled.',
          ),
        ),
      );
    });
  });

  group('sign out', () {
    test('drops the session on this device, keeps data (no delete)', () async {
      await svc.signInWithGoogle();
      log.clear();
      await svc.signOut();
      expect(auth.uid, isNull);
      expect(auth.status.linked, isFalse);
      expect(log, ['forget']); // push token dropped, no server delete
      expect(google.signOuts, 1);
      // the account still belongs to the Google identity
      expect(auth.owners['tok-1']!.$1, 'anon-1');
    });

    test('signing back in restores the same uid', () async {
      await svc.signInWithGoogle();
      await svc.signOut();
      expect(await svc.signInWithGoogle(), LinkResult.linked);
      expect(auth.uid, 'anon-1');
    });
  });

  group('delete my online data', () {
    test(
      'linked account: server delete, sign out of Firebase + Google',
      () async {
        await svc.signInWithGoogle();
        log.clear();
        expect(await svc.deleteMyOnlineData(), isTrue);
        expect(log, ['serverDelete:anon-1', 'forget']);
        expect(auth.uid, isNull);
        expect(google.signOuts, 1);
      },
    );

    test('server failure keeps the session so the player can retry', () async {
      await svc.signInWithGoogle();
      serverDeleteOk = false;
      expect(await svc.deleteMyOnlineData(), isFalse);
      expect(auth.uid, 'anon-1');
      expect(google.signOuts, 0);
    });

    test('no online account: nothing to delete, Google forgotten', () async {
      auth.uid = null;
      expect(await svc.deleteMyOnlineData(), isTrue);
      expect(log, isEmpty);
      expect(google.signOuts, 1);
    });

    test('flag off never touches Google', () async {
      final off = GoogleLinkService(
        google: google,
        auth: auth,
        enabled: false,
        deleteServerData: () async => true,
        forgetDevice: () async {},
      );
      expect(await off.deleteMyOnlineData(), isTrue);
      expect(google.signOuts, 0);
      expect(auth.uid, isNull);
    });
  });
}
