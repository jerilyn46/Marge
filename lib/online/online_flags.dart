/// Feature flag for invite/room-code remote multiplayer (WIP).
///
/// Off by default so Production builds are unaffected until Firebase is
/// configured. Enable with `--dart-define=MARGE_ONLINE_INVITE=true`.
const bool kOnlineInviteEnabled = bool.fromEnvironment(
  'MARGE_ONLINE_INVITE',
  defaultValue: false,
);

/// Friends by username (search, requests, friends list, "Invite to game").
///
/// Needs online play too. Off by default (prod) until approved; enable with
/// `--dart-define=MARGE_ONLINE_INVITE=true --dart-define=MARGE_FRIENDS=true`.
const bool kFriendsEnabled =
    kOnlineInviteEnabled &&
    bool.fromEnvironment('MARGE_FRIENDS', defaultValue: false);
