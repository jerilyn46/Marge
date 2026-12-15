# Crashlytics (Firebase crash reporting)

Status: added on `feature/crashlytics` (not merged until Jerilyn says "Merge").
Firebase project: `marge-online`.

| Build | Package | Firebase Android app id |
|---|---|---|
| Production (Play) | `com.jerilynroberts.marge` | `1:591247134321:android:c4321c11177ac9b17455d0` |
| QA side-by-side (`-PMARGE_QA=true`) | `com.jerilynroberts.marge.qa` | `1:591247134321:android:1a2fa66c5aa624167455d0` |

`google-services.json` (gitignored, copied from `/home/box/secrets/marge-firebase/`
for builds) has both clients.

## What is wired

- Dart: `firebase_crashlytics` 6.1.0 (needs `firebase_core` ^5.1.0; the repo has 5.1.0).
- Gradle: `com.google.firebase.crashlytics` 3.0.8, version in
  `android/settings.gradle.kts` (same pattern as google-services), declared
  `apply false` in `android/app/build.gradle.kts` and applied, together with
  google-services, only when `android/app/google-services.json` exists and
  before the `android {}` block (the build-type extension is registered when
  the plugin is applied). Builds without the config still work.
- Release build type: `mappingFileUploadEnabled = true`,
  `nativeSymbolUploadEnabled = false`.
- Crashlytics 3.x only ties `uploadCrashlyticsMappingFileRelease` to
  `minifyReleaseWithR8`. R8 is off in Marge (Flip 7 cold start), so
  `assembleRelease` / `bundleRelease` are given `finalizedBy` that upload task.
  With no R8 mapping the task reports `NO-SOURCE` (skipped), never fails.
  Debug builds have no upload task.
- Dart init: `CrashReporting.start()` runs in the post-first-frame callback in
  `main.dart`, so nothing Firebase runs before the lobby paints. It calls
  `Firebase.initializeApp()` itself (offline players included), sets
  `FlutterError.onError` (chains the previous handler) and
  `PlatformDispatcher.instance.onError` (fatal), and sets
  `setCrashlyticsCollectionEnabled(!kDebugMode)` on every start (the setting
  persists across runs). All wrapped in try/catch.

## Test crash (debug / QA only)

Settings shows **Send test non-fatal (Crashlytics)** and **Test crash
(Crashlytics)** when `kDebugMode` or the app is the QA build. QA is detected at
runtime: `MainActivity` answers `marge/build_info` → `applicationId`, and Dart
checks the `.qa` suffix. No extra dart-define is needed for `-PMARGE_QA=true`.
Production release never shows them.

To verify:
1. Install a QA release build (collection is off in debug builds).
2. Settings → Test crash (Crashlytics) → Crash now.
3. Reopen the app (the report uploads on the next start).
4. Firebase console → Crashlytics, pick the `com.jerilynroberts.marge.qa` app,
   wait about 5 minutes.

## Symbols

- R8/minify: off, so there is no Android mapping file to upload.
- Dart obfuscation: the build commands do not use `--split-debug-info` or
  `--obfuscate`, so Dart stack traces are readable as-is. If that changes, upload
  the Dart symbols for each build:
  `firebase crashlytics:symbols:upload --app=<FIREBASE_APP_ID> <split-debug-info dir>`
- Native (Flutter engine .so) symbols: `nativeSymbolUploadEnabled` is off.

## Privacy

Crashlytics collects crash logs and diagnostics (stack traces, device model,
OS version, app version, a Crashlytics installation id). Before this ships to
production, update the privacy policy and the Play Console Data safety form
(App info and performance → Crash logs, Diagnostics).
