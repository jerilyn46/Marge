import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marge/ui/screens/online_lobby_screen.dart';

void main() {
  testWidgets('JOIN BY CODE stays disabled until a code is entered', (t) async {
    final code = TextEditingController();
    final joined = <String>[];
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              TextField(controller: code),
              JoinByCodeButton(code: code, enabled: true, onJoin: joined.add),
            ],
          ),
        ),
      ),
    );
    OutlinedButton btn() =>
        t.widget(find.byKey(const ValueKey('lobby-join-by-code')));
    expect(btn().onPressed, isNull, reason: 'empty');
    await t.enterText(find.byType(TextField), '   ');
    await t.pump();
    expect(btn().onPressed, isNull, reason: 'spaces only');
    await t.enterText(find.byType(TextField), ' abc234 ');
    await t.pump();
    expect(btn().onPressed, isNotNull);
    await t.tap(find.byKey(const ValueKey('lobby-join-by-code')));
    expect(joined, ['abc234']);
    await t.enterText(find.byType(TextField), '');
    await t.pump();
    expect(btn().onPressed, isNull, reason: 'cleared again');
  });

  testWidgets(
    'JOIN BY CODE disabled while busy / signed out even with a code',
    (t) async {
      final code = TextEditingController(text: 'ABC234');
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: JoinByCodeButton(code: code, enabled: false, onJoin: (_) {}),
          ),
        ),
      );
      final b = t.widget<OutlinedButton>(
        find.byKey(const ValueKey('lobby-join-by-code')),
      );
      expect(b.onPressed, isNull);
    },
  );
}
