/// Saved onboarding quiz answers.
///
/// Stored locally on the device (secure storage) until the backend has a
/// profile endpoint for these fields. Values are stable codes, not display
/// text, so the wording can change later.
class OnboardingAnswers {
  const OnboardingAnswers({
    required this.goals,
    required this.equipment,
    required this.experience,
    required this.injuries,
    this.injuryNotes,
    required this.savedAt,
  });

  /// Up to three of: strength, endurance, agility, consistency, mobility.
  final List<String> goals;

  /// One or more of: bodyweight, home, gym, outdoors.
  final List<String> equipment;

  /// One of: new, returning, steady, veteran.
  final String experience;

  /// One or more of: none, knees, back, shoulders, ankles, heart, other.
  final List<String> injuries;

  /// Optional free text, max 200 characters.
  final String? injuryNotes;

  final DateTime savedAt;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'version': 1,
      'goals': goals,
      'equipment': equipment,
      'experience': experience,
      'injuries': injuries,
      'injury_notes': injuryNotes,
      'saved_at': savedAt.toUtc().toIso8601String(),
    };
  }

  static OnboardingAnswers? fromJson(Map<String, dynamic> json) {
    List<String> strings(dynamic value) {
      if (value is! List) return <String>[];
      return value.whereType<String>().toList(growable: false);
    }

    final String? experience = json['experience'] as String?;
    final DateTime? savedAt = DateTime.tryParse(
      json['saved_at'] as String? ?? '',
    );
    if (experience == null) return null;
    return OnboardingAnswers(
      goals: strings(json['goals']),
      equipment: strings(json['equipment']),
      experience: experience,
      injuries: strings(json['injuries']),
      injuryNotes: json['injury_notes'] as String?,
      savedAt: savedAt ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    );
  }
}
