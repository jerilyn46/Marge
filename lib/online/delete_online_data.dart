import 'package:flutter/material.dart';

import 'auth_service.dart';
import 'online_flags.dart';

/// Body of the "Delete my online data?" dialog. With friends on, it also says
/// the username is held for 30 days after deletion (Tester N2): the server
/// keeps a usernameTombstones record so nobody else can take it right away.
String deleteOnlineDataMessage({required bool friends}) =>
    'Deletes your online account, display name, online gem balance'
    '${friends ? ', username, online friends, friend requests, blocks and game invites' : ''} and '
    'room history from our servers. Your name may still appear on results '
    'of games that already finished until those rooms clear within 24 '
    'hours.${friends ? ' Your username is then held for 30 days so no one '
            'else can take it right away, and released after that.' : ''} '
    'Offline play and your on-device gems are not affected. This '
    'cannot be undone.';

/// "Delete my online data" — required before online Play review.
/// Deletes the anonymous account plus server room/gem/name data.
Future<bool> confirmAndDeleteOnlineData(BuildContext context) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('Delete my online data?'),
      content: Text(deleteOnlineDataMessage(friends: kFriendsEnabled)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c, false),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(c, true),
          child: const Text('Delete'),
        ),
      ],
    ),
  );
  if (ok != true) return false;
  final done = await OnlineAuthService.instance.deleteOnlineData();
  if (context.mounted) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
          done
              ? 'Online data deleted.'
              : (OnlineAuthService.instance.lastError ?? 'Delete failed.'),
        ),
      ),
    );
  }
  return done;
}

class DeleteOnlineDataTile extends StatelessWidget {
  const DeleteOnlineDataTile({super.key});

  @override
  Widget build(BuildContext context) => ListTile(
    key: const ValueKey('settings-delete-online-data'),
    leading: const Icon(Icons.delete_forever_outlined),
    title: const Text('Delete my online data'),
    subtitle: const Text('Online account, name, gems and rooms'),
    onTap: () => confirmAndDeleteOnlineData(context),
  );
}
