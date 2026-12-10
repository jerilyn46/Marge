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

/// Optional "Save your online account" (link the anonymous online account to
/// Google so the username, friends and online gems survive a reinstall or a
/// new phone). Never required to play. Needs online play. Off by default;
/// enable with
/// `--dart-define=MARGE_ONLINE_INVITE=true --dart-define=MARGE_GOOGLE_LINK=true`.
const bool kGoogleLinkEnabled =
    kOnlineInviteEnabled &&
    bool.fromEnvironment('MARGE_GOOGLE_LINK', defaultValue: false);

/// Optional override of the OAuth *web* client id (the `client_type: 3` entry
/// google-services.json gets once the Google provider is enabled). Normally
/// left empty: Android then reads `default_web_client_id`, which the
/// google-services Gradle plugin generates from that same entry.
const String kGoogleWebClientId = String.fromEnvironment(
  'MARGE_GOOGLE_WEB_CLIENT_ID',
  defaultValue: '',
);
