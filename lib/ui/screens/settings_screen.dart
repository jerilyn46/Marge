import 'package:flutter/material.dart';

import '../../debug/settle_log.dart';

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
