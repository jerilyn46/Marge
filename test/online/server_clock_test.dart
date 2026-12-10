import 'package:flutter_test/flutter_test.dart';
import 'package:marge/online/app_check.dart';
import 'package:marge/online/server_clock.dart';

void main() {
  test(
    'ServerClock: offset = server - device midpoint of the round trip',
    () async {
      var device = DateTime(2026, 12, 10, 8);
      final clock = ServerClock(
        deviceNow: () => device,
        fetchServerMs: () async {
          device = device.add(const Duration(milliseconds: 200)); // round trip
          return DateTime(
            2026,
            12,
            10,
            9,
            0,
            0,
            100,
          ).millisecondsSinceEpoch; // server 1 h ahead
        },
      );
      expect(clock.synced, isFalse);
      await clock.sync();
      expect(clock.synced, isTrue);
      expect(clock.offset, const Duration(hours: 1));
      expect(clock.now(), DateTime(2026, 12, 10, 9, 0, 0, 200));
    },
  );

  test('ServerClock: failed fetch keeps device time', () async {
    final clock = ServerClock(
      fetchServerMs: () async => throw Exception('offline'),
    );
    await clock.sync();
    expect(clock.synced, isFalse);
    expect(clock.offset, Duration.zero);
  });

  test('App Check uses the debug provider in debug/test builds', () {
    expect(FriendsAppCheck.useDebugProvider, isTrue);
    expect(kMargeQaBuild, isFalse, reason: 'MARGE_QA dart-define not set here');
  });
}
