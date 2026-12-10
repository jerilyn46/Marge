import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marge/online/friends_models.dart';
import 'package:marge/online/server_clock.dart';
import 'package:marge/ui/widgets/invite_toast.dart';

void main() {
  final now = DateTime(2026, 12, 10, 8);
  GameInvite inv(String id, {int min = 9, String from = 'Ana'}) => GameInvite(
    id: id,
    fromUid: 'u-$id',
    fromUsername: 'ana_2',
    fromDisplayName: from,
    roomId: 'room-$id',
    roomCode: 'ABC234',
    expiresAt: now.add(Duration(minutes: min)),
  );

  late StreamController<List<GameInvite>> invites;
  late List<String> joined, dismissed;

  setUp(() {
    invites = StreamController<List<GameInvite>>();
    joined = [];
    dismissed = [];
  });

  Future<void> pumpHost(WidgetTester t) => t.pumpWidget(
    MaterialApp(
      builder: (context, child) => InviteToastHost(
        invites: invites.stream,
        now: () => now,
        onJoin: (i) => joined.add(i.id),
        onDismiss: (i) async => dismissed.add(i.id),
        child: child!,
      ),
      home: const Scaffold(body: Text('home')),
    ),
  );

  testWidgets('no invites: nothing over the app', (t) async {
    await pumpHost(t);
    invites.add(const []);
    await t.pump();
    expect(find.text('home'), findsOneWidget);
    expect(find.byKey(const ValueKey('invite-toast-join')), findsNothing);
  });

  testWidgets(
    'live invite shows who, room and time left; JOIN joins and hides',
    (t) async {
      await pumpHost(t);
      invites.add([inv('a')]);
      await t.pump();
      expect(find.text('Ana invited you to a game'), findsOneWidget);
      expect(find.text('Room ABC234 · expires in 9 min'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('invite-toast-join')));
      await t.pump();
      expect(joined, ['a']);
      expect(find.byKey(const ValueKey('invite-toast-join')), findsNothing);
    },
  );

  testWidgets('NOT NOW dismisses on the server; next invite shows', (t) async {
    await pumpHost(t);
    invites.add([inv('a', min: 9), inv('b', min: 5, from: 'Ben')]);
    await t.pump();
    expect(find.text('Ana invited you to a game'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('invite-toast-dismiss')));
    await t.pump();
    expect(dismissed, ['a']);
    expect(find.text('Ben invited you to a game'), findsOneWidget);
  });

  testWidgets('expired invites never show', (t) async {
    await pumpHost(t);
    invites.add([inv('old', min: -1)]);
    await t.pump();
    expect(find.byKey(const ValueKey('invite-toast-join')), findsNothing);
  });

  testWidgets('re-invite after dismiss shows again (new expiry)', (t) async {
    await pumpHost(t);
    invites.add([inv('a', min: 5)]);
    await t.pump();
    await t.tap(find.byKey(const ValueKey('invite-toast-dismiss')));
    await t.pump();
    expect(find.byKey(const ValueKey('invite-toast-join')), findsNothing);
    invites.add([inv('a', min: 10)]);
    await t.pump();
    expect(find.text('Room ABC234 · expires in 10 min'), findsOneWidget);
  });

  testWidgets(
    'server-time offset: device clock 20 min fast still shows a live invite',
    (t) async {
      final clock = ServerClock(
        deviceNow: () => now.add(const Duration(minutes: 20)),
      );
      clock.setOffsetForTest(
        const Duration(minutes: -20),
      ); // server 20 min behind the device
      await t.pumpWidget(
        MaterialApp(
          builder: (context, child) => InviteToastHost(
            invites: invites.stream,
            clock: clock,
            onJoin: (i) => joined.add(i.id),
            onDismiss: (i) async => dismissed.add(i.id),
            child: child!,
          ),
          home: const Scaffold(body: Text('home')),
        ),
      );
      invites.add([inv('a', min: 9)]);
      await t.pump();
      expect(find.text('Ana invited you to a game'), findsOneWidget);
      expect(find.text('Room ABC234 · expires in 9 min'), findsOneWidget);
    },
  );

  testWidgets(
    'server-time offset: device clock 20 min slow hides an expired invite',
    (t) async {
      final clock = ServerClock(
        deviceNow: () => now.subtract(const Duration(minutes: 20)),
      );
      clock.setOffsetForTest(const Duration(minutes: 20));
      await t.pumpWidget(
        MaterialApp(
          builder: (context, child) => InviteToastHost(
            invites: invites.stream,
            clock: clock,
            onJoin: (i) => joined.add(i.id),
            onDismiss: (i) async => dismissed.add(i.id),
            child: child!,
          ),
          home: const Scaffold(body: Text('home')),
        ),
      );
      invites.add([inv('old', min: -1)]);
      await t.pump();
      expect(find.byKey(const ValueKey('invite-toast-join')), findsNothing);
    },
  );
}
