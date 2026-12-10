import 'dart:async';

import 'package:flutter/material.dart';

import '../../online/friends_models.dart';
import '../../online/server_clock.dart';

/// In-app "X invited you to a game" card over every screen (friends builds
/// only). Shows the newest live invite; JOIN seats you via [onJoin], NOT NOW
/// dismisses it on the server via [onDismiss]. Expired invites drop off on
/// their own. A push (when notifications are on) covers Marge being closed.
class InviteToastHost extends StatefulWidget {
  const InviteToastHost({
    super.key,
    required this.child,
    required this.invites,
    required this.onJoin,
    required this.onDismiss,
    this.now,
    this.clock,
  });

  final Widget child;
  final Stream<List<GameInvite>> invites;
  final void Function(GameInvite invite) onJoin;
  final Future<void> Function(GameInvite invite) onDismiss;

  /// Test override. Default: [ServerClock.instance] (server-corrected time).
  final DateTime Function()? now;
  final ServerClock? clock;

  ServerClock get _clock => clock ?? ServerClock.instance;

  @override
  State<InviteToastHost> createState() => _InviteToastHostState();
}

class _InviteToastHostState extends State<InviteToastHost> {
  StreamSubscription<List<GameInvite>>? _sub;
  Timer? _tick;
  List<GameInvite> _all = const [];
  final Set<String> _hidden = {};

  @override
  void initState() {
    super.initState();
    _sub = widget.invites.listen(
      (l) => setState(() => _all = l),
      onError: (Object _) {},
    );
    if (widget.now == null) {
      widget._clock.sync().then((_) {
        if (mounted) setState(() {});
      });
    }
    // Re-check expiry so a stale invite disappears without a new snapshot.
    _tick = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted && _all.isNotEmpty) setState(() {});
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _tick?.cancel();
    super.dispose();
  }

  DateTime _now() => widget.now?.call() ?? widget._clock.now();

  GameInvite? get _current {
    final live = GameInvite.live(
      _all.where((i) => !_hidden.contains('${i.id}@${i.expiresAt}')),
      _now(),
    );
    return live.isEmpty ? null : live.first;
  }

  void _hide(GameInvite i) =>
      setState(() => _hidden.add('${i.id}@${i.expiresAt}'));

  @override
  Widget build(BuildContext context) {
    final inv = _current;
    return Stack(
      children: [
        widget.child,
        if (inv != null)
          Positioned(
            left: 12,
            right: 12,
            top: 0,
            child: SafeArea(
              child: InviteToastCard(
                key: ValueKey('invite-toast-${inv.id}'),
                invite: inv,
                minutesLeft: inv.expiresAt
                    .difference(_now())
                    .inMinutes
                    .clamp(0, 10),
                onJoin: () {
                  _hide(inv);
                  widget.onJoin(inv);
                },
                onDismiss: () {
                  _hide(inv);
                  unawaited(widget.onDismiss(inv).catchError((Object _) {}));
                },
              ),
            ),
          ),
      ],
    );
  }
}

class InviteToastCard extends StatelessWidget {
  const InviteToastCard({
    super.key,
    required this.invite,
    required this.minutesLeft,
    required this.onJoin,
    required this.onDismiss,
  });

  final GameInvite invite;
  final int minutesLeft;
  final VoidCallback onJoin;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final left = minutesLeft < 1 ? 'less than a minute' : '$minutesLeft min';
    return Material(
      elevation: 8,
      borderRadius: BorderRadius.circular(16),
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.casino_outlined),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '${invite.fromLabel} invited you to a game',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(left: 34, top: 2),
              child: Text(
                '${invite.roomCode.isEmpty ? '' : 'Room ${invite.roomCode} · '}'
                'expires in $left',
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  key: const ValueKey('invite-toast-dismiss'),
                  onPressed: onDismiss,
                  child: const Text('NOT NOW'),
                ),
                FilledButton(
                  key: const ValueKey('invite-toast-join'),
                  onPressed: onJoin,
                  child: const Text('JOIN'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
