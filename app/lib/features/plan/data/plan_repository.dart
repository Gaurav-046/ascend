import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/plan_models.dart';

/// Plan generation seam. When the backend gets a plan endpoint, add an
/// `ApiPlanRepository` that calls it and swap the provider override in
/// `planRepositoryProvider`.
abstract class PlanRepository {
  Future<PlanDraft> generate(PlanRequest request);
}

/// On-device draft composer. The Stage 3 backend has no plan endpoint, so this
/// builds a deterministic starter week from the brief so the loading, result
/// and error states are real and testable. The UI always marks its output as
/// a draft preview.
class DraftPlanRepository implements PlanRepository {
  const DraftPlanRepository({
    this.simulatedDelay = const Duration(milliseconds: 1500),
  });

  /// Placeholder latency so the loading state is visible. The real repository
  /// will have network latency instead.
  final Duration simulatedDelay;

  @override
  Future<PlanDraft> generate(PlanRequest request) async {
    await Future<void>.delayed(simulatedDelay);
    return PlanComposer.compose(request);
  }
}

final Provider<PlanRepository> planRepositoryProvider = Provider<PlanRepository>(
  (Ref ref) => const DraftPlanRepository(),
);

// ---------------------------------------------------------------------------
// Draft composer (pure, deterministic)
// ---------------------------------------------------------------------------
class _LegTemplate {
  const _LegTemplate(this.title, this.stat, this.blocks);

  final String title;
  final String stat;
  final List<String> blocks;
}

abstract final class PlanComposer {
  static const Map<String, String> _goalShort = <String, String>{
    'strength': 'Stronger',
    'endurance': 'Engine',
    'agility': 'Quick feet',
    'consistency': 'Habit',
    'mobility': 'Mobility',
  };

  static const Map<String, String> _guardrailNotes = <String, String>{
    'knees': 'Knee-friendly swaps applied to squats and footwork.',
    'back': 'Back-safe swaps applied to rows.',
    'shoulders': 'Shoulder-friendly swaps applied to pressing.',
    'ankles': 'Low-impact swaps applied to footwork and balance.',
    'heart': 'Keep every session easy, and check with your doctor before you start.',
    'other': 'Skip or swap any move that hurts.',
  };

  static const _LegTemplate _habitLeg = _LegTemplate(
    'Habit loop',
    'Discipline',
    <String>[
      'Ten-minute walk before breakfast',
      'One set of ten squats every hour',
      'Stretch for five minutes at night',
    ],
  );

  static PlanDraft compose(PlanRequest request) {
    final Set<String> injuries = request.injuries.toSet();
    final List<String> goals = request.goals.isEmpty
        ? const <String>['consistency']
        : request.goals;

    // One "lane" of alternating templates per goal, then round-robin so the
    // week mixes goals instead of stacking them.
    final List<List<_LegTemplate>> lanes = <List<_LegTemplate>>[];
    for (final String goal in goals) {
      final List<_LegTemplate> lane = _templatesFor(goal, request.equipment);
      if (lane.isNotEmpty) lanes.add(lane);
    }
    if (lanes.isEmpty) lanes.add(const <_LegTemplate>[_habitLeg]);

    final int blockLimit = switch (request.experience) {
      'new' => 2,
      'veteran' => 9,
      _ => 3,
    };

    final List<PlanDay> days = <PlanDay>[];
    for (int i = 0; i < request.daysPerWeek; i++) {
      final List<_LegTemplate> lane = lanes[i % lanes.length];
      final _LegTemplate template = lane[(i ~/ lanes.length) % lane.length];

      final List<String> blocks = template.blocks
          .take(blockLimit)
          .map((String b) => _adaptBlock(b, injuries))
          .toList(growable: true);
      if (request.experience == 'veteran') {
        blocks.add('Finisher · 1 min easy pace');
      }

      days.add(
        PlanDay(
          legNumber: i + 1,
          title: template.title,
          stat: template.stat,
          minutes: request.minutesPerSession,
          blocks: blocks,
          restNote: (i + 1) % 2 == 0 && i < request.daysPerWeek - 1
              ? 'Book an easy day after this leg.'
              : null,
        ),
      );
    }

    final List<String> guardrails = <String>[
      for (final String injury in injuries)
        if (injury != 'none' && _guardrailNotes.containsKey(injury))
          _guardrailNotes[injury]!,
    ];

    final String names = goals
        .map((String g) => _goalShort[g] ?? g)
        .take(2)
        .join(' + ');

    return PlanDraft(
      title: '$names week',
      summary:
          '${request.daysPerWeek} legs, ${request.minutesPerSession} minutes '
          'each. Shaped by your route card.',
      days: days,
      guardrailNotes: guardrails,
      generatedAt: DateTime.now().toUtc(),
      isDraft: true,
    );
  }

  static List<_LegTemplate> _templatesFor(String goal, List<String> equipment) {
    final bool gym = equipment.contains('gym');
    final bool home = equipment.contains('home') || gym;

    switch (goal) {
      case 'strength':
        return <_LegTemplate>[
          gym
              ? const _LegTemplate('Strength ladder', 'Strength', <String>[
                  'Goblet squats · 4 × 8',
                  'Bench press · 4 × 6',
                  'Row · 3 × 10',
                ])
              : _LegTemplate('Strength ladder', 'Strength', <String>[
                  home
                      ? 'Dumbbell rows · 3 × 10 each'
                      : 'Backpack rows · 3 × 10',
                  'Push-ups · 3 × 8',
                  'Split squats · 3 × 8 each',
                  'Plank · 3 × 30 s',
                ]),
          gym
              ? const _LegTemplate('Posterior chain', 'Strength', <String>[
                  'Romanian deadlift · 3 × 8',
                  'Lat pulldown · 3 × 10',
                  'Farmer carry · 3 × 30 m',
                ])
              : const _LegTemplate('Lower half', 'Strength', <String>[
                  'Glute bridges · 3 × 12',
                  'Step-ups · 3 × 8 each',
                  'Wall sit · 3 × 30 s',
                ]),
        ];
      case 'endurance':
        return const <_LegTemplate>[
          _LegTemplate('Engine builder', 'Endurance', <String>[
            'Easy run or brisk walk · 15 min',
            '4 × 2 min steady pick-ups',
            'Cool-down walk · 5 min',
          ]),
          _LegTemplate('Long steady', 'Endurance', <String>[
            'Steady run, ride or row · 25 min',
            'Nasal-breathing finish · 3 min',
          ]),
        ];
      case 'agility':
        return const <_LegTemplate>[
          _LegTemplate('Quick feet', 'Agility', <String>[
            'Warm-up marching · 3 min',
            'Ladder or cone footwork · 6 min',
            'Single-leg balance · 3 × 30 s each',
          ]),
          _LegTemplate('Turnover', 'Agility', <String>[
            'Sprint drills · 6 × 20 m',
            'Pogo hops · 3 × 10',
            'Walk-back reset · 2 min',
          ]),
        ];
      case 'mobility':
        return const <_LegTemplate>[
          _LegTemplate('Range and reset', 'Agility', <String>[
            'Hip openers · 6 min',
            'Thoracic twists · 4 min',
            'Easy breathing · 3 min',
          ]),
          _LegTemplate('Unwind', 'Discipline', <String>[
            'Calf and ankle rocks · 3 min',
            'Hamstring floss · 5 min',
            'Shoulder circles · 3 min',
          ]),
        ];
      case 'consistency':
      default:
        return const <_LegTemplate>[
          _LegTemplate('Habit loop', 'Discipline', <String>[
            'Ten-minute walk before breakfast',
            'One set of ten squats every hour',
            'Stretch for five minutes at night',
          ]),
          _LegTemplate('Easy win', 'Discipline', <String>[
            'Pick your next session time and set a reminder',
            'Walk one extra stop on the way home',
            'Lights out on time tonight',
          ]),
        ];
    }
  }

  /// Simple, conservative exercise swaps for the guardrails from onboarding.
  static String _adaptBlock(String block, Set<String> injuries) {
    String out = block;
    if (injuries.contains('knees')) {
      out = out
          .replaceAll('Split squats', 'High-box step-ups')
          .replaceAll('Goblet squats', 'Box squats to a chair')
          .replaceAll('skips', 'marching steps')
          .replaceAll('Ladder or cone footwork', 'Side steps');
    }
    if (injuries.contains('back')) {
      out = out.replaceAll('Dumbbell rows', 'Chest-supported rows');
      out = out.replaceAll('Row ·', 'Chest-supported row ·');
    }
    if (injuries.contains('shoulders')) {
      out = out.replaceAll('Push-ups', 'Wall push-ups');
      out = out.replaceAll('Bench press', 'Light floor press');
    }
    if (injuries.contains('ankles')) {
      out = out
          .replaceAll('skips', 'quick rocks')
          .replaceAll('Single-leg balance', 'Two-leg balance')
          .replaceAll('Pogo hops', 'Step touches');
    }
    return out;
  }
}
