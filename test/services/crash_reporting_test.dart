import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marge/services/crash_reporting.dart';
import 'package:marge/ui/screens/settings_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = CrashReporting.buildInfoChannel;

  void mockApplicationId(String? id) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'applicationId') return id;
          return null;
        });
  }

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('collection is off in debug, on in release/profile', () {
    expect(CrashReporting.collectionEnabledFor(debugMode: true), isFalse);
    expect(CrashReporting.collectionEnabledFor(debugMode: false), isTrue);
  });

  test('test tools: debug or QA only, never prod release', () {
    expect(
      CrashReporting.testToolsVisible(debugMode: false, qaBuild: false),
      isFalse,
    );
    expect(
      CrashReporting.testToolsVisible(debugMode: true, qaBuild: false),
      isTrue,
    );
    expect(
      CrashReporting.testToolsVisible(debugMode: false, qaBuild: true),
      isTrue,
    );
  });

  test('QA build detected from the .qa applicationId', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    mockApplicationId('com.jerilynroberts.marge.qa');
    expect(await CrashReporting.isQaBuild(), isTrue);

    mockApplicationId('com.jerilynroberts.marge');
    expect(await CrashReporting.isQaBuild(), isFalse);
  });

  test('QA check fails closed when the native side is missing', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          throw PlatformException(code: 'missing');
        });
    expect(await CrashReporting.isQaBuild(), isFalse);
  });

  test('start() never throws when Firebase is unavailable', () async {
    // No Firebase platform in unit tests: init fails and reporting stays off.
    expect(await CrashReporting.start(), isFalse);
    expect(CrashReporting.isReady, isFalse);
  });

  testWidgets('Settings hides the Crashlytics test tools in prod release', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: CrashlyticsTestTile(
            debugModeOverride: false,
            qaBuildOverride: false,
          ),
        ),
      ),
    );
    expect(find.text('Test crash (Crashlytics)'), findsNothing);
    expect(find.text('Send test non-fatal (Crashlytics)'), findsNothing);
  });

  testWidgets('Settings shows the Crashlytics test tools in a QA release', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: CrashlyticsTestTile(
            debugModeOverride: false,
            qaBuildOverride: true,
          ),
        ),
      ),
    );
    expect(find.text('Test crash (Crashlytics)'), findsOneWidget);
    expect(find.text('Send test non-fatal (Crashlytics)'), findsOneWidget);
  });
}
