import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marge/services/friends_service.dart';
import 'package:marge/ui/screens/friends_screen.dart';
import 'package:marge/ui/screens/home_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 0.1.48: the Home chip for the local named-waiting-chairs list is
/// "Table guests", so it is not confused with Online friends.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() => FriendsNotifier.bootstrap = null);

  Future<void> pumpHome(WidgetTester tester, Map<String, Object> prefs) async {
    SharedPreferences.setMockInitialValues(prefs);
    FriendsNotifier.bootstrap = await FriendsNotifier.load();
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: HomeScreen())),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('Home chip says Table guests, not Friends, when list is empty', (
    tester,
  ) async {
    await pumpHome(tester, {});
    expect(find.text('Table guests'), findsOneWidget);
    expect(find.text('Friends'), findsNothing);
  });

  testWidgets('Home chip keeps the count suffix: Table guests · N', (
    tester,
  ) async {
    await pumpHome(tester, {
      FriendsNotifier.prefsKey:
          '[{"name":"Sam","seated":false},{"name":"Riley","seated":false}]',
    });
    expect(find.text('Table guests · 2'), findsOneWidget);
    expect(find.textContaining('Friends'), findsNothing);
  });

  testWidgets('Home chip keeps the seated suffix: Table guests · N seated', (
    tester,
  ) async {
    await pumpHome(tester, {
      FriendsNotifier.prefsKey:
          '[{"name":"Sam","seated":true},{"name":"Riley","seated":false}]',
    });
    expect(find.text('Table guests · 1 seated'), findsOneWidget);
  });

  testWidgets('tapping the chip opens the local list titled Table guests', (
    tester,
  ) async {
    await pumpHome(tester, {});
    await tester.tap(find.text('Table guests'));
    await tester.pumpAndSettle();
    expect(find.byType(FriendsScreen), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.text('Table guests'),
      ),
      findsOneWidget,
    );
    expect(find.text('Friends'), findsNothing);
  });
}
