import 'package:firebase_auth/firebase_auth.dart';
import 'package:marge/online/google_link.dart';

/// Google chooser stand-in: returns [token], or null (cancelled), or throws.
class FakeGoogle implements GoogleIdTokenSource {
  String? token = 'tok-1';
  GoogleLinkException? failWith;
  int signOuts = 0;
  int picks = 0;

  @override
  Future<String?> pickAccount() async {
    picks++;
    if (failWith != null) throw failWith!;
    return token;
  }

  @override
  Future<void> signOut() async => signOuts++;
}

/// Firebase Auth stand-in. A "server" maps Google tokens to the uid that owns
/// them; linking a token someone else owns throws credential-already-in-use.
class FakeAuth implements LinkAuthPort {
  FakeAuth({this.uid, this.google = false, this.email});

  String? uid;
  bool google;
  String? email;
  bool ready = true;

  /// token -> (uid, email) of the account that already owns that Google id.
  final Map<String, (String, String)> owners = {};
  final calls = <String>[];
  String? failCode;

  @override
  Future<bool> ensureReady() async => ready;

  @override
  LinkStatus get status => !ready
      ? LinkStatus.unavailable
      : LinkStatus(
          available: true,
          hasUser: uid != null,
          linked: uid != null && google,
          email: google ? email : null,
        );

  @override
  Future<void> linkGoogle(String idToken) async {
    calls.add('link:$idToken');
    if (failCode != null) throw FirebaseAuthException(code: failCode!);
    final owner = owners[idToken];
    if (owner != null && owner.$1 != uid) {
      throw FirebaseAuthException(code: 'credential-already-in-use');
    }
    google = true; // same uid kept
    email = owner?.$2 ?? 'jerilyn46@gmail.com';
    owners[idToken] = (uid!, email!);
  }

  @override
  Future<void> signInGoogle(String idToken) async {
    calls.add('signIn:$idToken');
    if (failCode != null) throw FirebaseAuthException(code: failCode!);
    final owner = owners[idToken];
    if (owner != null) {
      uid = owner.$1;
      email = owner.$2;
    } else {
      uid = 'new-google-uid';
      email = 'jerilyn46@gmail.com';
      owners[idToken] = (uid!, email!);
    }
    google = true;
  }

  @override
  Future<void> signOut() async {
    calls.add('signOut');
    uid = null;
    google = false;
    email = null;
  }
}
