/// Client mirror of functions/src/friends.ts `validateUsername` so the
/// username prompt can explain a problem before calling the server. The
/// server is authoritative; test/online/username_rules_test.dart parses the
/// TypeScript lists so the two cannot drift.
class UsernameRules {
  UsernameRules._();

  static const min = 3;
  static const max = 16;
  static const searchMin = 3;

  static const reserved = <String>[
    'admin', 'administrator', 'marge', 'margeofficial', 'marge_official', //
    'margesupport', 'marge_support', 'margeteam', 'marge_team', 'moderator',
    'mod', 'support', 'help', 'helpdesk', 'staff', 'official', 'system',
    'root', 'null', 'undefined', 'everyone', 'bot', 'owner', 'developer',
    'dev', 'security', 'player', 'host', 'guest', 'anonymous', 'deleted',
    'left_player', 'you', 'me',
  ];

  static const reservedPrefixes = <String>[
    'admin', 'moderator', 'marge_', 'official_', 'support_', //
  ];

  static const blockedSubstrings = <String>[
    'fuck', 'shit', 'cunt', 'nigger', 'nigga', 'faggot', 'bitch', 'whore', //
    'slut', 'rapist', 'hitler', 'nazi', 'kike', 'chink', 'retard', 'pedo',
    'molest', 'kkk', 'porn',
  ];

  static final _chars = RegExp(r'^[A-Za-z0-9_]+$');
  static const _leet = {
    '0': 'o', '1': 'i', '3': 'e', '4': 'a', '5': 's', '7': 't', '8': 'b', //
  };

  static String _fold(String lower) =>
      lower.replaceAll('_', '').split('').map((c) => _leet[c] ?? c).join();

  /// Null when [raw] is a valid username, else one plain sentence.
  static String? problem(String raw) {
    final name = raw.trim();
    if (name.length < min || name.length > max) {
      return 'Use $min–$max characters.';
    }
    if (!_chars.hasMatch(name)) return 'Letters, numbers and _ only.';
    final lower = name.toLowerCase();
    if (reserved.contains(lower) ||
        reservedPrefixes.any((p) => lower.startsWith(p))) {
      return 'That username is reserved.';
    }
    final folded = _fold(lower);
    if (blockedSubstrings.any((w) => folded.contains(w) || lower.contains(w))) {
      return "That username isn't allowed.";
    }
    return null;
  }

  /// A starting suggestion from the table name: allowed characters only,
  /// spaces → underscore, capped. May still be invalid (caller checks).
  static String suggestFrom(String tableName) {
    final s = tableName
        .trim()
        .replaceAll(RegExp(r'\s+'), '_')
        .replaceAll(RegExp(r'[^A-Za-z0-9_]'), '');
    return s.length > max ? s.substring(0, max) : s;
  }

  /// Search text → lowercase prefix, or null if too short / bad characters.
  static String? searchPrefix(String raw) {
    final q = raw.trim().toLowerCase();
    if (q.length < searchMin || q.length > max) return null;
    return RegExp(r'^[a-z0-9_]+$').hasMatch(q) ? q : null;
  }
}
