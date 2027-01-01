import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../../core/utils/json_utils.dart';
import '../domain/subscription_models.dart';

class BillingRepository {
  BillingRepository(this._api);

  final ApiClient _api;

  Future<SubscriptionStatus> fetchStatus() async {
    return SubscriptionStatus.fromJson(await _api.getJson('/v1/subscription'));
  }

  /// [plan] is 'month' or 'year'. The server maps it to a Stripe price id;
  /// the client never sends a price or amount.
  Future<Uri> createCheckoutSession(String plan) async {
    final Map<String, dynamic> data = await _api.postJson(
      '/v1/billing/checkout-session',
      body: <String, dynamic>{'plan': plan},
    );
    return Uri.parse(asStringOr(data['url']));
  }

  Future<Uri> createPortalSession() async {
    final Map<String, dynamic> data = await _api.postJson(
      '/v1/billing/portal-session',
    );
    return Uri.parse(asStringOr(data['url']));
  }
}

final Provider<BillingRepository> billingRepositoryProvider =
    Provider<BillingRepository>((Ref ref) {
      return BillingRepository(ref.watch(apiClientProvider));
    });

final subscriptionStatusProvider =
    FutureProvider.autoDispose<SubscriptionStatus>((Ref ref) async {
      ref.watch(syncRevisionProvider);
      return ref.watch(billingRepositoryProvider).fetchStatus();
    });
