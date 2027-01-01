import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/config/feature_flags.dart';
import '../../../core/router/routes.dart';
import '../../../core/sync/sync_service.dart';
import '../../../core/widgets/async_status.dart';
import '../../player/application/player_providers.dart';
import '../../player/domain/player_card.dart';

/// Home dashboard: rank, level progress, stats, streak and entry points to
/// the AI plan screen. The rewarded ads and subscription tiles are shown only
/// when FeatureFlags.monetizationEnabled is true.
class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  Future<void> _refresh(WidgetRef ref) async {
    ref.invalidate(playerCardProvider);
    await ref.read(syncControllerProvider.notifier).flush();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AsyncValue<PlayerCard> card = ref.watch(playerCardProvider);
    final SyncState sync = ref.watch(syncControllerProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Ascend'),
        actions: <Widget>[
          IconButton(
            tooltip: 'Sync now',
            icon: const Icon(Icons.sync),
            onPressed: sync.syncing
                ? null
                : () => ref.read(syncControllerProvider.notifier).flush(),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => _refresh(ref),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(16),
          children: <Widget>[
            if (sync.pendingCount > 0)
              _PendingBanner(pending: sync.pendingCount, syncing: sync.syncing),
            ...card.when(
              loading: () => const <Widget>[LoadingView()],
              error: (Object e, StackTrace _) => <Widget>[
                ErrorRetryView(
                  message: describeError(e),
                  onRetry: () => ref.invalidate(playerCardProvider),
                ),
              ],
              data: (PlayerCard card) => <Widget>[
                _RankCard(card: card),
                const SizedBox(height: 16),
                _StatsCard(stats: card.stats),
                const SizedBox(height: 16),
                const _QuickActions(),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _PendingBanner extends StatelessWidget {
  const _PendingBanner({required this.pending, required this.syncing});

  final int pending;
  final bool syncing;

  @override
  Widget build(BuildContext context) {
    return Card(
      color: const Color(0xFF1E3A8A),
      child: ListTile(
        leading: syncing
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.cloud_upload_outlined),
        title: Text(
          syncing
              ? 'Syncing $pending session${pending == 1 ? '' : 's'}...'
              : '$pending session${pending == 1 ? '' : 's'} waiting to sync',
        ),
      ),
    );
  }
}

class _RankCard extends StatelessWidget {
  const _RankCard({required this.card});

  final PlayerCard card;

  @override
  Widget build(BuildContext context) {
    final PlayerProfile user = card.user;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                CircleAvatar(
                  radius: 24,
                  child: Text(
                    user.rank,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        user.displayName,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      Text(
                        '${user.rank}-Rank Hunter · Level ${user.level}',
                      ),
                    ],
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: <Widget>[
                    Text('${card.streak.currentDays}',
                        style: Theme.of(context).textTheme.titleLarge),
                    const Text('day streak'),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 16),
            ProgressRow(
              label: 'Level ${user.level}',
              valueLabel: user.isMaxLevel
                  ? 'MAX'
                  : '${user.xpIntoLevel} / ${user.xpForNextLevel} XP',
              progress: user.progress,
            ),
            Text(
              '${user.totalXp} total XP',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

class _StatsCard extends StatelessWidget {
  const _StatsCard({required this.stats});

  final List<StatInfo> stats;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('Stats', style: Theme.of(context).textTheme.titleMedium),
            for (final StatInfo s in stats)
              ProgressRow(
                label:
                    '${s.stat[0].toUpperCase()}${s.stat.substring(1)} · Lv ${s.level} (${s.rank})',
                valueLabel: s.xpForNextLevel == null
                    ? 'MAX'
                    : '${s.xpIntoLevel}/${s.xpForNextLevel}',
                progress: s.progress,
              ),
          ],
        ),
      ),
    );
  }
}

class _QuickActions extends StatelessWidget {
  const _QuickActions();

  @override
  Widget build(BuildContext context) {
    return Column(
      children: <Widget>[
        Card(
          child: ListTile(
            leading: const Icon(Icons.auto_awesome_outlined),
            title: const Text('AI plan generator'),
            subtitle: const Text('Build a training plan around your goals'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push(Routes.plan),
          ),
        ),
        // Monetization off (testing phase): these two tiles are hidden.
        if (FeatureFlags.monetizationEnabled) ...<Widget>[
          Card(
            child: ListTile(
              leading: const Icon(Icons.play_circle_outline),
              title: const Text('Rewarded ads'),
              subtitle: const Text('Earn credits toward premium days'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.push(Routes.ads),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.workspace_premium_outlined),
              title: const Text('Subscription'),
              subtitle: const Text('Premium plans and billing'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.push(Routes.subscription),
            ),
          ),
        ],
      ],
    );
  }
}
