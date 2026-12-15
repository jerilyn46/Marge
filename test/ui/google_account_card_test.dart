import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marge/online/delete_online_data.dart';
import 'package:marge/online/google_link.dart';
import 'package:marge/ui/widgets/google_account_card.dart';

import '../online/google_link_fakes.dart';

void main() {
  late FakeGoogle google;
  late FakeAuth auth;
  late List<String> log;
  late GoogleLinkService svc;
  var changed = 0;

  setUp(() {
    google = FakeGoogle();
    auth = FakeAuth(uid: 'anon-1');
    log = [];
    changed = 0;
    svc = GoogleLinkService(
      google: google,
      auth: auth,
      enabled: true,
      deleteServerData: () async {
        log.add('serverDelete:${auth.uid}');
        return true;
      },
      forgetDevice: () async => log.add('forget'),
    );
  });

  Future<void> pump(WidgetTester t, {GoogleLinkService? service}) async {
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: GoogleAccountCard(
              service: service ?? svc,
              onAccountChanged: () => changed++,
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets('flag off: nothing is shown', (t) async {
    await pump(
      t,
      service: GoogleLinkService(
        google: google,
        auth: auth,
        enabled: false,
        deleteServerData: () async => true,
        forgetDevice: () async {},
      ),
    );
    expect(find.text('Save your online account'), findsNothing);
    expect(find.byKey(const ValueKey('google-link-signin')), findsNothing);
  });

  testWidgets('offer is optional and worded as such', (t) async {
    await pump(t);
    expect(find.text('Save your online account'), findsOneWidget);
    expect(
      find.textContaining('You can always play without it'),
      findsOneWidget,
    );
    expect(find.text('Sign in with Google'), findsOneWidget);
  });

  testWidgets('link keeps the uid and shows the masked email', (t) async {
    await pump(t);
    await t.tap(find.byKey(const ValueKey('google-link-signin')));
    await t.pumpAndSettle();
    expect(auth.uid, 'anon-1');
    expect(find.text('Saved to Google: j***@gmail.com'), findsOneWidget);
    expect(find.textContaining('jerilyn46'), findsNothing);
    expect(changed, 1);
  });

  testWidgets('cancelling the Google chooser does nothing', (t) async {
    google.token = null;
    await pump(t);
    await t.tap(find.byKey(const ValueKey('google-link-signin')));
    await t.pumpAndSettle();
    expect(find.text('Save your online account'), findsOneWidget);
    expect(changed, 0);
  });

  testWidgets('config error shows a friendly snackbar', (t) async {
    google.failWith = const GoogleLinkException(
      "Google sign-in isn't set up for this build yet.",
    );
    await pump(t);
    await t.tap(find.byKey(const ValueKey('google-link-signin')));
    await t.pumpAndSettle();
    expect(find.textContaining("isn't set up"), findsOneWidget);
    expect(find.text('Save your online account'), findsOneWidget);
  });

  group('already in use', () {
    setUp(() => auth.owners['tok-1'] = ('saved-uid', 'jerilyn46@gmail.com'));

    testWidgets('warns, and "Stay" leaves everything as it was', (t) async {
      await pump(t);
      await t.tap(find.byKey(const ValueKey('google-link-signin')));
      await t.pumpAndSettle();
      expect(find.text('Switch to your saved account?'), findsOneWidget);
      expect(find.textContaining('left behind'), findsOneWidget);
      expect(find.textContaining('gems'), findsWidgets);
      await t.tap(find.byKey(const ValueKey('google-switch-cancel')));
      await t.pumpAndSettle();
      expect(auth.uid, 'anon-1');
      expect(log, isEmpty);
      expect(changed, 0);
      expect(find.text('Save your online account'), findsOneWidget);
    });

    testWidgets('confirming switches to the saved account', (t) async {
      await pump(t);
      await t.tap(find.byKey(const ValueKey('google-link-signin')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('google-switch-confirm')));
      await t.pumpAndSettle();
      expect(auth.uid, 'saved-uid');
      expect(log, ['serverDelete:anon-1', 'forget']);
      expect(find.text('Saved to Google: j***@gmail.com'), findsOneWidget);
      expect(changed, 1);
    });
  });

  group('sign out', () {
    setUp(() {
      auth.google = true;
      auth.email = 'jerilyn46@gmail.com';
    });

    testWidgets('confirm → signed out, offer shown again', (t) async {
      await pump(t);
      expect(find.text('Saved to Google: j***@gmail.com'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('google-link-signout')));
      await t.pumpAndSettle();
      expect(
        find.textContaining('stay with your Google account'),
        findsOneWidget,
      );
      await t.tap(find.byKey(const ValueKey('google-signout-confirm')));
      await t.pumpAndSettle();
      expect(auth.uid, isNull);
      expect(log, ['forget']); // never a server delete
      expect(find.text('Save your online account'), findsOneWidget);
      expect(changed, 1);
    });

    testWidgets('cancel keeps the session', (t) async {
      await pump(t);
      await t.tap(find.byKey(const ValueKey('google-link-signout')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('google-signout-cancel')));
      await t.pumpAndSettle();
      expect(auth.uid, 'anon-1');
      expect(changed, 0);
    });
  });

  group('delete my online data dialog', () {
    Future<void> open(WidgetTester t, Future<bool> Function() delete) async {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (c) => TextButton(
                onPressed: () => confirmAndDeleteOnlineData(c, delete: delete),
                child: const Text('go'),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('go'));
      await t.pumpAndSettle();
    }

    testWidgets('cancel deletes nothing', (t) async {
      var ran = 0;
      await open(t, () async => ++ran > 0);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(ran, 0);
    });

    testWidgets('Delete runs the linked-account delete', (t) async {
      auth.google = true;
      await open(t, svc.deleteMyOnlineData);
      await t.tap(find.text('Delete'));
      await t.pumpAndSettle();
      expect(log, ['serverDelete:anon-1', 'forget']);
      expect(auth.uid, isNull);
      expect(google.signOuts, 1);
      expect(find.text('Online data deleted.'), findsOneWidget);
    });
  });
}
