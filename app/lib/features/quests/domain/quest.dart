import '../../../core/utils/json_utils.dart';

/// GET /v1/quests/today response.
class DailyQuests {
  const DailyQuests({required this.date, required this.quests});

  final String date;
  final List<QuestItem> quests;

  factory DailyQuests.fromJson(Map<String, dynamic> json) {
    return DailyQuests(
      date: asStringOr(json['date']),
      quests: asListOrEmpty(json['quests'])
          .whereType<Map<dynamic, dynamic>>()
          .map(
            (Map<dynamic, dynamic> m) =>
                QuestItem.fromJson(m.cast<String, dynamic>()),
          )
          .toList(growable: false),
    );
  }
}

class QuestItem {
  const QuestItem({
    required this.userQuestId,
    required this.questId,
    this.code,
    required this.title,
    this.description,
    required this.scope,
    required this.xpReward,
    required this.disciplineXp,
    required this.status,
    this.completedAt,
  });

  final String userQuestId;
  final String questId;
  final String? code;
  final String title;
  final String? description;
  final String scope;
  final int xpReward;
  final int disciplineXp;
  final String status;
  final DateTime? completedAt;

  bool get isCompleted => status == 'completed';

  factory QuestItem.fromJson(Map<String, dynamic> json) {
    return QuestItem(
      userQuestId: asStringOr(json['user_quest_id']),
      questId: asStringOr(json['quest_id']),
      code: asStringOrNull(json['code']),
      title: asStringOr(json['title'], 'Quest'),
      description: asStringOrNull(json['description']),
      scope: asStringOr(json['scope'], 'daily'),
      xpReward: asIntOr(json['xp_reward']),
      disciplineXp: asIntOr(json['discipline_xp']),
      status: asStringOr(json['status'], 'assigned'),
      completedAt: asDateOrNull(json['completed_at']),
    );
  }
}
