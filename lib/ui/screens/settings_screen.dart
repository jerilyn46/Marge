import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:flutter/material.dart';

import '../../debug/settle_log.dart';
import '../../services/crash_reporting.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../ads/ads_service.dart';
import '../../online/delete_online_data.dart';
import '../../online/online_flags.dart';
import '../../services/settings_service.dart';
import '../legal_links.dart';
import '../theme/marge_theme.dart';
import 'terms_screen.dart';
import '../widgets/google_account_card.dart';
import '../widgets/remove_ads_sheet.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  late TextEditingController _nameCtrl;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(
      text: ref.read(settingsProvider).playerName,
    );
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(settingsProvider);
    final n = ref.read(settingsProvider.notifier);

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            TextField(
              controller: _nameCtrl,
              decoration: const InputDecoration(
                labelText: 'Display name',
                border: OutlineInputBorder(),
                prefixIcon: Icon(Icons.person),
              ),
              onSubmitted: (v) =>
                  n.setPlayerName(v.trim().isEmpty ? 'You' : v.trim()),
              onChanged: (v) =>
                  n.setPlayerName(v.trim().isEmpty ? 'You' : v.trim()),
            ),
            const SizedBox(height: 16),
            SwitchListTile(
              title: const Text('Sound effects'),
              subtitle: const Text('Dice and table sounds'),
              value: s.sfxEnabled,
              activeThumbColor: MargeColors.gold,
              onChanged: (v) => n.setSfx(v),
            ),
            SwitchListTile(
              title: const Text('Haptics'),
              subtitle: const Text('Vibrate on rolls and wins'),
              value: s.hapticsEnabled,
              activeThumbColor: MargeColors.gold,
              onChanged: (v) => n.setHaptics(v),
            ),
            const Divider(height: 32),
            const RemoveAdsSettingsRow(restoreInAdsOffBuild: true),
            ListTile(
              leading: const Icon(Icons.menu_book_rounded),
              title: const Text('Reset rules onboarding'),
              onTap: () async {
                await n.setSeenRules(false);
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Rules tip will show next play'),
                    ),
                  );
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.privacy_tip_outlined),
              title: const Text('Privacy / ad consent'),
              subtitle: const Text(
                'UMP privacy options (EU/EEA/UK when required)',
              ),
              onTap: () async {
                final ads = ref.read(adsServiceProvider);
                final required = await ads.isPrivacyOptionsRequired();
                if (!context.mounted) return;
                if (required) {
                  await ads.showPrivacyOptions();
                } else {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text(
                        'Privacy options not required in this region '
                        '(or ads unavailable on this platform).',
                      ),
                    ),
                  );
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.policy_outlined),
              title: const Text('Privacy policy'),
              subtitle: const Text('jerilyn46.github.io/Marge/privacy-policy'),
              trailing: const Icon(Icons.open_in_new_rounded, size: 18),
              onTap: () => LegalLinks.open(
                context,
                LegalLinks.privacyPolicyUri,
                fallback: LegalLinks.privacyPolicyUrl,
              ),
            ),
            ListTile(
              leading: const Icon(Icons.gavel_rounded),
              title: const Text('Terms of Use'),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const TermsScreen()),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.mail_outline_rounded),
              title: const Text('Contact support'),
              subtitle: const Text(LegalLinks.supportEmail),
              onTap: () => LegalLinks.open(
                context,
                LegalLinks.supportMailUri,
                fallback: LegalLinks.supportEmail,
              ),
            ),
            if (kGoogleLinkEnabled) const GoogleAccountCard(),
            if (kOnlineInviteEnabled) const DeleteOnlineDataTile(),
            const SendCrashReportsTile(),
            const CrashlyticsTestTile(),
            const SizedBox(height: 24),
            // Long-press the version for the dice-lock breadcrumbs (support).
            GestureDetector(
              key: const ValueKey('settings-version'),
              onLongPress: () => showDialog<void>(
                context: context,
                builder: (_) => const SettleLogDialog(),
              ),
              child: Text(
                'Version $kAppVersion',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: MargeColors.cream.withValues(alpha: 0.55),
                  fontSize: 12,
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Marge Dice Game · com.jerilynroberts.marge\nVirtual gems only — no real money.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: MargeColors.cream.withValues(alpha: 0.55),
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Hidden support view: the last dice-lock breadcrumbs, for a screenshot.
class SettleLogDialog extends StatelessWidget {
  const SettleLogDialog({super.key});

  @override
  Widget build(BuildContext context) {
    final lines = SettleLog.entries.reversed.map((e) => e.toString()).toList();
    return AlertDialog(
      title: const Text('Dice lock log'),
      content: SizedBox(
        width: double.maxFinite,
        child: lines.isEmpty
            ? const Text('No entries yet.')
            : ListView(
                shrinkWrap: true,
                children: [
                  for (final l in lines)
                    Text(
                      l,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 11,
                      ),
                    ),
                ],
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }
}

/// Debug/QA-only Crashlytics checks: a non-fatal report and a forced crash.
/// Hidden in production release builds (see [CrashReporting.testToolsVisible]).
class CrashlyticsTestTile extends StatefulWidget {
  const CrashlyticsTestTile({
    super.key,
    this.debugModeOverride,
    this.qaBuildOverride,
  });

  /// Test hooks: pretend debug mode / QA build on or off.
  final bool? debugModeOverride;
  final bool? qaBuildOverride;

  @override
  State<CrashlyticsTestTile> createState() => _CrashlyticsTestTileState();
}

class _CrashlyticsTestTileState extends State<CrashlyticsTestTile> {
  bool _qaBuild = false;

  bool get _debugMode => widget.debugModeOverride ?? kDebugMode;

  @override
  void initState() {
    super.initState();
    if (widget.qaBuildOverride != null) {
      _qaBuild = widget.qaBuildOverride!;
    } else if (!_debugMode) {
      unawaited(
        CrashReporting.isQaBuild().then((qa) {
          if (mounted && qa) setState(() => _qaBuild = true);
        }),
      );
    }
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _nonFatal() async {
    if (!CrashReporting.isReady) {
      _snack('Crash reporting is not available in this build.');
      return;
    }
    await CrashReporting.recordTestNonFatal();
    _snack('Test non-fatal recorded. Check Crashlytics in a few minutes.');
  }

  Future<void> _crash() async {
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Send a test crash?'),
        content: const Text(
          'Marge will close now. Open it again to send the report, then check '
          'Firebase console > Crashlytics in about 5 minutes.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Crash now'),
          ),
        ],
      ),
    );
    if (go != true) return;
    if (!CrashReporting.isReady) {
      _snack('Crash reporting is not available in this build.');
      return;
    }
    CrashReporting.forceTestCrash();
  }

  @override
  Widget build(BuildContext context) {
    if (!CrashReporting.testToolsVisible(
      debugMode: _debugMode,
      qaBuild: _qaBuild,
    )) {
      return const SizedBox.shrink();
    }
    return Column(
      key: const ValueKey('settings-crashlytics-test'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(height: 32),
        ListTile(
          leading: const Icon(Icons.bug_report_outlined),
          title: const Text('Send test non-fatal (Crashlytics)'),
          subtitle: const Text(
            'Debug/QA only. Records an error; app stays open',
          ),
          onTap: _nonFatal,
        ),
        ListTile(
          leading: const Icon(Icons.warning_amber_rounded),
          title: const Text('Test crash (Crashlytics)'),
          subtitle: const Text('Debug/QA only. Closes the app'),
          onTap: _crash,
        ),
      ],
    );
  }
}

/// Settings "Send crash reports" (Legal recommendation, 0.1.48). Default on.
/// Saved across launches and applied to Crashlytics at startup.
class SendCrashReportsTile extends StatelessWidget {
  const SendCrashReportsTile({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: CrashReporting.sendCrashReports,
      builder: (context, enabled, _) => SwitchListTile(
        key: const ValueKey('settings-send-crash-reports'),
        secondary: const Icon(Icons.bug_report_outlined),
        title: const Text('Send crash reports'),
        subtitle: const Text(
          'Share crash details so problems can be fixed. On by default.',
        ),
        value: enabled,
        activeThumbColor: MargeColors.gold,
        onChanged: (v) => unawaited(CrashReporting.setSendCrashReports(v)),
      ),
    );
  }
}
