import '../../../core/utils/json_utils.dart';

/// Response shape of GET /v1/player/card (docs/backend-architecture.md 5.6).
class PlayerCard {
  const PlayerCard({
    required this.user,
    required this.stats,
    required this.streak,
    required this.premium,
  });

  final PlayerProfile user;
  final List<StatInfo> stats;
  final StreakInfo streak;
  final PremiumInfo premium;

  factory PlayerCard.fromJson(Map<String, dynamic> json) {
    return PlayerCard(
      user: PlayerProfile.fromJson(asMapOrEmpty(json['user'])),
      stats: asListOrEmpty(json['stats'])
          .whereType<Map<dynamic, dynamic>>()
          .map(
            (Map<dynamic, dynamic> m) =>
                StatInfo.fromJson(m.cast<String, dynamic>()),
          )
          .toList(growable: false),
      streak: StreakInfo.fromJson(asMapOrEmpty(json['streak'])),
      premium: PremiumInfo.fromJson(asMapOrEmpty(json['premium'])),
    );
  }
}

class PlayerProfile {
  const PlayerProfile({
    required this.id,
    this.username,
    required this.displayName,
    this.avatarUrl,
    required this.timezone,
    required this.rank,
    required this.level,
    required this.totalXp,
    required this.xpIntoLevel,
    this.xpForNextLevel,
    required this.progress,
  });

  final String id;
  final String? username;
  final String displayName;
  final String? avatarUrl;
  final String timezone;
  final String rank;
  final int level;
  final int totalXp;
  final int xpIntoLevel;
  final int? xpForNextLevel;
  final double progress;

  bool get isMaxLevel => xpForNextLevel == null;

  factory PlayerProfile.fromJson(Map<String, dynamic> json) {
    return PlayerProfile(
      id: asStringOr(json['id']),
      username: asStringOrNull(json['username']),
      displayName: asStringOr(json['display_name'], 'Hunter'),
      avatarUrl: asStringOrNull(json['avatar_url']),
      timezone: asStringOr(json['timezone'], 'UTC'),
      rank: asStringOr(json['rank'], 'E'),
      level: asIntOr(json['level'], 1),
      totalXp: asIntOr(json['total_xp']),
      xpIntoLevel: asIntOr(json['xp_into_level']),
      xpForNextLevel: asIntOrNull(json['xp_for_next_level']),
      progress: asDoubleOr(json['progress']),
    );
  }
}

class StatInfo {
  const StatInfo({
    required this.stat,
    required this.level,
    required this.rank,
    required this.xp,
    required this.xpIntoLevel,
    this.xpForNextLevel,
    required this.progress,
  });

  final String stat;
  final int level;
  final String rank;
  final int xp;
  final int xpIntoLevel;
  final int? xpForNextLevel;
  final double progress;

  factory StatInfo.fromJson(Map<String, dynamic> json) {
    return StatInfo(
      stat: asStringOr(json['stat']),
      level: asIntOr(json['level'], 1),
      rank: asStringOr(json['rank'], 'E'),
      xp: asIntOr(json['xp']),
      xpIntoLevel: asIntOr(json['xp_into_level']),
      xpForNextLevel: asIntOrNull(json['xp_for_next_level']),
      progress: asDoubleOr(json['progress']),
    );
  }
}

class StreakInfo {
  const StreakInfo({
    required this.currentDays,
    required this.longestDays,
    this.lastActiveDate,
  });

  final int currentDays;
  final int longestDays;
  final String? lastActiveDate;

  factory StreakInfo.fromJson(Map<String, dynamic> json) {
    return StreakInfo(
      currentDays: asIntOr(json['current_days']),
      longestDays: asIntOr(json['longest_days']),
      lastActiveDate: asStringOrNull(json['last_active_date']),
    );
  }
}

class PremiumInfo {
  const PremiumInfo({
    required this.active,
    this.until,
    this.source,
    required this.credits,
    required this.dailyAdCreditsUsed,
    required this.dailyAdCreditCap,
  });

  final bool active;
  final DateTime? until;
  final String? source;
  final int credits;
  final int dailyAdCreditsUsed;
  final int dailyAdCreditCap;

  factory PremiumInfo.fromJson(Map<String, dynamic> json) {
    return PremiumInfo(
      active: asBoolOr(json['active']),
      until: asDateOrNull(json['until']),
      source: asStringOrNull(json['source']),
      credits: asIntOr(json['credits']),
      dailyAdCreditsUsed: asIntOr(json['daily_ad_credits_used']),
      dailyAdCreditCap: asIntOr(json['daily_ad_credit_cap'], 5),
    );
  }
}
