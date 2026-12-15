import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marge/online/friends_api.dart';
import 'package:marge/online/friends_models.dart';
import 'package:marge/online/online_flags.dart';
import 'package:marge/online/google_link.dart';
import 'package:marge/ui/screens/online_friends_screen.dart';
import 'package:marge/ui/widgets/google_account_card.dart';

import 'google_link_fakes.dart';

class Seeded<T> {
  Seeded(this.value);
  T value;
  final _c = StreamController<T>.broadcast();
  Stream<T> get stream async* {
    yield value;
    yield* _c.stream;
  }

  void set(T v) {
    value = v;
    _c.add(v);
  }
}

class FakeFriendsApi implements FriendsApi {
  final profile = Seeded<MyProfile?>(null);
  final friends = Seeded<List<FriendEntry>>(const []);
  final requests = Seeded<List<FriendRequest>>(const []);
  final blocks = Seeded<List<FriendEntry>>(const []);
  final calls = <String>[];
  List<UserHit> hits = const [];
  Object? failWith;

  Future<T> _log<T>(String c, T v) async {
    calls.add(c);
    if (failWith != null) throw failWith!;
    return v;
  }

  @override
  Stream<MyProfile?> watchProfile(String uid) => profile.stream;
  @override
  Stream<List<FriendEntry>> watchFriends(String uid) => friends.stream;
  @override
  Stream<List<FriendRequest>> watchRequests(String uid) => requests.stream;
  @override
  Stream<List<FriendEntry>> watchBlocks(String uid) => blocks.stream;
  @override
  Stream<List<GameInvite>> watchInvites(String uid) => const Stream.empty();
  @override
  Future<String> claimUsername(
    String username, {
    String displayName = '',
  }) async {
    final r = await _log('claim:$username', username);
    profile.set(MyProfile(username: username, displayName: displayName));
    return r;
  }

  @override
  Future<List<UserHit>> search(String query) => _log('search:$query', hits);
  @override
  Future<String> sendRequest(String username) =>
      _log('request:$username', 'pending');
  @override
  Future<void> respond(String uid, {required bool accept}) =>
      _log('respond:$uid:$accept', null);
  @override
  Future<void> cancelRequest(String uid) => _log('cancel:$uid', null);
  @override
  Future<void> removeFriend(String uid) => _log('remove:$uid', null);
  @override
  Future<void> block({String? uid, String? username}) =>
      _log('block:${uid ?? username}', null);
  @override
  Future<void> unblock(String uid) => _log('unblock:$uid', null);
  @override
  Future<String> invite(String friendUid, String roomId) =>
      _log('invite:$friendUid:$roomId', 'ABC234');
  @override
  Future<String> acceptInvite(
    String inviteId, {
    required String displayName,
    required int clientGemClaim,
  }) => _log('accept:$inviteId', 'room1');
  @override
  Future<void> declineInvite(String inviteId) =>
      _log('decline:$inviteId', null);
}

const ana = FriendEntry(uid: 'uAna', username: 'Ana_2', displayName: 'Ana');
const ben = FriendEntry(uid: 'uBen', username: 'Ben_1');

void main() {
  late FakeFriendsApi api;
  late List<String> opened;
  late List<String> lobbyAsked;
  late List<Uri> mailed;
  late bool mailOk;

  setUp(() {
    api = FakeFriendsApi();
    opened = [];
    lobbyAsked = [];
    mailed = [];
    mailOk = true;
  });

  Future<void> pumpScreen(WidgetTester t) async {
    await t.pumpWidget(
      MaterialApp(
        home: OnlineFriendsScreen(
          displayName: 'Jerilyn R',
          gemClaim: 100,
          api: api,
          signIn: () async => 'me',
          lobbyFor: (uid) async {
            lobbyAsked.add(uid);
            return 'room1';
          },
          openRoom: (_, id) => opened.add(id),
          launchMail: (u) async {
            mailed.add(u);
            return mailOk;
          },
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets(
    'no username yet: prompt with suggestion; local check before server',
    (t) async {
      await pumpScreen(t);
      expect(find.text('Pick a username'), findsOneWidget);
      expect(find.widgetWithText(TextField, 'Jerilyn_R'), findsOneWidget);
      await t.enterText(
        find.byKey(const ValueKey('friends-username-field')),
        'ab',
      );
      await t.tap(find.byKey(const ValueKey('friends-username-save')));
      await t.pumpAndSettle();
      expect(find.text('Use 3–16 characters.'), findsOneWidget);
      expect(api.calls, isEmpty);
      await t.enterText(
        find.byKey(const ValueKey('friends-username-field')),
        'Jeri_46',
      );
      await t.tap(find.byKey(const ValueKey('friends-username-save')));
      await t.pumpAndSettle();
      expect(api.calls, ['claim:Jeri_46']);
      expect(find.byKey(const ValueKey('friends-my-username')), findsOneWidget);
      expect(find.text('Jeri_46'), findsOneWidget);
      expect(find.textContaining('No online friends yet'), findsOneWidget);
    },
  );

  testWidgets('taken username shows the server message', (t) async {
    api.failWith = Exception('boom');
    await pumpScreen(t);
    await t.enterText(
      find.byKey(const ValueKey('friends-username-field')),
      'Jeri_46',
    );
    await t.tap(find.byKey(const ValueKey('friends-username-save')));
    await t.pumpAndSettle();
    expect(
      find.text('Something went wrong. Please try again.'),
      findsOneWidget,
    );
    expect(find.text('Pick a username'), findsOneWidget);
  });

  testWidgets('friends list: INVITE uses my lobby, invites, opens the room', (
    t,
  ) async {
    api.profile.value = const MyProfile(username: 'Jeri_46');
    api.friends.value = const [ana, ben];
    await pumpScreen(t);
    expect(find.text('Ana (Ana_2)'), findsOneWidget);
    expect(find.text('Ben_1'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('friends-invite-uAna')));
    await t.pumpAndSettle();
    expect(lobbyAsked, ['me']);
    expect(api.calls, ['invite:uAna:room1']);
    expect(opened, ['room1']);
    expect(
      find.text('Invited Ana_2 to room ABC234. The invite lasts 10 minutes.'),
      findsOneWidget,
    );
  });

  testWidgets('remove and block a friend need confirmation', (t) async {
    api.profile.value = const MyProfile(username: 'Jeri_46');
    api.friends.value = const [ana];
    await pumpScreen(t);
    await t.tap(find.byKey(const ValueKey('friends-menu-uAna')));
    await t.pumpAndSettle();
    await t.tap(find.text('Remove friend'));
    await t.pumpAndSettle();
    expect(find.text('Remove Ana_2?'), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(api.calls, isEmpty);
    await t.tap(find.byKey(const ValueKey('friends-menu-uAna')));
    await t.pumpAndSettle();
    await t.tap(find.text('Block'));
    await t.pumpAndSettle();
    expect(find.textContaining("They aren't told"), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('friends-confirm')));
    await t.pumpAndSettle();
    expect(api.calls, ['block:uAna']);
  });

  testWidgets('Report username: friend menu opens an email to support', (
    t,
  ) async {
    api.profile.value = const MyProfile(username: 'Jeri_46');
    api.friends.value = const [ana];
    await pumpScreen(t);
    await t.tap(find.byKey(const ValueKey('friends-menu-uAna')));
    await t.pumpAndSettle();
    expect(find.text('Block'), findsOneWidget, reason: 'next to Block');
    await t.tap(find.text('Report username'));
    await t.pumpAndSettle();
    expect(mailed, hasLength(1));
    final u = mailed.single;
    expect(u.scheme, 'mailto');
    expect(u.path, 'jerilyn46@gmail.com');
    expect(u.queryParameters['subject'], 'Marge: report username Ana_2');
    expect(
      u.queryParameters['body'],
      'Reported username: Ana_2\nReported by: Jeri_46\nReason: \n',
    );
    expect(u.toString(), isNot(contains('+')), reason: 'spaces as %20');
    expect(api.calls, isEmpty, reason: 'no server call, no block');
  });

  testWidgets('Report username: requests and search results; toast if no '
      'email app', (t) async {
    mailOk = false;
    api.profile.value = const MyProfile(username: 'Jeri_46');
    api.requests.value = const [FriendRequest(ben, RequestDirection.incoming)];
    api.hits = const [UserHit(username: 'Cat_1', displayName: 'Cat')];
    await pumpScreen(t);
    await t.tap(find.byKey(const ValueKey('friends-menu-uBen')));
    await t.pumpAndSettle();
    await t.tap(find.text('Report username'));
    await t.pumpAndSettle();
    expect(
      mailed.single.queryParameters['subject'],
      'Marge: report username Ben_1',
    );
    expect(
      find.text(
        'No email app found. To report Ben_1, email jerilyn46@gmail.com.',
      ),
      findsOneWidget,
    );
    await t.enterText(find.byKey(const ValueKey('friends-search')), 'cat');
    await t.tap(find.byKey(const ValueKey('friends-search-go')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('friends-hit-menu-Cat_1')));
    await t.pumpAndSettle();
    expect(find.text('Block'), findsOneWidget);
    await t.tap(find.text('Report username'));
    await t.pumpAndSettle();
    expect(
      mailed.last.queryParameters['subject'],
      'Marge: report username Cat_1',
    );
  });

  testWidgets('requests: accept / decline incoming, cancel outgoing', (
    t,
  ) async {
    api.profile.value = const MyProfile(username: 'Jeri_46');
    api.requests.value = const [
      FriendRequest(ana, RequestDirection.incoming),
      FriendRequest(ben, RequestDirection.outgoing),
    ];
    await pumpScreen(t);
    expect(find.text('Wants to be friends'), findsOneWidget);
    expect(find.text('Request sent'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('friends-accept-uAna')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('friends-decline-uAna')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('friends-cancel-uBen')));
    await t.pumpAndSettle();
    expect(api.calls, [
      'respond:uAna:true',
      'respond:uAna:false',
      'cancel:uBen',
    ]);
  });

  testWidgets(
    'search: 3-letter minimum, results with relation, ADD sends request',
    (t) async {
      api.profile.value = const MyProfile(username: 'Jeri_46');
      api.hits = const [
        UserHit(username: 'Cat_1', displayName: 'Cat'),
        UserHit(username: 'Cathy', relation: Relation.friend),
        UserHit(username: 'Catz', relation: Relation.outgoing),
      ];
      await pumpScreen(t);
      await t.enterText(find.byKey(const ValueKey('friends-search')), 'ca');
      await t.tap(find.byKey(const ValueKey('friends-search-go')));
      await t.pumpAndSettle();
      expect(
        find.text('Type at least 3 letters of a username.'),
        findsOneWidget,
      );
      expect(api.calls, isEmpty);
      await t.enterText(find.byKey(const ValueKey('friends-search')), 'CAT');
      await t.tap(find.byKey(const ValueKey('friends-search-go')));
      await t.pumpAndSettle();
      expect(api.calls, ['search:cat']);
      expect(find.text('Friends'), findsWidgets);
      expect(find.text('Requested'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('friends-add-Cat_1')));
      await t.pumpAndSettle();
      expect(api.calls, ['search:cat', 'request:Cat_1', 'search:cat']);
      expect(find.text('Friend request sent to Cat_1.'), findsOneWidget);
    },
  );

  testWidgets('blocked list can unblock', (t) async {
    api.profile.value = const MyProfile(username: 'Jeri_46');
    api.blocks.value = const [ben];
    await pumpScreen(t);
    await t.tap(find.text('Blocked (1)'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('friends-unblock-uBen')));
    await t.pumpAndSettle();
    expect(api.calls, ['unblock:uBen']);
  });

  testWidgets(
    'lobby invite sheet: invite, then marked invited; seated friend not invitable',
    (t) async {
      api.friends.value = const [ana, ben];
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: InviteFriendSheet(
              api: api,
              uid: 'me',
              roomId: 'room9',
              seatedUids: const {'uBen'},
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('At the table'), findsOneWidget);
      await t.tap(
        find.descendant(
          of: find.byKey(const ValueKey('invite-sheet-uAna')),
          matching: find.text('INVITE'),
        ),
      );
      await t.pumpAndSettle();
      expect(api.calls, ['invite:uAna:room9']);
      expect(find.text('Invited ✓'), findsOneWidget);
    },
  );

  testWidgets(
    'Google card: off by default; on, a switch reloads for the new uid',
    (t) async {
      // No card unless MARGE_GOOGLE_LINK is compiled in (off by default).
      await pumpScreen(t);
      expect(
        find.byType(GoogleAccountCard),
        kGoogleLinkEnabled ? findsOneWidget : findsNothing,
      );

      final auth = FakeAuth(uid: 'me')
        ..owners['tok-1'] = ('saved', 'jerilyn46@gmail.com');
      final svc = GoogleLinkService(
        google: FakeGoogle(),
        auth: auth,
        enabled: true,
        deleteServerData: () async => true,
        forgetDevice: () async {},
      );
      final uids = <String?>[];
      await t.pumpWidget(
        MaterialApp(
          home: OnlineFriendsScreen(
            key: UniqueKey(),
            displayName: 'Jerilyn R',
            gemClaim: 100,
            api: api,
            signIn: () async {
              uids.add(auth.uid);
              return auth.uid;
            },
            googleLink: svc,
            showGoogleCard: true,
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.byType(GoogleAccountCard), findsOneWidget);
      expect(
        find.text('Pick a username'),
        findsOneWidget,
      ); // card never blocks it
      await t.tap(find.byKey(const ValueKey('google-link-signin')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('google-switch-confirm')));
      await t.pumpAndSettle();
      expect(uids, ['me', 'saved']);
      expect(find.text('Saved to Google: j***@gmail.com'), findsOneWidget);
    },
  );
}
