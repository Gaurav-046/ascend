/// Build-time feature flags for Ascend.
///
/// MONETIZATION FLAG
/// -----------------
/// Testing phase: [monetizationEnabled] is false.
/// The app is fully free and fully unlocked for every user.
/// No ads, no credits, no subscriptions and no premium prompts.
///
/// While it is false:
/// - `/ads` and `/subscription` routes are unreachable (they redirect to home).
/// - Home quick actions and the player card premium block are hidden.
/// - [premiumAccess] returns true for every signed-in user.
/// - No ad or payment SDK is called.
///
/// The code for the ads and subscription screens stays in the app, intact.
/// To turn monetization back on, build with `--dart-define=MONETIZATION_ENABLED=true`
/// or change the default below to `true`. Nothing else needs a rewrite.
abstract final class FeatureFlags {
  /// Single switch for ads, credits, subscriptions and premium gates.
  static const bool monetizationEnabled = bool.fromEnvironment(
    'MONETIZATION_ENABLED',
    defaultValue: false,
  );

  /// True when every feature is free for every user (testing phase).
  static bool get allFeaturesUnlocked => !monetizationEnabled;

  /// The one premium check the client reads.
  ///
  /// While monetization is off this always returns true, so no feature is
  /// gated. When monetization is on it checks the signed JWT premium claim
  /// and its expiry time.
  static bool premiumAccess({
    required bool claimPremium,
    DateTime? premiumUntil,
    DateTime? now,
  }) {
    if (!monetizationEnabled) return true;
    if (!claimPremium || premiumUntil == null) return false;
    return premiumUntil.isAfter(now ?? DateTime.now().toUtc());
  }
}
