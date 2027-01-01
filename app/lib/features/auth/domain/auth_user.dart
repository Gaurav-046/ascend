import '../../../core/utils/json_utils.dart';

/// Profile returned by POST /v1/auth/session and GET /v1/me.
class AuthUser {
  const AuthUser({
    required this.id,
    this.username,
    required this.displayName,
    required this.timezone,
    required this.level,
    required this.rank,
    required this.premium,
    this.premiumUntil,
  });

  final String id;
  final String? username;
  final String displayName;
  final String timezone;
  final int level;
  final String rank;

  /// Value of the signed claim at mint time. Display screens read live state
  /// from GET /v1/player/card instead.
  final bool premium;
  final DateTime? premiumUntil;

  factory AuthUser.fromJson(Map<String, dynamic> json) {
    return AuthUser(
      id: asStringOr(json['id']),
      username: asStringOrNull(json['username']),
      displayName: asStringOr(json['display_name'], 'Hunter'),
      timezone: asStringOr(json['timezone'], 'UTC'),
      level: asIntOr(json['level'], 1),
      rank: asStringOr(json['rank'], 'E'),
      premium: asBoolOr(json['premium']),
      premiumUntil: asDateOrNull(json['premium_until']),
    );
  }
}
