import '../../../core/utils/json_utils.dart';

/// GET /v1/subscription response.
class SubscriptionStatus {
  const SubscriptionStatus({
    this.subscription,
    required this.premium,
    required this.credits,
  });

  final SubscriptionInfo? subscription;
  final PremiumState premium;
  final CreditsSummary credits;

  factory SubscriptionStatus.fromJson(Map<String, dynamic> json) {
    final dynamic sub = json['subscription'];
    return SubscriptionStatus(
      subscription: sub is Map
          ? SubscriptionInfo.fromJson(sub.cast<String, dynamic>())
          : null,
      premium: PremiumState.fromJson(asMapOrEmpty(json['premium'])),
      credits: CreditsSummary.fromJson(asMapOrEmpty(json['credits'])),
    );
  }
}

class SubscriptionInfo {
  const SubscriptionInfo({
    required this.status,
    this.planInterval,
    this.currentPeriodEnd,
    required this.cancelAtPeriodEnd,
    this.providerSubId,
  });

  final String status;
  final String? planInterval;
  final DateTime? currentPeriodEnd;
  final bool cancelAtPeriodEnd;
  final String? providerSubId;

  factory SubscriptionInfo.fromJson(Map<String, dynamic> json) {
    return SubscriptionInfo(
      status: asStringOr(json['status'], 'unknown'),
      planInterval: asStringOrNull(json['plan_interval']),
      currentPeriodEnd: asDateOrNull(json['current_period_end']),
      cancelAtPeriodEnd: asBoolOr(json['cancel_at_period_end']),
      providerSubId: asStringOrNull(json['provider_sub_id']),
    );
  }
}

class PremiumState {
  const PremiumState({required this.active, this.until, this.source});

  final bool active;
  final DateTime? until;
  final String? source;

  factory PremiumState.fromJson(Map<String, dynamic> json) {
    return PremiumState(
      active: asBoolOr(json['active']),
      until: asDateOrNull(json['until']),
      source: asStringOrNull(json['source']),
    );
  }
}

class CreditsSummary {
  const CreditsSummary({required this.credits, this.premiumUntil});

  final int credits;
  final DateTime? premiumUntil;

  factory CreditsSummary.fromJson(Map<String, dynamic> json) {
    return CreditsSummary(
      credits: asIntOr(json['credits']),
      premiumUntil: asDateOrNull(json['premium_until']),
    );
  }
}
