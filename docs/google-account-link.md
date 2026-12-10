# Optional Google account linking (MARGE_GOOGLE_LINK)

Off by default. Build with
`--dart-define=MARGE_ONLINE_INVITE=true --dart-define=MARGE_GOOGLE_LINK=true`
(friends UI additionally needs `MARGE_FRIENDS=true`). Never required to play.

## Why
Online play uses anonymous Firebase Auth and the app sets `allowBackup=false`, so a
reinstall, "clear data" or a new phone creates a new uid and the player loses their
username, friends and online gems. Linking Google to the *same* uid fixes that.

## Behaviour
| Action | What happens |
| --- | --- |
| Sign in with Google (anonymous user) | `currentUser.linkWithCredential(GoogleAuthProvider.credential(idToken))`. Same uid, all data carries over. |
| Sign in with Google (no user yet, e.g. new phone) | Plain `signInWithCredential`: restores the saved account (or starts a Google-backed one). |
| Google account already owns another uid (`credential-already-in-use`) | Warning dialog: progress on this device (gems, username, friends) is left behind and deleted. **Switch to that account** deletes the abandoned anonymous account's data (the Delete-my-online-data callable, which also frees its username), then `signInWithCredential`. **Stay** changes nothing. No server-side merge in v1 (possible later feature). |
| Sign out | Push token dropped, Firebase + Google sign-out. Data stays with the Google account; the next online visit starts a fresh anonymous account. |
| Delete my online data | The existing callable deletes Firestore data (incl. #51 data) **and the Auth user (Admin SDK `deleteUser`)**, which removes the Google link; the device then signs out of Firebase and Google. The dialog copy mentions the Google link when the flag is on. |
| Status | "Saved to Google: j\*\*\*@gmail.com", masked, read from `currentUser.providerData`, display only. |

The email is never written to Firestore, `publicProfiles`, `usernames`, rooms or search.
No server, rules or functions changes were needed.

UI: `GoogleAccountCard` in Settings and at the top of the Online friends screen (also
while no username is chosen yet, so a new-phone player can restore first).
Code: `lib/online/google_link.dart` (service with fakeable ports), `lib/ui/widgets/google_account_card.dart`.
Package: `google_sign_in` 7.x (`GoogleSignIn.instance.initialize/authenticate`, Credential
Manager on Android). Only the ID token is handed to Firebase.

## Setup that must happen outside the code (DONE — Firebase / Google console setup completed Dec 10, 2026)
1. Firebase console, Authentication, Sign-in method: enable **Google** for `marge-online`
   (set the support email).
2. Firebase console, Project settings, each Android app: add SHA-1 and SHA-256 for both
   `com.jerilynroberts.marge` and `com.jerilynroberts.marge.qa`:
   * Upload key (`marge-upload.jks`; signs QA APKs and the AAB we upload):
     * SHA-1 `25:53:0F:C4:3E:25:24:FA:33:C6:81:BB:2F:D7:5A:31:68:87:DF:70`
     * SHA-256 `FC:1C:83:06:73:9C:2D:94:68:4D:53:F6:0D:05:7D:DD:FF:0B:05:23:37:85:17:E3:E9:A0:47:88:1B:57:31:A6`
   * **Play App Signing key** (Play Console, Test and release, App integrity, App signing).
     Play re-signs installs, so Google sign-in fails on Play builds without it.
   * Optional, local debug runs only: `~/.android/debug.keystore`.
3. Re-download `google-services.json` after 1 and 2. It must contain `oauth_client` entries
   (Android clients per fingerprint and the type-3 web client). Done: the fresh file
   (kept outside the repo, never committed) now has `oauth_client` entries for both apps,
   including the type-3 web client
   `591247134321-fm4orb3f7hg1tht33q5dtllts7olagsp.apps.googleusercontent.com`.
   The google-services Gradle plugin turns the web client into `default_web_client_id`, which
   google_sign_in uses as the server client id (override: `--dart-define=MARGE_GOOGLE_WEB_CLIENT_ID=...`).
4. Google Cloud console (project behind `marge-online`), Google Auth Platform / OAuth consent
   screen: app name, support email, privacy policy link, default scopes only
   (`openid`, `email`, `profile`), publish to Production (otherwise only test users can sign in).

## Testing
* `flutter analyze`, `flutter test` (unit: `test/online/google_link_test.dart`; widget:
  `test/ui/google_account_card_test.dart`, `test/online/friends_screen_test.dart`).
* `cd functions && npm test && npm run smoke:google` (Auth/Firestore/Functions emulators;
  `JAVA_HOME=/home/box/sdk/jdk-21.0.13+9-jre` and its `bin` on PATH): link keeps the uid and docs, no
  email in Firestore, already-in-use refused, switch, delete removes the Auth user.
* On device (setup 1 to 4 is done): QA build with both flags. Settings, Sign in with Google,
  "Saved to Google: x***@..."; clear app data, play online, sign in again: conflict dialog,
  switch: username, friends and gems are back. Then Sign out and Delete my online data.
