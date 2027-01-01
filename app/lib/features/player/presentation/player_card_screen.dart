import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/config/feature_flags.dart';
import '../../../core/router/routes.dart';
import '../../../core/widgets/async_status.dart';
import '../application/player_providers.dart';
import '../domain/player_card.dart';

/// Player card / profile: rank, level progress, four stats, streak.
/// The premium tile (credits, plans) is shown only when
/// FeatureFlags.monetizationEnabled is true.
class PlayerCardScreen extends ConsumerWidget {
  const PlayerCardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AsyncValue<PlayerCard> card = ref.watch(playerCardProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Player card'),
        actions: <Widget>[
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: () => ref.invalidate(playerCardProvider),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async => ref.refresh(playerCardProvider.future),
        child: card.when(
          loading: () => const ListView(children: <Widget>[LoadingView()]),
          error: (Object e, StackTrace _) => ListView(
            children: <Widget>[
              ErrorRetryView(
                message: describeError(e),
                onRetry: () => ref.invalidate(playerCardProvider),
              ),
            ],
          ),
          data: (PlayerCard card) => ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(16),
            children: <Widget>[
              _ProfileCard(card: card),
              const SizedBox(height: 16),
              _StatsBreakdown(stats: card.stats),
              const SizedBox(height: 16),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.local_fire_department_outlined),
                  title: Text('${card.streak.currentDays}-day streak'),
                  subtitle: Text(
                    'Longest streak: ${card.streak.longestDays} days'
                    '${card.streak.lastActiveDate == null ? '' : ' · Last active ${card.streak.lastActiveDate}'}',
                  ),
                ),
              ),
              // Monetization off (testing phase): the premium tile is hidden.
              if (FeatureFlags.monetizationEnabled) ...<Widget>[
                const SizedBox(height: 16),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          'Premium',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          card.premium.active
                              ? 'Active until ${card.premium.until ?? '-'}'
                                    '${card.premium.source == null ? '' : ' (${card.premium.source})'}'
                              : 'No active premium access',
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Ad credits: ${card.premium.credits} · '
                          'today ${card.premium.dailyAdCreditsUsed}/${card.premium.dailyAdCreditCap}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: <Widget>[
                            OutlinedButton(
                              onPressed: () => context.push(Routes.ads),
                              child: const Text('Earn credits'),
                            ),
                            const SizedBox(width: 12),
                            FilledButton(
                              onPressed: () => context.push(Routes.subscription),
                              child: const Text('Plans'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ProfileCard extends StatelessWidget {
  const _ProfileCard({required this.card});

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
                  radius: 30,
                  child: Text(
                    user.rank,
                    style: const TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        user.displayName,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      if (user.username != null) Text('@${user.username}'),
                      Text('${user.rank}-Rank · Level ${user.level}'),
                    ],
                  ),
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
              '${user.totalXp} total XP · timezone ${user.timezone}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

class _StatsBreakdown extends StatelessWidget {
  const _StatsBreakdown({required this.stats});

  final List<StatInfo> stats;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('Sub-stats', style: Theme.of(context).textTheme.titleMedium),
            for (final StatInfo s in stats) ...<Widget>[
              ProgressRow(
                label:
                    '${s.stat[0].toUpperCase()}${s.stat.substring(1)} · Lv ${s.level} (${s.rank})',
                valueLabel: s.xpForNextLevel == null
                    ? 'MAX'
                    : '${s.xpIntoLevel}/${s.xpForNextLevel} XP',
                progress: s.progress,
              ),
              Text(
                '${s.xp} XP in this stat',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
            ],
          ],
        ),
      ),
    );
  }
}
