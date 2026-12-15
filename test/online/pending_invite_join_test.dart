import 'package:flutter_test/flutter_test.dart';
import 'package:marge/online/pending_invite_join.dart';

void main() {
  test(
    'JOIN before settings load is queued, then opened once settings load',
    () {
      final q = PendingInviteJoin<String>();
      q.request('inv1');
      expect(q.takeIfReady(settingsLoaded: false, hasTableName: false), isNull);
      expect(q.hasPending, isTrue, reason: 'kept for later, not dropped');
      expect(
        q.takeIfReady(settingsLoaded: true, hasTableName: false),
        isNull,
        reason: 'username gate still showing',
      );
      expect(q.takeIfReady(settingsLoaded: true, hasTableName: true), 'inv1');
      expect(q.hasPending, isFalse);
      expect(
        q.takeIfReady(settingsLoaded: true, hasTableName: true),
        isNull,
        reason: 'opened only once',
      );
    },
  );
}
