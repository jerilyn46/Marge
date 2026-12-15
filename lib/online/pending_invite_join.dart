/// Queue for an invite-card JOIN tapped before settings (and the table name)
/// are loaded, e.g. on a cold start. Previously JOIN silently did nothing then.
class PendingInviteJoin<T> {
  T? _pending;

  bool get hasPending => _pending != null;

  void request(T invite) => _pending = invite;

  /// Returns the queued invite (and clears it) once it can be opened.
  T? takeIfReady({required bool settingsLoaded, required bool hasTableName}) {
    if (_pending == null || !settingsLoaded || !hasTableName) return null;
    final i = _pending;
    _pending = null;
    return i;
  }
}
