import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../online/auth_service.dart';
import '../../online/friends_api.dart';
import '../../online/friends_models.dart';
import '../../online/google_link.dart';
import '../../online/online_flags.dart';
import '../../online/online_errors.dart';
import '../../online/room_models.dart';
import '../../online/room_service.dart';
import '../../online/username_rules.dart';
import '../legal_links.dart';
import '../widgets/google_account_card.dart';
import 'online_lobby_screen.dart';

/// Online friends (behind kFriendsEnabled): pick a username, find players,
/// handle requests, and "Invite" a friend into your lobby. Not the offline
/// "Table guests" (named waiting chairs) on Home — that list is local only.
class OnlineFriendsScreen extends StatefulWidget {
  const OnlineFriendsScreen({
    super.key,
    required this.displayName,
    required this.gemClaim,
    this.api,
    this.signIn,
    this.lobbyFor,
    this.openRoom,
    this.googleLink,
    this.showGoogleCard,
    this.launchMail,
  });

  final String displayName;
  final int gemClaim;

  /// Test seams; null = Firebase / real navigation.
  final FriendsApi? api;
  final Future<String?> Function()? signIn;

  /// The lobby room to invite into: the one you already sit in, else a new
  /// 4-seat room. Returns the room id.
  final Future<String> Function(String uid)? lobbyFor;
  final void Function(BuildContext context, String roomId)? openRoom;

  /// Test seams for the optional "Save your online account" card
  /// (null = the MARGE_GOOGLE_LINK flag and the real service).
  final GoogleLinkService? googleLink;
  final bool? showGoogleCard;

  /// Opens a mailto: link; returns false when no email app handled it.
  /// Test seam; null = url_launcher.
  final Future<bool> Function(Uri uri)? launchMail;

  @override
  State<OnlineFriendsScreen> createState() => _OnlineFriendsScreenState();
}

class _OnlineFriendsScreenState extends State<OnlineFriendsScreen> {
  late final FriendsApi _api = widget.api ?? FirebaseFriendsApi();
  final _search = TextEditingController();
  String? _uid;
  String? _error;
  bool _busy = true;
  List<UserHit>? _hits;
  String? _searchNote;

  // One subscription per list for the screen's life (ListView rebuilds
  // children; Firestore snapshot streams can't be listened to twice).
  final List<StreamSubscription<Object?>> _subs = [];
  bool _profileLoaded = false;
  MyProfile? _me;
  List<FriendEntry>? _friendsList;
  List<FriendRequest> _requestList = const [];
  List<FriendEntry> _blockList = const [];

  void _listen(String uid) {
    void err(Object e) => debugPrint('marge-online[friends-stream]: $e');
    _subs.addAll([
      _api
          .watchProfile(uid)
          .listen(
            (p) => setState(() {
              _profileLoaded = true;
              _me = p;
            }),
            onError: err,
          ),
      _api
          .watchFriends(uid)
          .listen((l) => setState(() => _friendsList = l), onError: err),
      _api
          .watchRequests(uid)
          .listen((l) => setState(() => _requestList = l), onError: err),
      _api
          .watchBlocks(uid)
          .listen((l) => setState(() => _blockList = l), onError: err),
    ]);
  }

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final uid =
        await (widget.signIn ?? OnlineAuthService.instance.signInAnonymously)();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _uid = uid;
      if (uid == null) {
        _error =
            OnlineAuthService.instance.lastError ??
            "Couldn't sign you in for online play. Try again.";
      }
    });
    if (uid != null) _listen(uid);
  }

  /// The online uid changed (Google switch / sign-out): drop everything that
  /// belonged to the old account and sign in again.
  Future<void> _reinit() async {
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
    if (!mounted) return;
    setState(() {
      _busy = true;
      _uid = null;
      _error = null;
      _profileLoaded = false;
      _me = null;
      _friendsList = null;
      _requestList = const [];
      _blockList = const [];
      _hits = null;
      _searchNote = null;
    });
    await _init();
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _search.dispose();
    super.dispose();
  }

  void _toast(String text) =>
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(text)));

  /// Runs a server action; shows a friendly error. Returns false on failure.
  Future<bool> _act(Future<void> Function() op, {String? done}) async {
    setState(() => _busy = true);
    try {
      await op();
      if (done != null && mounted) _toast(done);
      return true;
    } catch (e) {
      if (mounted) {
        _toast(
          e is FriendsUiException
              ? e.message
              : OnlineErrors.friendly(e, where: 'friends'),
        );
      }
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runSearch() async {
    final q = UsernameRules.searchPrefix(_search.text);
    if (q == null) {
      setState(() {
        _hits = null;
        _searchNote = 'Type at least 3 letters of a username.';
      });
      return;
    }
    setState(() => _searchNote = null);
    await _act(() async {
      final hits = await _api.search(q);
      if (!mounted) return;
      setState(() {
        _hits = hits;
        _searchNote = hits.isEmpty ? 'No players found.' : null;
      });
    });
  }

  Future<void> _add(UserHit h) async {
    String status = 'pending';
    final ok = await _act(
      () async => status = await _api.sendRequest(h.username),
    );
    if (!ok || !mounted) return;
    _toast(
      status == 'friends'
          ? 'You and ${h.username} are now friends.'
          : 'Friend request sent to ${h.username}.',
    );
    await _runSearch();
  }

  Future<void> _invite(FriendEntry f) async {
    final uid = _uid;
    if (uid == null) return;
    String? roomId;
    String code = '';
    final ok = await _act(() async {
      roomId = await (widget.lobbyFor ?? _defaultLobbyFor)(uid);
      code = await _api.invite(f.uid, roomId!);
    });
    if (!ok || !mounted || roomId == null) return;
    _toast(
      'Invited ${f.username}${code.isEmpty ? '' : ' to room $code'}. '
      'The invite lasts 10 minutes.',
    );
    (widget.openRoom ?? _defaultOpenRoom)(context, roomId!);
  }

  Future<String> _defaultLobbyFor(String uid) async {
    final rooms = RoomService();
    final live = await rooms.findMyActiveRoom(uid);
    if (live != null && live.status == RoomStatus.lobby) return live.id;
    if (live != null) {
      throw const FriendsUiException('Finish your current match first.');
    }
    final r = await rooms.createRoom(
      seatCount: 4,
      botCount: 0,
      ante: 10,
      displayName: widget.displayName,
      clientGemClaim: widget.gemClaim,
    );
    return r.roomId;
  }

  void _defaultOpenRoom(BuildContext context, String roomId) {
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => OnlineLobbyScreen(
          displayName: widget.displayName,
          gemClaim: widget.gemClaim,
          resumeRoomId: roomId,
        ),
      ),
    );
  }

  Future<bool> _confirm(String title, String body, String yes) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Cancel'),
            ),
            TextButton(
              key: const ValueKey('friends-confirm'),
              onPressed: () => Navigator.pop(c, true),
              child: Text(yes),
            ),
          ],
        ),
      ) ==
      true;

  Future<void> _block({String? uid, required String name}) async {
    if (!await _confirm(
      'Block $name?',
      "They won't be able to find you, send you friend requests or invite "
          "you, and they'll be removed from your friends. They aren't told.",
      'Block',
    )) {
      return;
    }
    await _act(
      () => _api.block(uid: uid, username: uid == null ? name : null),
      done: '$name is blocked.',
    );
    if (_hits != null) await _runSearch();
  }

  /// "Report username": opens an email to support with the reported name and
  /// the reporter's own username (or uid). No server call.
  Future<void> _report(String name) async {
    final reported = name.isEmpty ? 'Player' : name;
    final uri = reportUsernameUri(
      reported: reported,
      reporter: (_me?.username.isNotEmpty ?? false)
          ? _me!.username
          : 'uid ${_uid ?? 'unknown'}',
    );
    var ok = false;
    try {
      ok =
          await (widget.launchMail ??
              (u) => launchUrl(u, mode: LaunchMode.externalApplication))(uri);
    } catch (_) {
      ok = false;
    }
    if (!ok && mounted) {
      _toast(
        'No email app found. To report $reported, email '
        '${LegalLinks.supportEmail}.',
      );
    }
  }

  Future<void> _remove(FriendEntry f) async {
    if (!await _confirm(
      'Remove ${f.username}?',
      "You'll both be removed from each other's friends. You can send a new "
          'request later.',
      'Remove',
    )) {
      return;
    }
    await _act(() => _api.removeFriend(f.uid), done: 'Removed ${f.username}.');
  }

  @override
  Widget build(BuildContext context) {
    final uid = _uid;
    return Scaffold(
      appBar: AppBar(title: const Text('Online friends')),
      body: Column(
        children: [
          if (widget.showGoogleCard ?? kGoogleLinkEnabled)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: GoogleAccountCard(
                service: widget.googleLink,
                onAccountChanged: _reinit,
              ),
            ),
          Expanded(child: _body(uid)),
        ],
      ),
    );
  }

  Widget _body(String? uid) {
    return Padding(
      padding: const EdgeInsets.all(20),
      child: uid == null
          ? ListView(
              children: [
                if (_busy) const LinearProgressIndicator(),
                if (_error != null)
                  Text(
                    _error!,
                    style: const TextStyle(color: Colors.redAccent),
                  ),
              ],
            )
          : !_profileLoaded
          ? const Center(child: CircularProgressIndicator())
          : _me == null
          ? ListView(
              children: [
                UsernamePrompt(
                  suggestion: UsernameRules.suggestFrom(widget.displayName),
                  displayName: widget.displayName,
                  api: _api,
                ),
              ],
            )
          : _signedIn(uid, _me!),
    );
  }

  Widget _signedIn(String uid, MyProfile me) {
    final hint = TextStyle(fontSize: 12, color: Theme.of(context).hintColor);
    return ListView(
      children: [
        if (_busy) const LinearProgressIndicator(),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.alternate_email),
          title: Text(
            me.username,
            key: const ValueKey('friends-my-username'),
            style: Theme.of(context).textTheme.titleLarge,
          ),
          subtitle: const Text('Your username. Friends search for this.'),
          trailing: IconButton(
            tooltip: 'Change username',
            icon: const Icon(Icons.edit_outlined),
            onPressed: () => showDialog<void>(
              context: context,
              builder: (c) => AlertDialog(
                content: UsernamePrompt(
                  suggestion: me.username,
                  displayName: widget.displayName,
                  api: _api,
                  onSaved: () => Navigator.pop(c),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('friends-search'),
                controller: _search,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _runSearch(),
                decoration: const InputDecoration(
                  labelText: 'Find a player by username',
                  helperText: 'At least 3 letters',
                ),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              key: const ValueKey('friends-search-go'),
              onPressed: _busy ? null : _runSearch,
              child: const Text('SEARCH'),
            ),
          ],
        ),
        if (_searchNote != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(_searchNote!, style: hint),
          ),
        for (final h in _hits ?? const <UserHit>[]) _hitTile(h),
        _requests(_requestList),
        _friends(_friendsList),
        _blocked(_blockList),
        const SizedBox(height: 16),
        Text(
          'Room codes still work: create a room in the lobby and share its '
          'code, or use JOIN BY CODE.',
          style: hint,
        ),
      ],
    );
  }

  Widget _section(String title) => Padding(
    padding: const EdgeInsets.only(top: 20, bottom: 4),
    child: Text(title, style: Theme.of(context).textTheme.titleMedium),
  );

  Widget _hitTile(UserHit h) {
    final Widget trailing = switch (h.relation) {
      Relation.friend => const Text('Friends'),
      Relation.outgoing => const Text('Requested'),
      Relation.incoming => FilledButton(
        onPressed: _busy ? null : () => _add(h),
        child: const Text('ACCEPT'),
      ),
      Relation.none => FilledButton(
        key: ValueKey('friends-add-${h.username}'),
        onPressed: _busy ? null : () => _add(h),
        child: const Text('ADD'),
      ),
    };
    return ListTile(
      key: ValueKey('friends-hit-${h.username}'),
      contentPadding: EdgeInsets.zero,
      title: Text(h.username),
      subtitle: h.displayName.isEmpty ? null : Text(h.displayName),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          trailing,
          PopupMenuButton<String>(
            key: ValueKey('friends-hit-menu-${h.username}'),
            tooltip: 'More',
            onSelected: (v) =>
                v == 'report' ? _report(h.username) : _block(name: h.username),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'block', child: Text('Block')),
              PopupMenuItem(value: 'report', child: Text('Report username')),
            ],
          ),
        ],
      ),
      onLongPress: () => _block(name: h.username),
    );
  }

  Widget _requests(List<FriendRequest> all) {
    final incoming = all
        .where((r) => r.direction == RequestDirection.incoming)
        .toList();
    final outgoing = all
        .where((r) => r.direction == RequestDirection.outgoing)
        .toList();
    if (all.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _section('Friend requests'),
        for (final r in incoming)
          ListTile(
            key: ValueKey('friends-req-in-${r.who.uid}'),
            contentPadding: EdgeInsets.zero,
            title: Text(r.who.label),
            subtitle: const Text('Wants to be friends'),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  key: ValueKey('friends-accept-${r.who.uid}'),
                  tooltip: 'Accept',
                  icon: const Icon(Icons.check_circle_outline),
                  onPressed: _busy
                      ? null
                      : () => _act(
                          () => _api.respond(r.who.uid, accept: true),
                          done: 'You and ${r.who.username} are now friends.',
                        ),
                ),
                IconButton(
                  key: ValueKey('friends-decline-${r.who.uid}'),
                  tooltip: 'Decline',
                  icon: const Icon(Icons.close),
                  onPressed: _busy
                      ? null
                      : () =>
                            _act(() => _api.respond(r.who.uid, accept: false)),
                ),
                _menu(r.who, removable: false),
              ],
            ),
          ),
        for (final r in outgoing)
          ListTile(
            key: ValueKey('friends-req-out-${r.who.uid}'),
            contentPadding: EdgeInsets.zero,
            title: Text(r.who.label),
            subtitle: const Text('Request sent'),
            trailing: TextButton(
              key: ValueKey('friends-cancel-${r.who.uid}'),
              onPressed: _busy
                  ? null
                  : () => _act(() => _api.cancelRequest(r.who.uid)),
              child: const Text('CANCEL'),
            ),
          ),
      ],
    );
  }

  Widget _menu(FriendEntry f, {bool removable = true}) =>
      PopupMenuButton<String>(
        key: ValueKey('friends-menu-${f.uid}'),
        tooltip: 'More',
        onSelected: (v) => switch (v) {
          'remove' => _remove(f),
          'report' => _report(f.username),
          _ => _block(uid: f.uid, name: f.username),
        },
        itemBuilder: (_) => [
          if (removable)
            const PopupMenuItem(value: 'remove', child: Text('Remove friend')),
          const PopupMenuItem(value: 'block', child: Text('Block')),
          const PopupMenuItem(value: 'report', child: Text('Report username')),
        ],
      );

  Widget _friends(List<FriendEntry>? friends) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _section('Friends'),
        if (friends == null)
          const LinearProgressIndicator()
        else if (friends.isEmpty)
          Text(
            'No online friends yet. Search for a username above.',
            style: TextStyle(color: Theme.of(context).hintColor),
          ),
        for (final f in friends ?? const <FriendEntry>[])
          ListTile(
            key: ValueKey('friends-row-${f.uid}'),
            contentPadding: EdgeInsets.zero,
            title: Text(f.label),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                FilledButton(
                  key: ValueKey('friends-invite-${f.uid}'),
                  onPressed: _busy ? null : () => _invite(f),
                  child: const Text('INVITE'),
                ),
                _menu(f),
              ],
            ),
          ),
      ],
    );
  }

  Widget _blocked(List<FriendEntry> blocks) {
    if (blocks.isEmpty) return const SizedBox.shrink();
    return ExpansionTile(
      key: const ValueKey('friends-blocked'),
      tilePadding: EdgeInsets.zero,
      title: Text('Blocked (${blocks.length})'),
      children: [
        for (final b in blocks)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(b.username.isEmpty ? 'Player' : b.username),
            trailing: TextButton(
              key: ValueKey('friends-unblock-${b.uid}'),
              onPressed: _busy
                  ? null
                  : () => _act(
                      () => _api.unblock(b.uid),
                      done: 'Unblocked ${b.username}.',
                    ),
              child: const Text('UNBLOCK'),
            ),
          ),
      ],
    );
  }
}

/// A plain-text failure from the friends UI itself (not the server).
/// mailto: link for "Report username". Spaces are %20 (not '+', which some
/// mail apps show literally), so the subject/body are encoded by hand.
Uri reportUsernameUri({required String reported, required String reporter}) {
  final subject = 'Marge: report username $reported';
  final body =
      'Reported username: $reported\n'
      'Reported by: $reporter\n'
      'Reason: \n';
  return Uri.parse(
    'mailto:${LegalLinks.supportEmail}'
    '?subject=${Uri.encodeComponent(subject)}'
    '&body=${Uri.encodeComponent(body)}',
  );
}

class FriendsUiException implements Exception {
  const FriendsUiException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// "Pick a username": checks the rules locally, then claims it on the server
/// (unique, case-insensitive). The profile stream then swaps in the list.
class UsernamePrompt extends StatefulWidget {
  const UsernamePrompt({
    super.key,
    required this.suggestion,
    required this.displayName,
    required this.api,
    this.onSaved,
  });

  final String suggestion;
  final String displayName;
  final FriendsApi api;
  final VoidCallback? onSaved;

  @override
  State<UsernamePrompt> createState() => _UsernamePromptState();
}

class _UsernamePromptState extends State<UsernamePrompt> {
  late final _ctl = TextEditingController(text: widget.suggestion);
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final problem = UsernameRules.problem(_ctl.text);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.api.claimUsername(
        _ctl.text.trim(),
        displayName: widget.displayName,
      );
      widget.onSaved?.call();
    } catch (e) {
      if (mounted) {
        setState(() => _error = OnlineErrors.friendly(e, where: 'username'));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text('Pick a username', style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: 6),
      const Text(
        'Friends find you by your username, so they don\'t need a room code. '
        'Only your username and display name are shown to other players.',
      ),
      const SizedBox(height: 12),
      TextField(
        key: const ValueKey('friends-username-field'),
        controller: _ctl,
        maxLength: UsernameRules.max,
        autocorrect: false,
        onChanged: (_) {
          if (_error != null) setState(() => _error = null);
        },
        onSubmitted: (_) => _save(),
        decoration: InputDecoration(
          labelText: 'Username',
          helperText: '3–16 letters, numbers or _',
          errorText: _error,
        ),
      ),
      const SizedBox(height: 8),
      ElevatedButton(
        key: const ValueKey('friends-username-save'),
        onPressed: _busy ? null : _save,
        child: const Text('SAVE USERNAME'),
      ),
    ],
  );
}

/// Lobby "Invite a friend" sheet: tap a friend to invite them into [roomId].
class InviteFriendSheet extends StatefulWidget {
  const InviteFriendSheet({
    super.key,
    required this.api,
    required this.uid,
    required this.roomId,
    this.seatedUids = const {},
  });

  final FriendsApi api;
  final String uid;
  final String roomId;
  final Set<String> seatedUids;

  @override
  State<InviteFriendSheet> createState() => _InviteFriendSheetState();
}

class _InviteFriendSheetState extends State<InviteFriendSheet> {
  late final Stream<List<FriendEntry>> _friends = widget.api.watchFriends(
    widget.uid,
  );
  final Set<String> _sent = {};
  String? _busyUid;
  String? _error;

  Future<void> _invite(FriendEntry f) async {
    setState(() {
      _busyUid = f.uid;
      _error = null;
    });
    try {
      await widget.api.invite(f.uid, widget.roomId);
      if (mounted) setState(() => _sent.add(f.uid));
    } catch (e) {
      if (mounted) {
        setState(() => _error = OnlineErrors.friendly(e, where: 'invite'));
      }
    } finally {
      if (mounted) setState(() => _busyUid = null);
    }
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: StreamBuilder<List<FriendEntry>>(
        stream: _friends,
        builder: (context, snap) {
          final list = snap.data;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Invite a friend',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              if (_error != null)
                Text(_error!, style: const TextStyle(color: Colors.redAccent)),
              if (list == null) const LinearProgressIndicator(),
              if (list != null && list.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    'No online friends yet. Add them from FRIENDS in the lobby.',
                  ),
                ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final f in list ?? const <FriendEntry>[])
                      ListTile(
                        key: ValueKey('invite-sheet-${f.uid}'),
                        title: Text(f.label),
                        trailing: widget.seatedUids.contains(f.uid)
                            ? const Text('At the table')
                            : _sent.contains(f.uid)
                            ? const Text('Invited ✓')
                            : _busyUid == f.uid
                            ? const SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : FilledButton(
                                onPressed: _busyUid == null
                                    ? () => unawaited(_invite(f))
                                    : null,
                                child: const Text('INVITE'),
                              ),
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}
