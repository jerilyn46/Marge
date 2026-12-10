import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'auth_service.dart';
import 'friends_models.dart';

/// Friends by username. Reads are Firestore listeners on your own docs
/// (owner-only rules); every write is a Cloud Function callable so both
/// users update in one server transaction. Abstract so widget tests can fake it.
abstract class FriendsApi {
  Stream<MyProfile?> watchProfile(String uid);
  Stream<List<FriendEntry>> watchFriends(String uid);
  Stream<List<FriendRequest>> watchRequests(String uid);
  Stream<List<FriendEntry>> watchBlocks(String uid);
  Stream<List<GameInvite>> watchInvites(String uid);

  Future<String> claimUsername(String username, {String displayName = ''});
  Future<List<UserHit>> search(String query);

  /// 'pending' or 'friends' (they had already asked you).
  Future<String> sendRequest(String username);
  Future<void> respond(String uid, {required bool accept});
  Future<void> cancelRequest(String uid);
  Future<void> removeFriend(String uid);
  Future<void> block({String? uid, String? username});
  Future<void> unblock(String uid);

  /// Invite a friend into a lobby room you sit in; returns the room code.
  Future<String> invite(String friendUid, String roomId);

  /// Seat yourself from an invite; returns the room id.
  Future<String> acceptInvite(
    String inviteId, {
    required String displayName,
    required int clientGemClaim,
  });
  Future<void> declineInvite(String inviteId);
}

class FirebaseFriendsApi implements FriendsApi {
  FirebaseFriendsApi({FirebaseFunctions? functions, FirebaseFirestore? db})
    : _fnArg = functions,
      _dbArg = db;

  final FirebaseFunctions? _fnArg;
  final FirebaseFirestore? _dbArg;
  late final FirebaseFunctions _fn = _fnArg ?? FirebaseFunctions.instance;
  late final FirebaseFirestore _db = _dbArg ?? FirebaseFirestore.instance;

  Future<Map<String, dynamic>> _call(
    String name, [
    Map<String, dynamic> data = const {},
  ]) async {
    final res = await _fn.httpsCallable(name).call<Map<String, dynamic>>(data);
    return Map<String, dynamic>.from(res.data);
  }

  CollectionReference<Map<String, dynamic>> _mine(String uid, String sub) =>
      _db.collection('users').doc(uid).collection(sub);

  @override
  Stream<MyProfile?> watchProfile(String uid) => _db
      .collection('publicProfiles')
      .doc(uid)
      .snapshots()
      .map((s) => MyProfile.fromMap(s.data()));

  @override
  Stream<List<FriendEntry>> watchFriends(String uid) =>
      _mine(uid, 'friends').snapshots().map(
        (q) => [for (final d in q.docs) FriendEntry.fromMap(d.id, d.data())]
          ..sort(
            (a, b) =>
                a.username.toLowerCase().compareTo(b.username.toLowerCase()),
          ),
      );

  @override
  Stream<List<FriendRequest>> watchRequests(String uid) =>
      _mine(uid, 'requests').snapshots().map(
        (q) => [for (final d in q.docs) FriendRequest.fromMap(d.id, d.data())],
      );

  @override
  Stream<List<FriendEntry>> watchBlocks(String uid) =>
      _mine(uid, 'blocks').snapshots().map(
        (q) => [for (final d in q.docs) FriendEntry.fromMap(d.id, d.data())],
      );

  /// Query must filter on `to == uid` for the invite read rule to allow it.
  @override
  Stream<List<GameInvite>> watchInvites(String uid) => _db
      .collection('invites')
      .where('to', isEqualTo: uid)
      .snapshots()
      .map(
        (q) => [for (final d in q.docs) ?GameInvite.fromMap(d.id, d.data())],
      );

  @override
  Future<String> claimUsername(
    String username, {
    String displayName = '',
  }) async {
    final r = await _call('claimUsername', {
      'username': username.trim(),
      'displayName': displayName,
    });
    return r['username'] as String;
  }

  @override
  Future<List<UserHit>> search(String query) async {
    final r = await _call('searchUsers', {'q': query.trim()});
    final list = (r['results'] as List?) ?? const [];
    return [
      for (final m in list)
        UserHit.fromMap(Map<String, dynamic>.from(m as Map)),
    ];
  }

  @override
  Future<String> sendRequest(String username) async =>
      (await _call('sendFriendRequest', {'username': username}))['status']
          as String;

  @override
  Future<void> respond(String uid, {required bool accept}) =>
      _call('respondFriendRequest', {'uid': uid, 'accept': accept});

  @override
  Future<void> cancelRequest(String uid) =>
      _call('cancelFriendRequest', {'uid': uid});

  @override
  Future<void> removeFriend(String uid) => _call('removeFriend', {'uid': uid});

  @override
  Future<void> block({String? uid, String? username}) =>
      _call('blockUser', {'uid': ?uid, 'username': ?username});

  @override
  Future<void> unblock(String uid) => _call('unblockUser', {'uid': uid});

  @override
  Future<String> invite(String friendUid, String roomId) async =>
      (await _call('inviteFriend', {
            'friendUid': friendUid,
            'roomId': roomId,
          }))['roomCode']
          as String? ??
      '';

  @override
  Future<String> acceptInvite(
    String inviteId, {
    required String displayName,
    required int clientGemClaim,
  }) async =>
      (await _call('acceptInvite', {
            'inviteId': inviteId,
            'displayName': displayName,
            'clientGemClaim': clientGemClaim,
          }))['roomId']
          as String;

  @override
  Future<void> declineInvite(String inviteId) =>
      _call('declineInvite', {'inviteId': inviteId});
}

/// Invites for whoever is signed in, following auth changes, for the in-app
/// toast. Never creates an account: before the first online visit there is
/// no user and the stream stays empty. Errors are swallowed (toast only).
Stream<List<GameInvite>> watchSignedInInvites(FriendsApi api) {
  late StreamController<List<GameInvite>> out;
  StreamSubscription<User?>? authSub;
  StreamSubscription<List<GameInvite>>? invSub;
  out = StreamController<List<GameInvite>>(
    onListen: () async {
      if (!await OnlineAuthService.instance.ensureFirebase()) return;
      authSub = FirebaseAuth.instance.authStateChanges().listen((u) {
        unawaited(invSub?.cancel());
        invSub = null;
        if (u == null) {
          out.add(const []);
          return;
        }
        invSub = api
            .watchInvites(u.uid)
            .listen(out.add, onError: (Object _) => out.add(const []));
      });
    },
    onCancel: () async {
      await invSub?.cancel();
      await authSub?.cancel();
    },
  );
  return out.stream;
}
