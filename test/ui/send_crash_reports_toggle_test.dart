import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marge/services/crash_reporting.dart';
import 'package:marge/services/settings_service.dart';
import 'package:marge/ui/screens/settings_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 0.1.48: Settings "Send crash reports" (default on), saved across launches.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final applied = <bool>[];
  final toggle = find.byKey(const ValueKey('settings-send-crash-reports'));

  setUp(() {
    applied.clear();
    CrashReporting.sendCrashReports.value = true;
    CrashReporting.debugModeOverride = false; // behave like a release build
    CrashReporting.applyCollectionOverride = (v) async => applied.add(v);
    SettingsNotifier.bootstrap = const GameSettings(
      playerName: 'You',
      hasUsername: true,
      loaded: true,
    );
  });

  tearDown(() {
    CrashReporting.debugModeOverride = null;
    CrashReporting.applyCollectionOverride = null;
    CrashReporting.sendCrashReports.value = true;
    SettingsNotifier.bootstrap = null;
  });

  Future<void> pumpSettings(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: SettingsScreen())),
    );
    await tester.pumpAndSettle();
  }

  bool switchValue(WidgetTester tester) =>
      tester.widget<SwitchListTile>(toggle).value;

  testWidgets('toggle is shown and on by default', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await CrashReporting.loadSendCrashReportsPreference();
    await pumpSettings(tester);
    expect(find.text('Send crash reports'), findsOneWidget);
    expect(toggle, findsOneWidget);
    expect(switchValue(tester), isTrue);
  });

  testWidgets('turning it off saves the choice and disables collection', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await CrashReporting.loadSendCrashReportsPreference();
    await pumpSettings(tester);

    await tester.tap(toggle);
    await tester.pumpAndSettle();

    expect(switchValue(tester), isFalse);
    expect(applied, [false]);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(CrashReporting.sendCrashReportsKey), isFalse);
  });

  testWidgets('off choice survives a relaunch and shows off in Settings', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      CrashReporting.sendCrashReportsKey: false,
    });
    // Simulate a fresh process: reset the in-memory value, then load as
    // main() does before runApp.
    CrashReporting.sendCrashReports.value = true;
    expect(await CrashReporting.loadSendCrashReportsPreference(), isFalse);
    await pumpSettings(tester);
    expect(switchValue(tester), isFalse);
  });

  testWidgets('turning it back on saves and re-enables collection', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      CrashReporting.sendCrashReportsKey: false,
    });
    await CrashReporting.loadSendCrashReportsPreference();
    await pumpSettings(tester);
    expect(switchValue(tester), isFalse);

    await tester.tap(toggle);
    await tester.pumpAndSettle();

    expect(switchValue(tester), isTrue);
    expect(applied, [true]);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(CrashReporting.sendCrashReportsKey), isTrue);
  });

  test('collection: release follows the toggle; debug stays off', () {
    expect(
      CrashReporting.collectionEnabledFor(debugMode: false, userOptIn: true),
      isTrue,
    );
    expect(
      CrashReporting.collectionEnabledFor(debugMode: false, userOptIn: false),
      isFalse,
    );
    expect(
      CrashReporting.collectionEnabledFor(debugMode: true, userOptIn: true),
      isFalse,
    );
  });
}
