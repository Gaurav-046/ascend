import '../../../core/utils/json_utils.dart';

/// GET /v1/ads/credits response.
class AdCredits {
  const AdCredits({
    required this.credits,
    required this.lifetimeCredits,
    required this.lifetimeRedeemed,
    required this.creditsToPremium,
    this.premiumUntil,
    required this.dailyAdCreditsUsed,
    required this.dailyAdCreditCap,
  });

  final int credits;
  final int lifetimeCredits;
  final int lifetimeRedeemed;
  final int creditsToPremium;
  final DateTime? premiumUntil;
  final int dailyAdCreditsUsed;
  final int dailyAdCreditCap;

  bool get canRedeem => credits >= creditsToPremium;

  factory AdCredits.fromJson(Map<String, dynamic> json) {
    return AdCredits(
      credits: asIntOr(json['credits']),
      lifetimeCredits: asIntOr(json['lifetime_credits']),
      lifetimeRedeemed: asIntOr(json['lifetime_redeemed']),
      creditsToPremium: asIntOr(json['credits_to_premium'], 8),
      premiumUntil: asDateOrNull(json['premium_until']),
      dailyAdCreditsUsed: asIntOr(json['daily_ad_credits_used']),
      dailyAdCreditCap: asIntOr(json['daily_ad_credit_cap'], 5),
    );
  }
}

/// POST /v1/ads/reward-intent response. The claim token goes to AdMob as
/// `custom_data`; it is valid for [expiresIn] seconds.
class RewardIntent {
  const RewardIntent({
    required this.claimToken,
    required this.expiresIn,
    required this.adUnit,
    required this.minWatchSeconds,
    required this.eligible,
    required this.credits,
    required this.dailyAdCreditsUsed,
    required this.dailyAdCreditCap,
  });

  final String claimToken;
  final int expiresIn;
  final String adUnit;
  final int minWatchSeconds;
  final bool eligible;
  final int credits;
  final int dailyAdCreditsUsed;
  final int dailyAdCreditCap;

  factory RewardIntent.fromJson(Map<String, dynamic> json) {
    return RewardIntent(
      claimToken: asStringOr(json['claim_token']),
      expiresIn: asIntOr(json['expires_in'], 300),
      adUnit: asStringOr(json['ad_unit']),
      minWatchSeconds: asIntOr(json['min_watch_seconds'], 15),
      eligible: asBoolOr(json['eligible'], true),
      credits: asIntOr(json['credits']),
      dailyAdCreditsUsed: asIntOr(json['daily_ad_credits_used']),
      dailyAdCreditCap: asIntOr(json['daily_ad_credit_cap'], 5),
    );
  }
}

/// POST /v1/premium/redeem response.
class RedeemResult {
  const RedeemResult({required this.credits, this.premiumUntil});

  final int credits;
  final DateTime? premiumUntil;
}
