import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';

/// Device clock corrected by the server clock (`getServerTime` callable), so
/// invite expiry doesn't depend on a skewed phone clock.
///
/// offset = serverNow - deviceNow, measured around the round trip (half the
/// round trip is attributed to each leg). Until synced, [now] is the device
/// clock.
class ServerClock {
  ServerClock({
    Future<int> Function()? fetchServerMs,
    DateTime Function()? deviceNow,
  }) : _fetch = fetchServerMs ?? _fetchServerMs,
       _deviceNow = deviceNow ?? DateTime.now;

  static final ServerClock instance = ServerClock();

  final Future<int> Function() _fetch;
  final DateTime Function() _deviceNow;
  Duration? _offset;
  Future<void>? _syncing;

  static Future<int> _fetchServerMs() async {
    final r = await FirebaseFunctions.instance
        .httpsCallable('getServerTime')
        .call<Map<String, dynamic>>();
    final v = r.data['nowMs'];
    if (v is num) return v.toInt();
    throw StateError('bad server time');
  }

  bool get synced => _offset != null;
  Duration get offset => _offset ?? Duration.zero;

  DateTime now() => _deviceNow().add(offset);

  /// Sync once (concurrent callers share one request). Never throws.
  Future<void> sync({bool force = false}) {
    if (_offset != null && !force) return Future.value();
    return _syncing ??= _doSync().whenComplete(() => _syncing = null);
  }

  Future<void> _doSync() async {
    final t0 = _deviceNow();
    try {
      final serverMs = await _fetch();
      final t1 = _deviceNow();
      final mid = t0.add(
        Duration(microseconds: t1.difference(t0).inMicroseconds ~/ 2),
      );
      _offset = DateTime.fromMillisecondsSinceEpoch(serverMs).difference(mid);
    } catch (e) {
      debugPrint('marge-friends[server-clock]: $e');
    }
  }

  @visibleForTesting
  void setOffsetForTest(Duration? d) => _offset = d;
}
