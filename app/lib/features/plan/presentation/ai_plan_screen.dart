import 'dart:async';
import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/ascend_palette.dart';
import '../../../core/widgets/primary_button.dart';
import '../../../core/widgets/ridge_card.dart';
import '../../../core/widgets/stamp_chip.dart';
import '../../../core/widgets/stamp_tag.dart';
import '../../../core/widgets/topo_backdrop.dart';
import '../../onboarding/data/onboarding_store.dart';
import '../../onboarding/domain/onboarding_answers.dart';
import '../application/plan_controller.dart';
import '../domain/plan_models.dart';

/// Screen 3: AI plan generator, Trailhead look.
///
/// States: brief (inputs) -> loading (sketching) -> result (week of legs) or
/// error with retry. The brief is pre-filled from the onboarding route card.
///
/// The backend has no plan endpoint yet, so results come from
/// [DraftPlanRepository] and every result carries a DRAFT stamp. Swapping the
/// provider to an API repository turns this into the live generator.

const Map<String, String> _goalOptions = <String, String>{
  'strength': 'Get stronger',
  'endurance': 'Go longer',
  'agility': 'Move quicker',
  'consistency': 'Show up often',
  'mobility': 'Move without pain',
};

const Map<String, String> _equipmentOptions = <String, String>{
  'bodyweight': 'Bodyweight',
  'home': 'Home basics',
  'gym': 'Full gym',
  'outdoors': 'Outdoors',
};

const Map<String, String> _injuryLabels = <String, String>{
  'none': 'Nothing right now',
  'knees': 'Knees',
  'back': 'Lower back',
  'shoulders': 'Shoulders',
  'ankles': 'Ankles and feet',
  'heart': 'Heart or blood pressure',
  'other': 'Something else',
};

const List<int> _dayChoices = <int>[3, 4, 5];
const List<int> _minuteChoices = <int>[20, 30, 45, 60];

class AiPlanScreen extends ConsumerStatefulWidget {
  const AiPlanScreen({super.key});

  @override
  ConsumerState<AiPlanScreen> createState() => _AiPlanScreenState();
}

class _AiPlanScreenState extends ConsumerState<AiPlanScreen> {
  final Set<String> _goals = <String>{'consistency'};
  final Set<String> _equipment = <String>{'bodyweight'};
  int _days = 4;
  int _minutes = 30;

  // Read from the onboarding route card; not edited on this screen.
  String _experience = 'new';
  List<String> _injuries = const <String>['none'];

  bool _touched = false;

  @override
  void initState() {
    super.initState();
    Future<void>.microtask(_hydrateFromOnboarding);
  }

  Future<void> _hydrateFromOnboarding() async {
    final OnboardingAnswers? saved = await ref
        .read(onboardingStoreProvider)
        .read();
    if (!mounted || saved == null || _touched) return;

    final Set<String> goals = saved.goals
        .where(_goalOptions.containsKey)
        .take(3)
        .toSet();
    final Set<String> equipment = saved.equipment
        .where(_equipmentOptions.containsKey)
        .toSet();
    setState(() {
      if (goals.isNotEmpty) {
        _goals
          ..clear()
          ..addAll(goals);
      }
      if (equipment.isNotEmpty) {
        _equipment
          ..clear()
          ..addAll(equipment);
      }
      _experience = saved.experience;
      _injuries = saved.injuries.isEmpty ? const <String>['none'] : saved.injuries;
    });
  }

  void _toggleGoal(String value) {
    if (_goals.contains(value)) {
      if (_goals.length == 1) return; // at least one focus
      setState(() => _goals.remove(value));
      return;
    }
    if (_goals.length >= 3) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Pick up to three goals.')),
      );
      return;
    }
    setState(() => _goals.add(value));
  }

  void _toggleEquipment(String value) {
    if (_equipment.contains(value) && _equipment.length == 1) return;
    setState(() {
      if (!_equipment.remove(value)) _equipment.add(value);
    });
  }

  void _generate() {
    _touched = true;
    FocusScope.of(context).unfocus();
    final PlanRequest request = PlanRequest(
      goals: _goals.toList()..sort(),
      equipment: _equipment.toList()..sort(),
      experience: _experience,
      injuries: _injuries,
      daysPerWeek: _days,
      minutesPerSession: _minutes,
    );
    ref.read(planControllerProvider.notifier).generate(request);
  }

  @override
  Widget build(BuildContext context) {
    final PlanState planState = ref.watch(planControllerProvider);
    final Widget body = switch (planState.status) {
      PlanStatus.idle => _buildBrief(context),
      PlanStatus.loading => const _PlanLoadingView(),
      PlanStatus.ready => _buildResult(context, planState.plan!),
      PlanStatus.error => _buildError(context, planState),
    };

    return Scaffold(
      appBar: AppBar(
        title: const Text('AI plan generator'),
        actions: <Widget>[
          if (planState.status != PlanStatus.idle)
            IconButton(
              tooltip: 'Edit brief',
              icon: const Icon(Icons.tune),
              onPressed: () => ref.read(planControllerProvider.notifier).reset(),
            ),
        ],
      ),
      body: Stack(
        children: <Widget>[
          const Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: 230,
            child: IgnorePointer(child: TopoBackdrop(lineCount: 6)),
          ),
          body,
        ],
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Brief
  // -------------------------------------------------------------------------
  Widget _buildBrief(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 36),
      children: <Widget>[
        Text('AI PLAN · BRIEF', style: text.labelSmall),
        const SizedBox(height: 8),
        Text('Sketch your week.', style: text.headlineMedium),
        const SizedBox(height: 8),
        Text(
          'Tell the planner what matters. It arranges the legs; you bring '
          'the effort.',
          style: text.bodyMedium?.copyWith(color: AscendPalette.inkSoft),
        ),
        const SizedBox(height: 20),
        RidgeCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              _FieldLabel(text: '01 · Focus (1 to 3)'),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  for (final String goal in _goalOptions.keys)
                    StampChip(
                      label: _goalOptions[goal]!,
                      selected: _goals.contains(goal),
                      onTap: () => _toggleGoal(goal),
                    ),
                ],
              ),
              const SizedBox(height: 22),
              _FieldLabel(text: '02 · Legs per week'),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  for (final int days in _dayChoices)
                    StampChip(
                      label: '$days',
                      caption: 'days',
                      selected: _days == days,
                      onTap: () => setState(() => _days = days),
                    ),
                ],
              ),
              const SizedBox(height: 22),
              _FieldLabel(text: '03 · Minutes per leg'),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  for (final int minutes in _minuteChoices)
                    StampChip(
                      label: '$minutes',
                      caption: 'min',
                      selected: _minutes == minutes,
                      onTap: () => setState(() => _minutes = minutes),
                    ),
                ],
              ),
              const SizedBox(height: 22),
              _FieldLabel(text: '04 · Equipment'),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  for (final String gear in _equipmentOptions.keys)
                    StampChip(
                      label: _equipmentOptions[gear]!,
                      selected: _equipment.contains(gear),
                      onTap: () => _toggleEquipment(gear),
                    ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        RidgeCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  const Icon(
                    Icons.shield_outlined,
                    size: 18,
                    color: AscendPalette.ink,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'GUARDRAILS',
                    style: text.labelSmall?.copyWith(
                      color: AscendPalette.inkSoft,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  for (final String injury in _injuries)
                    StampTag(
                      label: _injuryLabels[injury] ?? injury,
                      color: injury == 'none'
                          ? AscendPalette.inkSoft
                          : AscendPalette.ember,
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                'Taken from your route card. Experience: '
                '${_experienceLabel(_experience)}.',
                style: text.bodySmall,
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        PrimaryButton(
          label: 'Build my week',
          icon: Icons.auto_awesome_outlined,
          onPressed: _generate,
        ),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // Result
  // -------------------------------------------------------------------------
  Widget _buildResult(BuildContext context, PlanDraft plan) {
    final TextTheme text = Theme.of(context).textTheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 36),
      children: <Widget>[
        Row(
          children: <Widget>[
            Text('YOUR WEEK', style: text.labelSmall),
            const SizedBox(width: 8),
            if (plan.isDraft)
              const StampTag(
                label: 'Draft',
                color: AscendPalette.ember,
              ),
          ],
        ),
        const SizedBox(height: 8),
        Text(plan.title, style: text.headlineMedium),
        const SizedBox(height: 6),
        Text(
          plan.summary,
          style: text.bodyMedium?.copyWith(color: AscendPalette.inkSoft),
        ),
        const SizedBox(height: 8),
        Row(
          children: <Widget>[
            const Icon(Icons.timer_outlined, size: 16, color: AscendPalette.inkSoft),
            const SizedBox(width: 6),
            Text(
              '${plan.days.length} legs · ${plan.totalMinutes} minutes this week',
              style: text.bodySmall,
            ),
          ],
        ),
        if (plan.guardrailNotes.isNotEmpty) ...<Widget>[
          const SizedBox(height: 14),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AscendPalette.hill,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AscendPalette.ink, width: 1.2),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    const Icon(Icons.shield_outlined, size: 16),
                    const SizedBox(width: 6),
                    Text(
                      'GUARDRAILS APPLIED',
                      style: text.labelSmall?.copyWith(
                        color: AscendPalette.inkSoft,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                for (final String note in plan.guardrailNotes)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text('– $note', style: text.bodySmall),
                  ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 18),
        for (final PlanDay day in plan.days) _DayCard(day: day),
        const SizedBox(height: 6),
        if (plan.isDraft)
          RidgeCard(
            padding: const EdgeInsets.all(14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const Icon(
                  Icons.info_outline,
                  size: 18,
                  color: AscendPalette.inkSoft,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Draft preview built on this device from your brief. The AI '
                    'planning service is not connected in this build; this '
                    'screen is ready for the plan endpoint.',
                    style: text.bodySmall,
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 16),
        OutlinedButton.icon(
          onPressed: () => ref.read(planControllerProvider.notifier).reset(),
          icon: const Icon(Icons.tune, size: 18),
          label: const Text('Adjust brief'),
        ),
      ],
    );
  }

  // -------------------------------------------------------------------------
  // Error
  // -------------------------------------------------------------------------
  Widget _buildError(BuildContext context, PlanState planState) {
    final TextTheme text = Theme.of(context).textTheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 36),
      children: <Widget>[
        Text('AI PLAN · ERROR', style: text.labelSmall),
        const SizedBox(height: 8),
        Text('The sketch did not come back.', style: text.headlineMedium),
        const SizedBox(height: 20),
        RidgeCard(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const Icon(
                Icons.cloud_off_outlined,
                size: 32,
                color: AscendPalette.summit,
              ),
              const SizedBox(height: 10),
              Text(
                planState.errorMessage ??
                    'The planner did not answer. Try again in a moment.',
                style: text.bodyMedium,
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        PrimaryButton(
          label: 'Try again',
          icon: Icons.refresh,
          onPressed: () {
            final PlanRequest? request = planState.request;
            if (request != null) {
              ref.read(planControllerProvider.notifier).generate(request);
            }
          },
        ),
        const SizedBox(height: 8),
        Center(
          child: TextButton(
            onPressed: () => ref.read(planControllerProvider.notifier).reset(),
            child: const Text('Adjust brief'),
          ),
        ),
      ],
    );
  }
}

String _experienceLabel(String value) {
  switch (value) {
    case 'new':
      return 'brand new';
    case 'returning':
      return 'coming back';
    case 'steady':
      return 'steady for a while';
    case 'veteran':
      return 'years in';
    default:
      return value;
  }
}

// ---------------------------------------------------------------------------
// Brief pieces
// ---------------------------------------------------------------------------
class _FieldLabel extends StatelessWidget {
  const _FieldLabel({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Text(
        text.toUpperCase(),
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: AscendPalette.inkSoft,
          letterSpacing: 1.4,
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Loading view (sketching)
// ---------------------------------------------------------------------------
class _PlanLoadingView extends StatefulWidget {
  const _PlanLoadingView();

  @override
  State<_PlanLoadingView> createState() => _PlanLoadingViewState();
}

class _PlanLoadingViewState extends State<_PlanLoadingView> {
  static const List<String> _steps = <String>[
    'Reading your route card',
    'Balancing the week',
    'Checking your guardrails',
    'Setting the legs',
  ];

  Timer? _timer;
  int _step = 0;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(milliseconds: 620), (_) {
      if (!mounted || _step >= _steps.length - 1) return;
      setState(() => _step++);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 36),
      children: <Widget>[
        Text('AI PLAN · SKETCHING', style: text.labelSmall),
        const SizedBox(height: 8),
        Text('Drawing your route.', style: text.headlineMedium),
        const SizedBox(height: 8),
        Text(
          'A few seconds while the planner reads your brief.',
          style: text.bodyMedium?.copyWith(color: AscendPalette.inkSoft),
        ),
        const SizedBox(height: 20),
        RidgeCard(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: const SizedBox(
                  height: 104,
                  width: double.infinity,
                  child: TopoBackdrop(
                    lineCount: 7,
                    color: AscendPalette.inkSoft,
                  ),
                ),
              ),
              const SizedBox(height: 18),
              for (int i = 0; i < _steps.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Row(
                    children: <Widget>[
                      SizedBox(
                        width: 22,
                        height: 22,
                        child: _stepIcon(i),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _steps[i],
                          style: text.bodyMedium?.copyWith(
                            fontWeight: i <= _step
                                ? FontWeight.w800
                                : FontWeight.w500,
                            color: i <= _step
                                ? AscendPalette.ink
                                : AscendPalette.inkSoft,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 6),
              const LinearProgressIndicator(minHeight: 6),
            ],
          ),
        ),
      ],
    );
  }

  Widget _stepIcon(int index) {
    if (index < _step) {
      return const Icon(
        Icons.check_circle,
        size: 22,
        color: AscendPalette.moss,
      );
    }
    if (index == _step) {
      return const Padding(
        padding: EdgeInsets.all(3),
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    return const Icon(
      Icons.radio_button_unchecked,
      size: 22,
      color: AscendPalette.line,
    );
  }
}

// ---------------------------------------------------------------------------
// Day card
// ---------------------------------------------------------------------------
class _DayCard extends StatelessWidget {
  const _DayCard({required this.day});

  final PlanDay day;

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    return RidgeCard(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 46,
                height: 46,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AscendPalette.ink,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      'LEG',
                      style: TextStyle(
                        color: AscendPalette.paper.withAlpha(190),
                        fontSize: 8.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.2,
                        height: 1.1,
                      ),
                    ),
                    Text(
                      '${day.legNumber}',
                      style: const TextStyle(
                        color: AscendPalette.paper,
                        fontSize: 17,
                        fontWeight: FontWeight.w900,
                        height: 1.1,
                        fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      day.title,
                      style: text.titleMedium?.copyWith(fontSize: 16),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${day.minutes} min · ${day.blocks.length} moves',
                      style: text.bodySmall,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              StampTag(label: day.stat, color: AscendPalette.slate),
            ],
          ),
          const SizedBox(height: 12),
          for (final String block in day.blocks)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const Text(
                    '—',
                    style: TextStyle(
                      color: AscendPalette.inkSoft,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      block,
                      style: text.bodyMedium?.copyWith(height: 1.3),
                    ),
                  ),
                ],
              ),
            ),
          if (day.restNote != null) ...<Widget>[
            const SizedBox(height: 6),
            Row(
              children: <Widget>[
                const Icon(
                  Icons.bedtime_outlined,
                  size: 15,
                  color: AscendPalette.inkSoft,
                ),
                const SizedBox(width: 6),
                Expanded(child: Text(day.restNote!, style: text.bodySmall)),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
