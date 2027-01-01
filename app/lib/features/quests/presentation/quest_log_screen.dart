import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/providers.dart';
import '../../../core/widgets/async_status.dart';
import '../application/quest_providers.dart';
import '../domain/quest.dart';

/// Quest log: today's assigned quests with a complete action.
class QuestLogScreen extends ConsumerStatefulWidget {
  const QuestLogScreen({super.key});

  @override
  ConsumerState<QuestLogScreen> createState() => _QuestLogScreenState();
}

class _QuestLogScreenState extends ConsumerState<QuestLogScreen> {
  final Set<String> _busy = <String>{};

  Future<void> _complete(QuestItem quest) async {
    if (_busy.contains(quest.userQuestId)) return;
    setState(() => _busy.add(quest.userQuestId));
    try {
      final Map<String, dynamic> res = await ref
          .read(questRepositoryProvider)
          .complete(quest.userQuestId);
      final dynamic award = res['award'];
      final int xp = award is Map
          ? ((award['xp_awarded'] as num?)?.toInt() ?? 0)
          : 0;
      ref.read(syncRevisionProvider.notifier).state++;
      ref.invalidate(todayQuestsProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Quest complete: +$xp XP')),
        );
      }
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
        ref.invalidate(todayQuestsProvider);
      }
    } finally {
      if (mounted) setState(() => _busy.remove(quest.userQuestId));
    }
  }

  @override
  Widget build(BuildContext context) {
    final AsyncValue<DailyQuests> quests = ref.watch(todayQuestsProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Quest log'),
        actions: <Widget>[
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: () => ref.invalidate(todayQuestsProvider),
          ),
        ],
      ),
      body: quests.when(
        loading: () => const LoadingView(),
        error: (Object e, StackTrace _) => ErrorRetryView(
          message: describeError(e),
          onRetry: () => ref.invalidate(todayQuestsProvider),
        ),
        data: (DailyQuests data) {
          if (data.quests.isEmpty) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text('No quests assigned for today.'),
              ),
            );
          }
          return RefreshIndicator(
            onRefresh: () async => ref.refresh(todayQuestsProvider.future),
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(16),
              children: <Widget>[
                Text(
                  'Quests for ${data.date}',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                for (final QuestItem q in data.quests)
                  Card(
                    child: ListTile(
                      leading: Icon(
                        q.isCompleted
                            ? Icons.check_circle
                            : Icons.radio_button_unchecked,
                      ),
                      title: Text(q.title),
                      subtitle: Text(
                        <String>[
                          if (q.description != null && q.description!.isNotEmpty)
                            q.description!,
                          '+${q.xpReward} XP'
                              '${q.disciplineXp > 0 ? ' · +${q.disciplineXp} Discipline XP' : ''}',
                          if (q.isCompleted) 'Completed',
                        ].join('\n'),
                      ),
                      isThreeLine: true,
                      trailing: q.isCompleted
                          ? null
                          : FilledButton(
                              onPressed: _busy.contains(q.userQuestId)
                                  ? null
                                  : () => _complete(q),
                              child: _busy.contains(q.userQuestId)
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Text('Complete'),
                            ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}
