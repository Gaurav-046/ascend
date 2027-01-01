/// Inputs for the AI plan generator (values come from the onboarding quiz
/// plus the brief shown on the screen).
class PlanRequest {
  const PlanRequest({
    required this.goals,
    required this.equipment,
    required this.experience,
    required this.injuries,
    required this.daysPerWeek,
    required this.minutesPerSession,
  });

  final List<String> goals;
  final List<String> equipment;
  final String experience;
  final List<String> injuries;
  final int daysPerWeek;
  final int minutesPerSession;
}

/// One training leg of the week.
class PlanDay {
  const PlanDay({
    required this.legNumber,
    required this.title,
    required this.stat,
    required this.minutes,
    required this.blocks,
    this.restNote,
  });

  final int legNumber;
  final String title;

  /// Primary stat name shown on the stamp: Strength, Endurance, Agility...
  final String stat;
  final int minutes;
  final List<String> blocks;
  final String? restNote;
}

/// A generated plan. [isDraft] is true for the on-device preview that is
/// composed locally while the server has no plan endpoint.
class PlanDraft {
  const PlanDraft({
    required this.title,
    required this.summary,
    required this.days,
    required this.guardrailNotes,
    required this.generatedAt,
    required this.isDraft,
  });

  final String title;
  final String summary;
  final List<PlanDay> days;
  final List<String> guardrailNotes;
  final DateTime generatedAt;
  final bool isDraft;

  int get totalMinutes =>
      days.fold<int>(0, (int sum, PlanDay day) => sum + day.minutes);
}
