import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../../core/storage/secure_storage.dart';
import '../../../core/utils/json_utils.dart';
import '../domain/ad_models.dart';

class AdsRepository {
  AdsRepository({required ApiClient api, required TokenStore tokenStore})
    : _api = api,
      _tokenStore = tokenStore;

  final ApiClient _api;
  final TokenStore _tokenStore;

  Future<AdCredits> fetchCredits() async {
    return AdCredits.fromJson(await _api.getJson('/v1/ads/credits'));
  }

  /// Mints the one-time claim token for a rewarded ad. The token is passed to
  /// AdMob as custom_data and verified in the AdMob S2S callback.
  Future<RewardIntent> createIntent() async {
    return RewardIntent.fromJson(await _api.postJson('/v1/ads/reward-intent'));
  }

  /// Spends 8 credits for +7 days of premium (stacked on existing premium).
  /// The API returns a fresh access JWT with the updated signed premium claim,
  /// which replaces the stored one. The refresh token stays the same.
  Future<RedeemResult> redeem() async {
    final Map<String, dynamic> data = await _api.postJson('/v1/premium/redeem');
    final String? access = asStringOrNull(data['access_token']);
    if (access != null) {
      await _tokenStore.updateAccessToken(
        access,
        expiresInSeconds: asIntOr(data['expires_in'], 600),
      );
    }
    return RedeemResult(
      credits: asIntOr(data['credits']),
      premiumUntil: asDateOrNull(data['premium_until']),
    );
  }
}

final Provider<AdsRepository> adsRepositoryProvider = Provider<AdsRepository>(
  (Ref ref) {
    return AdsRepository(
      api: ref.watch(apiClientProvider),
      tokenStore: ref.watch(tokenStoreProvider),
    );
  },
);

final adCreditsProvider = FutureProvider.autoDispose<AdCredits>((Ref ref) async {
  ref.watch(syncRevisionProvider);
  return ref.watch(adsRepositoryProvider).fetchCredits();
});
