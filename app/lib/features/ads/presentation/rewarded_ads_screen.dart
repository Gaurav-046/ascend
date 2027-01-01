import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/providers.dart';
import '../../../core/widgets/async_status.dart';
import '../../auth/application/auth_controller.dart';
import '../data/ads_repository.dart';
import '../domain/ad_models.dart';

/// Rewarded ads screen.
///
/// Implemented here: credit balance, daily cap state, requesting the one-time
/// claim token (POST /v1/ads/reward-intent) and redeeming 8 credits for +7 days.
///
/// Not wired in this scaffold: the AdMob rewarded ad SDK itself. The AdMob
/// plugin cannot run in a scaffold without platform setup; when it is added,
/// it must show the ad with `customData: intent.claimToken`. The credit is then
/// granted by the AdMob S2S callback, not by the app.
class RewardedAdsScreen extends ConsumerStatefulWidget {
  const RewardedAdsScreen({super.key});

  @override
  ConsumerState<RewardedAdsScreen> createState() => _RewardedAdsScreenState();
}

class _RewardedAdsScreenState extends ConsumerState<RewardedAdsScreen> {
  RewardIntent? _intent;
  bool _requestingIntent = false;
  bool _redeeming = false;

  Future<void> _requestIntent() async {
    setState(() => _requestingIntent = true);
    try {
      final RewardIntent intent = await ref
          .read(adsRepositoryProvider)
          .createIntent();
      if (!mounted) return;
      setState(() => _intent = intent);
      if (!intent.eligible) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Daily ad credit limit reached. Try again tomorrow.'),
          ),
        );
      }
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _requestingIntent = false);
    }
  }

  Future<void> _redeem() async {
    setState(() => _redeeming = true);
    try {
      final RedeemResult result = await ref
          .read(adsRepositoryProvider)
          .redeem();
      ref.read(syncRevisionProvider.notifier).state++;
      ref.invalidate(adCreditsProvider);
      // Mints a fresh access JWT + rotates the refresh token so the signed
      // premium claim matches the database again.
      await ref.read(authControllerProvider.notifier).refreshSessionClaims();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Redeemed 8 credits. Premium active until ${result.premiumUntil ?? ''}.',
            ),
          ),
        );
      }
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _redeeming = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final AsyncValue<AdCredits> credits = ref.watch(adCreditsProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Rewarded ads'),
        actions: <Widget>[
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: () => ref.invalidate(adCreditsProvider),
          ),
        ],
      ),
      body: credits.when(
        loading: () => const LoadingView(),
        error: (Object e, StackTrace _) => ErrorRetryView(
          message: describeError(e),
          onRetry: () => ref.invalidate(adCreditsProvider),
        ),
        data: (AdCredits c) => ListView(
          padding: const EdgeInsets.all(16),
          children: <Widget>[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '${c.credits} credits',
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${c.creditsToPremium} credits = 7 premium days. '
                      'Days stack onto any existing premium time.',
                    ),
                    const SizedBox(height: 12),
                    ProgressRow(
                      label: 'Credits toward next 7 days',
                      valueLabel: '${c.credits}/${c.creditsToPremium}',
                      progress: c.creditsToPremium == 0
                          ? 0
                          : c.credits / c.creditsToPremium,
                    ),
                    Text(
                      'Ad credits today: ${c.dailyAdCreditsUsed}/${c.dailyAdCreditCap}'
                      '${c.premiumUntil == null ? '' : ' · Premium until ${c.premiumUntil}'}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _requestingIntent ? null : _requestIntent,
              icon: _requestingIntent
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.play_circle_outline),
              label: const Text('Get ad claim token'),
            ),
            if (_intent != null) ...<Widget>[
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        _intent!.eligible
                            ? 'Claim token ready'
                            : 'Daily cap reached',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Ad unit: ${_intent!.adUnit} · valid ${_intent!.expiresIn}s · '
                        'minimum watch ${_intent!.minWatchSeconds}s',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'Pass this token to the AdMob rewarded ad as custom_data. '
                        'The credit is granted by the verified AdMob server callback.',
                      ),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: (!c.canRedeem || _redeeming) ? null : _redeem,
              icon: _redeeming
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.card_giftcard),
              label: Text(c.canRedeem ? 'Redeem 8 credits for 7 days' : 'Need more credits'),
            ),
          ],
        ),
      ),
    );
  }
}
