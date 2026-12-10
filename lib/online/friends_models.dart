import 'package:cloud_firestore/cloud_firestore.dart';

/// Your own username (publicProfiles/{uid}); null until you pick one.
class MyProfile {
  const MyProfile({required this.username, this.displayName = ''});
  final String username;
  final String displayName;

  static MyProfile? fromMap(Map<String, dynamic>? m) {
    final u = m?['username'];
    if (u is! String || u.isEmpty) return null;
    return MyProfile(
      username: u,
      displayName: (m?['displayName'] as String?) ?? '',
    );
  }
}

/// A row in users/{me}/friends, users/{me}/requests or users/{me}/blocks.
class FriendEntry {
  const FriendEntry({
    required this.uid,
    required this.username,
    this.displayName = '',
  });
  final String uid;
  final String username;
  final String displayName;

  /// "Ana (ana_2)" when a display name differs, else the username.
  String get label =>
      displayName.isNotEmpty &&
          displayName.toLowerCase() != username.toLowerCase()
      ? '$displayName ($username)'
      : (username.isNotEmpty ? username : 'Player');

  factory FriendEntry.fromMap(String id, Map<String, dynamic> m) => FriendEntry(
    uid: id,
    username: (m['username'] as String?) ?? '',
    displayName: (m['displayName'] as String?) ?? '',
  );
}

enum RequestDirection { incoming, outgoing }

class FriendRequest {
  const FriendRequest(this.who, this.direction);
  final FriendEntry who;
  final RequestDirection direction;

  factory FriendRequest.fromMap(String id, Map<String, dynamic> m) =>
      FriendRequest(
        FriendEntry.fromMap(id, m),
        m['direction'] == 'in'
            ? RequestDirection.incoming
            : RequestDirection.outgoing,
      );
}

enum Relation { none, friend, outgoing, incoming }

/// searchUsers result: public fields only (no uid).
class UserHit {
  const UserHit({
    required this.username,
    this.displayName = '',
    this.relation = Relation.none,
  });
  final String username;
  final String displayName;
  final Relation relation;

  factory UserHit.fromMap(Map<String, dynamic> m) => UserHit(
    username: (m['username'] as String?) ?? '',
    displayName: (m['displayName'] as String?) ?? '',
    relation: switch (m['relation']) {
      'friend' => Relation.friend,
      'outgoing' => Relation.outgoing,
      'incoming' => Relation.incoming,
      _ => Relation.none,
    },
  );
}

/// invites/{from}_{to}: a friend asked you into their lobby (10-minute life).
class GameInvite {
  const GameInvite({
    required this.id,
    required this.fromUid,
    required this.fromUsername,
    this.fromDisplayName = '',
    required this.roomId,
    required this.roomCode,
    required this.expiresAt,
  });
  final String id;
  final String fromUid;
  final String fromUsername;
  final String fromDisplayName;
  final String roomId;
  final String roomCode;
  final DateTime expiresAt;

  String get fromLabel => fromDisplayName.isNotEmpty
      ? fromDisplayName
      : (fromUsername.isNotEmpty ? fromUsername : 'A friend');

  bool liveAt(DateTime now) => expiresAt.isAfter(now);

  static GameInvite? fromMap(String id, Map<String, dynamic> m) {
    final exp = m['expiresAt'];
    final at = exp is Timestamp
        ? exp.toDate()
        : exp is DateTime
        ? exp
        : null;
    final roomId = m['roomId'];
    if (at == null || roomId is! String) return null;
    return GameInvite(
      id: id,
      fromUid: (m['from'] as String?) ?? '',
      fromUsername: (m['fromUsername'] as String?) ?? '',
      fromDisplayName: (m['fromDisplayName'] as String?) ?? '',
      roomId: roomId,
      roomCode: (m['roomCode'] as String?) ?? '',
      expiresAt: at,
    );
  }

  /// Live invites, newest expiry first.
  static List<GameInvite> live(Iterable<GameInvite> all, DateTime now) =>
      all.where((i) => i.liveAt(now)).toList()
        ..sort((a, b) => b.expiresAt.compareTo(a.expiresAt));
}
