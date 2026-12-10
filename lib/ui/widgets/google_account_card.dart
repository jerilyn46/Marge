import 'package:flutter/material.dart';

import '../../online/google_link.dart';

/// "Save your online account" / "Saved to Google: j***@gmail.com".
///
/// Optional: shown only when MARGE_GOOGLE_LINK is on (the service reports the
/// account as unavailable otherwise) and never blocks play. [onAccountChanged]
/// fires after a switch or sign-out, when the online uid is different.
class GoogleAccountCard extends StatefulWidget {
  const GoogleAccountCard({super.key, this.service, this.onAccountChanged});

  final GoogleLinkService? service;
  final VoidCallback? onAccountChanged;

  @override
  State<GoogleAccountCard> createState() => _GoogleAccountCardState();
}

class _GoogleAccountCardState extends State<GoogleAccountCard> {
  LinkStatus? _status;
  bool _busy = false;

  GoogleLinkService get _svc => widget.service ?? GoogleLinkService.instance;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final s = await _svc.loadStatus();
    if (mounted) setState(() => _status = s);
  }

  void _toast(String text) =>
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(text)));

  Future<void> _run(Future<void> Function() op) async {
    setState(() => _busy = true);
    try {
      await op();
    } on GoogleLinkException catch (e) {
      if (mounted) _toast(e.message);
    } catch (_) {
      if (mounted) _toast('Something went wrong. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
      await _refresh();
    }
  }

  Future<bool> _confirm({
    required String title,
    required String body,
    required String yes,
    required String no,
    required Key yesKey,
    required Key noKey,
  }) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              key: noKey,
              onPressed: () => Navigator.pop(c, false),
              child: Text(no),
            ),
            TextButton(
              key: yesKey,
              onPressed: () => Navigator.pop(c, true),
              child: Text(yes),
            ),
          ],
        ),
      ) ==
      true;

  Future<void> _signIn() => _run(() async {
    final r = await _svc.signInWithGoogle();
    if (!mounted) return;
    switch (r) {
      case LinkResult.cancelled:
        return;
      case LinkResult.linked:
        _toast('Saved to your Google account.');
        widget.onAccountChanged?.call();
        return;
      case LinkResult.conflict:
        final go = await _confirm(
          title: 'Switch to your saved account?',
          body:
              'This Google account already has a saved Marge online '
              'account. Switching signs you in to it.\n\n'
              'The online progress on this device (gems, and any username '
              'or friends) will be left behind and deleted. It cannot be '
              'recovered or merged. Offline play and on-device gems are not '
              'affected.',
          yes: 'Switch to that account',
          no: 'Stay on this account',
          yesKey: const ValueKey('google-switch-confirm'),
          noKey: const ValueKey('google-switch-cancel'),
        );
        if (!go) {
          await _svc.cancelSwitch();
          return;
        }
        await _svc.switchToLinkedAccount();
        if (mounted) _toast('Switched to your saved account.');
        widget.onAccountChanged?.call();
    }
  });

  Future<void> _signOut() async {
    final go = await _confirm(
      title: 'Sign out of your saved account?',
      body:
          'Your username, friends and online gems stay with your Google '
          'account. Sign in again any time to get them back. This device '
          'will start a fresh online account.',
      yes: 'Sign out',
      no: 'Cancel',
      yesKey: const ValueKey('google-signout-confirm'),
      noKey: const ValueKey('google-signout-cancel'),
    );
    if (!go) return;
    await _run(() async {
      await _svc.signOut();
      if (mounted) _toast('Signed out. Your saved account is safe.');
      widget.onAccountChanged?.call();
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = _status;
    if (s == null || !s.available) return const SizedBox.shrink();
    if (s.linked) {
      return ListTile(
        key: const ValueKey('google-link-linked'),
        leading: const Icon(Icons.cloud_done_outlined),
        title: Text('Saved to Google: ${maskEmail(s.email)}'),
        subtitle: const Text(
          'Your username, friends and online gems follow you to a new phone.',
        ),
        trailing: TextButton(
          key: const ValueKey('google-link-signout'),
          onPressed: _busy ? null : _signOut,
          child: const Text('Sign out'),
        ),
      );
    }
    return ListTile(
      key: const ValueKey('google-link-card'),
      leading: const Icon(Icons.cloud_upload_outlined),
      title: const Text('Save your online account'),
      subtitle: const Text(
        'Optional. Sign in with Google so your username, friends and online '
        'gems survive a reinstall or a new phone. You can always play '
        'without it.',
      ),
      isThreeLine: true,
      trailing: FilledButton.tonal(
        key: const ValueKey('google-link-signin'),
        onPressed: _busy ? null : _signIn,
        child: const Text('Sign in with Google'),
      ),
    );
  }
}
