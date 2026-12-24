import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';

import 'ads/ad_ids.dart';
import 'ads/ads_service.dart';
import 'online/pending_invite_join.dart';
import 'online/friends_api.dart';
import 'online/friends_models.dart';
import 'online/online_flags.dart';
import 'online/turn_push.dart';
import 'services/coin_ledger.dart';
import 'services/crash_reporting.dart';
import 'services/daily_gems_reminder.dart';
import 'services/friends_service.dart';
import 'services/gem_iap.dart';
import 'services/remove_ads.dart';
import 'services/rewarded_quota.dart';
import 'services/saved_games.dart';
import 'services/settings_service.dart';
import 'ui/match_provider.dart';
import 'startup_log.dart';
import 'ui/screens/home_screen.dart';
import 'ui/screens/online_lobby_screen.dart';
import 'ui/screens/online_match_screen.dart';
import 'ui/screens/username_screen.dart';
import 'ui/system_ui.dart';
import 'ui/theme/marge_theme.dart';
import 'ui/widgets/invite_toast.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  unawaited(StartupLog.mark('binding-ready'));

  // Never hit the network for fonts before (or instead of) the first frame.
  // Nunito is not bundled; runtime fetch can throw on some devices.
  GoogleFonts.config.allowRuntimeFetching = false;

  // Coin banks must be on disk before the lobby paints, so a saved
  // balance is never shown as a fresh 100 gems.
  try {
    PlayerCoinLedger.bootstrap = await PlayerCoinLedger.load();
  } catch (e, st) {
    debugPrint('main: coin ledger load failed (using defaults): $e\n$st');
  }
  try {
    FriendsNotifier.bootstrap = await FriendsNotifier.load();
  } catch (e, st) {
    debugPrint('main: friends load failed (empty list): $e\n$st');
  }
  try {
    SavedGameStore.bootstrap = await SavedGameStore.load();
  } catch (e, st) {
    debugPrint('main: saved games load failed (none to resume): $e\n$st');
  }
  try {
    SettingsNotifier.bootstrap = await SettingsNotifier.load();
  } catch (e, st) {
    debugPrint('main: settings load failed (defaults): $e\n$st');
  }

  // Remove Ads flag before the lobby paints so an owner never sees a banner
  // flash. Play restore re-confirms it after billing starts.
  await RemoveAds.load();
  await RewardedQuota.load();

  // "Send crash reports" choice, so Settings shows it right away and
  // CrashReporting.start() (after the first frame) applies it.
  await CrashReporting.loadSendCrashReportsPreference();

  final container = ProviderContainer();

  // Always paint UI first. Ads/UMP must never block or abort cold start.
  // Native MobileAdsInitProvider is stripped; Dart bootstraps after first
  // frame only when ADMOB_ENABLED=true (fail closed otherwise).
  unawaited(StartupLog.mark('before-runApp'));
  runApp(
    UncontrolledProviderScope(container: container, child: const MargeApp()),
  );
  unawaited(StartupLog.mark('runApp-returned'));

  // Edge-to-edge (Android 15 enforces it at targetSdk 35): draw behind
  // transparent system bars; screens keep controls inside SafeArea so the
  // status bar, gesture bar, Flip cover cutout and hinge never clip them.
  // After runApp (nothing native before the first frame); failures ignored.
  unawaited(applyEdgeToEdge());

  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(StartupLog.mark('first-frame'));
    // Crash reporting (Crashlytics) for every player, offline included.
    // After the first frame; failures only turn reporting off.
    unawaited(CrashReporting.start());
    // Attach the Play Billing purchase listener now (not on first Shop open)
    // so pending / unacknowledged gem purchases are credited and completed.
    // Post-frame only: nothing native before runApp. Failures are contained.
    _startGemIapSafely(container);
    if (!kAdmobEnabled) {
      debugPrint('main: ADMOB_ENABLED=false — skip ads bootstrap');
      return;
    }
    unawaited(_bootstrapAdsSafely(container));
  });
}

void _startGemIapSafely(ProviderContainer container) {
  try {
    container.read(gemIapProvider);
  } catch (e, st) {
    debugPrint('main: gem IAP start failed (Shop retries): $e\n$st');
  }
}

Future<void> _bootstrapAdsSafely(ProviderContainer container) async {
  if (!kAdmobEnabled) return;
  try {
    await container.read(adsServiceProvider).bootstrap();
  } catch (e, st) {
    debugPrint('main: ads bootstrap failed (app continues): $e\n$st');
  }
}

/// Root navigator, so a "Your turn" notification tap can open its match.
final GlobalKey<NavigatorState> margeNavigatorKey = GlobalKey<NavigatorState>();

class MargeApp extends ConsumerStatefulWidget {
  const MargeApp({super.key});

  @override
  ConsumerState<MargeApp> createState() => _MargeAppState();
}

class _MargeAppState extends ConsumerState<MargeApp>
    with WidgetsBindingObserver {
  final DailyGemsReminder _gemsReminder = DailyGemsReminder();
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Online builds only, after the first frame (nothing native before it):
    // a tap on a "Your turn" push opens / rejoins that match.
    if (kOnlineInviteEnabled) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(TurnPush.instance.startTapHandling(_openFromPush));
      });
    }
  }

  /// Same path as the "Rejoin your match" card: the lobby on that room goes
  /// straight to the match screen if it is playing.
  void _openFromPush(String roomId) {
    if (!mounted || OnlineMatchScreen.openRoomId.value == roomId) return;
    final nav = margeNavigatorKey.currentState;
    if (nav == null) return;
    final settings = ref.read(settingsProvider);
    if (!settings.loaded || !settings.hasUsername) return;
    final name = settings.playerName;
    nav.push<void>(
      MaterialPageRoute(
        builder: (_) => OnlineLobbyScreen(
          displayName: name,
          gemClaim: ref.read(coinLedgerProvider).availableHumanGems(name),
          resumeRoomId: roomId,
        ),
      ),
    );
  }

  final FriendsApi _friendsApi = FirebaseFriendsApi();
  Stream<List<GameInvite>>? _invites;

  final PendingInviteJoin<GameInvite> _pendingJoin = PendingInviteJoin();

  /// Invite toast JOIN: the lobby seats me from the invite (same checks as a
  /// room code) and goes straight to the match once the host starts.
  /// If settings aren't loaded yet (cold start), remember the invite and open
  /// it as soon as they are, instead of silently doing nothing.
  void _joinInvite(GameInvite invite) {
    _pendingJoin.request(invite);
    _openPendingJoin();
  }

  void _openPendingJoin() {
    if (!_pendingJoin.hasPending || !mounted) return;
    final nav = margeNavigatorKey.currentState;
    if (nav == null) return;
    final settings = ref.read(settingsProvider);
    // Not loaded yet, or no table name yet (username gate showing): retried
    // from build() when settings change.
    final invite = _pendingJoin.takeIfReady(
      settingsLoaded: settings.loaded,
      hasTableName: settings.hasUsername,
    );
    if (invite == null) return;
    final name = settings.playerName;
    nav.push<void>(
      MaterialPageRoute(
        builder: (_) => OnlineLobbyScreen(
          displayName: name,
          gemClaim: ref.read(coinLedgerProvider).availableHumanGems(name),
          acceptInviteId: invite.id,
        ),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Refresh resume list after background / process pause.
      unawaited(ref.read(savedGamesProvider.notifier).reload());
      // Foreground: never let the gems reminder pop over a roll. Home shows
      // the in-app prompt instead.
      unawaited(_gemsReminder.cancel());
      return;
    }
    ref.read(matchProvider.notifier).persistUnfinished();
    if (state == AppLifecycleState.paused) {
      // Backgrounded with today's drip already claimed: one reminder exactly
      // 24 h after the claim (only if notifications are already permitted).
      final at = ref.read(coinLedgerProvider).dailyGemsReminderUtc();
      if (at != null) unawaited(_gemsReminder.scheduleIfPermitted(at));
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    if (kFriendsEnabled && _pendingJoin.hasPending && settings.loaded) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _openPendingJoin());
    }
    final Widget home;
    if (!settings.loaded) {
      home = const Scaffold(body: Center(child: CircularProgressIndicator()));
    } else if (!settings.hasUsername) {
      home = const UsernameScreen();
    } else {
      home = const HomeScreen();
    }

    return MaterialApp(
      navigatorKey: margeNavigatorKey,
      title: 'Marge Dice Game',
      debugShowCheckedModeBanner: false,
      theme: buildMargeTheme(),
      home: home,
      // Friends builds: "X invited you to a game" card over every screen.
      builder: kFriendsEnabled
          ? (context, child) => InviteToastHost(
              invites: _invites ??= watchSignedInInvites(_friendsApi),
              onJoin: _joinInvite,
              onDismiss: (i) => _friendsApi.declineInvite(i.id),
              child: child ?? const SizedBox.shrink(),
            )
          : null,
    );
  }
}
