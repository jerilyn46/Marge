import 'package:flutter_test/flutter_test.dart';
import 'package:marge/online/delete_online_data.dart';

void main() {
  test('N2: friends on → mentions username and the 30-day hold', () {
    final m = deleteOnlineDataMessage(friends: true);
    expect(m, contains('username, online friends'));
    expect(m, contains('Your username is then held for 30 days'));
    expect(m, endsWith('This cannot be undone.'));
  });

  test('friends off → same text as 0.1.46 (no username, no 30-day hold)', () {
    expect(
      deleteOnlineDataMessage(friends: false),
      'Deletes your online account, display name, online gem balance and '
      'room history from our servers. Your name may still appear on results '
      'of games that already finished until those rooms clear within 24 '
      'hours. Offline play and your on-device gems are not affected. This '
      'cannot be undone.',
    );
  });

  test('Google link on → also says the Google link is removed', () {
    final m = deleteOnlineDataMessage(friends: true, google: true);
    expect(m, contains('that link is removed too'));
    expect(m, contains('held for 30 days'));
    expect(
      deleteOnlineDataMessage(friends: false, google: false),
      isNot(contains('Google')),
    );
  });
}
