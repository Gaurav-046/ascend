import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../domain/quest.dart';

class QuestRepository {
  QuestRepository(this._api);

  final ApiClient _api;

  Future<DailyQuests> fetchToday() async {
    return DailyQuests.fromJson(await _api.getJson('/v1/quests/today'));
  }

  Future<Map<String, dynamic>> complete(String userQuestId) {
    return _api.postJson('/v1/quests/$userQuestId/complete');
  }
}

final Provider<QuestRepository> questRepositoryProvider =
    Provider<QuestRepository>((Ref ref) {
      return QuestRepository(ref.watch(apiClientProvider));
    });

/// Today's quests. Assigns missing daily quests on the server, then refetches
/// whenever a session is synced.
final todayQuestsProvider = FutureProvider.autoDispose<DailyQuests>((Ref ref) async {
  ref.watch(syncRevisionProvider);
  return ref.watch(questRepositoryProvider).fetchToday();
});
