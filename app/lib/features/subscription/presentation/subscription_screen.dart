import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/widgets/async_status.dart';
import '../../auth/application/auth_controller.dart';
import '../data/billing_repository.dart';
import '../domain/subscription_models.dart';

/// Subscription screen: live status from GET /v1/subscription, Stripe
/// Checkout / Billing Portal links created by the server.
///
/// The client never reports payment state. Premium changes only through the
/// Stripe webhook on the server, then a token refresh picks up the new claim.
class SubscriptionScreen extends ConsumerStatefulWidget {
  const SubscriptionScreen({super.key});

  @override
  ConsumerState<SubscriptionScreen> createState() => _SubscriptionScreenState();
}

class _SubscriptionScreenState extends ConsumerState<SubscriptionScreen> {
  String? _busy;

  Future<void> _open(Uri uri) async {
    if (!uri.hasScheme) {
      _showMessage('The server did not return a billing link.');
      return;
    }
    final bool opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!opened) _showMessage('Could not open the billing page.');
  }

  Future<void> _checkout(String plan) async {
    setState(() => _busy = plan);
    try {
      final Uri uri = await ref
          .read(billingRepositoryProvider)
          .createCheckoutSession(plan);
      await _open(uri);
    } on ApiException catch (e) {
      _showMessage(e.message);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _portal() async {
    setState(() => _busy = 'portal');
    try {
      final Uri uri = await ref
          .read(billingRepositoryProvider)
          .createPortalSession();
      await _open(uri);
    } on ApiException catch (e) {
      _showMessage(e.message);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _refreshStatus() async {
    ref.invalidate(subscriptionStatusProvider);
    await ref.read(authControllerProvider.notifier).refreshSessionClaims();
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final AsyncValue<SubscriptionStatus> status = ref.watch(
      subscriptionStatusProvider,
    );

    return Scaffold(
      appBar: AppBar(
        title: const Text('Subscription'),
        actions: <Widget>[
          IconButton(
            tooltip: 'Refresh status',
            icon: const Icon(Icons.refresh),
            onPressed: _refreshStatus,
          ),
        ],
      ),
      body: status.when(
        loading: () => const LoadingView(),
        error: (Object e, StackTrace _) => ErrorRetryView(
          message: describeError(e),
          onRetry: () => ref.invalidate(subscriptionStatusProvider),
        ),
        data: (SubscriptionStatus s) => ListView(
          padding: const EdgeInsets.all(16),
          children: <Widget>[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      s.premium.active ? 'Premium active' : 'Free hunter',
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      s.premium.active
                          ? 'Access until ${s.premium.until ?? '-'}'
                                '${s.premium.source == null ? '' : ' · source: ${s.premium.source}'}'
                          : 'Subscribe or redeem ad credits to unlock premium.',
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            if (s.subscription != null) ...<Widget>[
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        'Stripe subscription',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 8),
                      Text('Status: ${s.subscription!.status}'),
                      if (s.subscription!.planInterval != null)
                        Text('Billing: ${s.subscription!.planInterval}'),
                      if (s.subscription!.currentPeriodEnd != null)
                        Text(
                          'Current period ends: ${s.subscription!.currentPeriodEnd}',
                        ),
                      Text(
                        'Cancel at period end: ${s.subscription!.cancelAtPeriodEnd ? 'yes' : 'no'}',
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
            ],
            Text('Get premium', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            FilledButton(
              onPressed: _busy == null ? () => _checkout('month') : null,
              child: Text(_busy == 'month' ? 'Opening checkout...' : 'Monthly plan'),
            ),
            const SizedBox(height: 8),
            FilledButton(
              onPressed: _busy == null ? () => _checkout('year') : null,
              child: Text(_busy == 'year' ? 'Opening checkout...' : 'Yearly plan'),
            ),
            const SizedBox(height: 16),
            OutlinedButton(
              onPressed: _busy == null ? _portal : null,
              child: Text(
                _busy == 'portal' ? 'Opening portal...' : 'Manage billing',
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'Ad credits: ${s.credits.credits} · Premium from credits: '
              '${s.credits.premiumUntil ?? 'none'}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            const Text(
              'After payment, Stripe confirms the subscription through a signed '
              'webhook. Tap refresh a few seconds later to load the new status.',
              style: TextStyle(fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}
