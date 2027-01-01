import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/ascend_palette.dart';
import '../../../core/widgets/primary_button.dart';
import '../../../core/widgets/ridge_card.dart';
import '../../../core/widgets/topo_backdrop.dart';
import '../../auth/application/auth_controller.dart';
import '../data/onboarding_store.dart';
import '../domain/onboarding_answers.dart';

/// Onboarding quiz, step 1 of the Ascend UI build.
///
/// Four steps: goals, equipment, experience, injuries.
/// Answers are saved on the device (`OnboardingStore`) and the existing
/// onboarding flag is set, so the router moves to sign-in (or home when a
/// session already exists).
class OnboardingQuizScreen extends ConsumerStatefulWidget {
  const OnboardingQuizScreen({super.key});

  @override
  ConsumerState<OnboardingQuizScreen> createState() =>
      _OnboardingQuizScreenState();
}

class _OnboardingQuizScreenState extends ConsumerState<OnboardingQuizScreen> {
  static const int _stepCount = 4;

  int _step = 0;
  final Set<String> _goals = <String>{};
  final Set<String> _equipment = <String>{};
  String? _experience;
  final Set<String> _injuries = <String>{};
  final TextEditingController _injuryNotes = TextEditingController();
  bool _saving = false;

  @override
  void dispose() {
    _injuryNotes.dispose();
    super.dispose();
  }

  bool get _canContinue {
    switch (_step) {
      case 0:
        return _goals.isNotEmpty;
      case 1:
        return _equipment.isNotEmpty;
      case 2:
        return _experience != null;
      default:
        return _injuries.isNotEmpty;
    }
  }

  void _toggleGoal(String value) {
    if (_goals.contains(value)) {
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
    setState(() {
      if (!_equipment.remove(value)) _equipment.add(value);
    });
  }

  void _toggleInjury(String value) {
    setState(() {
      if (value == 'none') {
        _injuries
          ..clear()
          ..add('none');
        return;
      }
      _injuries.remove('none');
      if (!_injuries.remove(value)) _injuries.add(value);
    });
  }

  void _next() {
    if (!_canContinue || _saving) return;
    if (_step < _stepCount - 1) {
      FocusScope.of(context).unfocus();
      setState(() => _step++);
      return;
    }
    _finish();
  }

  void _back() {
    if (_step == 0 || _saving) return;
    FocusScope.of(context).unfocus();
    setState(() => _step--);
  }

  Future<void> _finish() async {
    final String? experience = _experience;
    if (experience == null || _saving) return;
    setState(() => _saving = true);

    final String notes = _injuryNotes.text.trim();
    final OnboardingAnswers answers = OnboardingAnswers(
      goals: _goals.toList()..sort(),
      equipment: _equipment.toList()..sort(),
      experience: experience,
      injuries: _injuries.toList()..sort(),
      injuryNotes: notes.isEmpty ? null : notes,
      savedAt: DateTime.now().toUtc(),
    );

    try {
      await ref.read(onboardingStoreProvider).save(answers);
      // Router redirects when the flag flips (sign-in, or home if signed in).
      await ref.read(authControllerProvider.notifier).completeOnboarding();
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not save your answers. Please try again.'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: <Widget>[
          const Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: 300,
            child: IgnorePointer(child: TopoBackdrop()),
          ),
          SafeArea(
            child: Column(
              children: <Widget>[
                _buildHeader(context),
                Expanded(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 240),
                    switchInCurve: Curves.easeOut,
                    transitionBuilder: (Widget child, Animation<double> anim) {
                      return FadeTransition(
                        opacity: anim,
                        child: SlideTransition(
                          position: Tween<Offset>(
                            begin: const Offset(0.05, 0),
                            end: Offset.zero,
                          ).animate(anim),
                          child: child,
                        ),
                      );
                    },
                    child: SingleChildScrollView(
                      key: ValueKey<int>(_step),
                      padding: const EdgeInsets.fromLTRB(20, 26, 20, 24),
                      child: _stepBody(),
                    ),
                  ),
                ),
                _buildFooter(context),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
      child: Column(
        children: <Widget>[
          Row(
            children: <Widget>[
              const Icon(
                Icons.terrain_outlined,
                size: 22,
                color: AscendPalette.ink,
              ),
              const SizedBox(width: 8),
              Text(
                'ASCEND',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  letterSpacing: 3.5,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const Spacer(),
              Text(
                '${_step + 1} / $_stepCount',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                  color: AscendPalette.inkSoft,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: <Widget>[
              for (int i = 0; i < _stepCount; i++)
                Expanded(
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 220),
                    height: 6,
                    margin: EdgeInsets.only(
                      right: i == _stepCount - 1 ? 0 : 6,
                    ),
                    decoration: BoxDecoration(
                      color: i == _step
                          ? AscendPalette.summit
                          : (i < _step ? AscendPalette.ink : AscendPalette.line),
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildFooter(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
      child: Row(
        children: <Widget>[
          if (_step > 0) ...<Widget>[
            OutlinedButton.icon(
              onPressed: _saving ? null : _back,
              icon: const Icon(Icons.arrow_back, size: 18),
              label: const Text('Back'),
            ),
            const SizedBox(width: 12),
          ],
          Expanded(
            child: PrimaryButton(
              label: _step < _stepCount - 1 ? 'Continue' : 'Finish setup',
              icon: _step < _stepCount - 1
                  ? Icons.arrow_forward
                  : Icons.terrain_outlined,
              busy: _saving,
              onPressed: _canContinue ? _next : null,
            ),
          ),
        ],
      ),
    );
  }

  Widget _stepBody() {
    switch (_step) {
      case 0:
        return _StepLayout(
          kicker: '01 · Route',
          title: 'What are you climbing toward?',
          helper:
              'Pick up to three. Your answers shape your plan and how your '
              'stats grow.',
          children: <Widget>[
            for (final _Choice c in _goalChoices)
              _ChoiceTile(
                choice: c,
                selected: _goals.contains(c.value),
                onTap: () => _toggleGoal(c.value),
              ),
          ],
        );
      case 1:
        return _StepLayout(
          kicker: '02 · Gear',
          title: 'Where will you train?',
          helper:
              'Choose everything you can use. You can change this later.',
          children: <Widget>[
            for (final _Choice c in _equipmentChoices)
              _ChoiceTile(
                choice: c,
                selected: _equipment.contains(c.value),
                onTap: () => _toggleEquipment(c.value),
              ),
          ],
        );
      case 2:
        return _StepLayout(
          kicker: '03 · Experience',
          title: 'How much training have you done?',
          helper: 'Be honest. We start where you are, not where you wish you were.',
          children: <Widget>[
            for (final _Choice c in _experienceChoices)
              _ChoiceTile(
                choice: c,
                selected: _experience == c.value,
                onTap: () => setState(() => _experience = c.value),
              ),
          ],
        );
      default:
        return _StepLayout(
          kicker: '04 · Guardrails',
          title: 'Anything we should work around?',
          helper:
              'Pick every area that needs care. Your plan will skip moves that '
              'make it worse. This is not medical advice.',
          children: <Widget>[
            for (final _Choice c in _injuryChoices)
              _ChoiceTile(
                choice: c,
                selected: _injuries.contains(c.value),
                onTap: () => _toggleInjury(c.value),
              ),
            const SizedBox(height: 8),
            TextField(
              controller: _injuryNotes,
              maxLength: 200,
              maxLines: 2,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Anything else? (optional)',
                hintText: 'e.g. left knee hurts on deep squats',
              ),
            ),
          ],
        );
    }
  }
}

// ---------------------------------------------------------------------------
// Step layout
// ---------------------------------------------------------------------------
class _StepLayout extends StatelessWidget {
  const _StepLayout({
    required this.kicker,
    required this.title,
    required this.helper,
    required this.children,
  });

  final String kicker;
  final String title;
  final String helper;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(kicker.toUpperCase(), style: text.labelSmall),
        const SizedBox(height: 10),
        Text(title, style: text.headlineMedium),
        const SizedBox(height: 10),
        Text(
          helper,
          style: text.bodyMedium?.copyWith(color: AscendPalette.inkSoft),
        ),
        const SizedBox(height: 22),
        ...children,
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Option card
// ---------------------------------------------------------------------------
class _Choice {
  const _Choice(this.value, this.label, this.blurb, this.icon);

  final String value;
  final String label;
  final String blurb;
  final IconData icon;
}

class _ChoiceTile extends StatelessWidget {
  const _ChoiceTile({
    required this.choice,
    required this.selected,
    required this.onTap,
  });

  final _Choice choice;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final Color fg = selected ? AscendPalette.paper : AscendPalette.ink;
    final Color sub = selected
        ? AscendPalette.paper.withAlpha(205)
        : AscendPalette.inkSoft;

    return RidgeCard(
      margin: const EdgeInsets.only(bottom: 12),
      selected: selected,
      onTap: onTap,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      child: Row(
        children: <Widget>[
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: selected ? AscendPalette.summit : AscendPalette.hill,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: selected ? AscendPalette.ink : AscendPalette.line,
                width: 1.2,
              ),
            ),
            child: Icon(
              choice.icon,
              size: 22,
              color: selected ? AscendPalette.paper : AscendPalette.ink,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  choice.label,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 16,
                    color: fg,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  choice.blurb,
                  style: TextStyle(fontSize: 13, height: 1.25, color: sub),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Icon(
            selected ? Icons.check_circle : Icons.radio_button_unchecked,
            size: 24,
            color: selected ? AscendPalette.summitBright : AscendPalette.inkSoft,
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Quiz options
// ---------------------------------------------------------------------------
const List<_Choice> _goalChoices = <_Choice>[
  _Choice(
    'strength',
    'Get stronger',
    'Weights, push-ups, pull-ups',
    Icons.fitness_center,
  ),
  _Choice(
    'endurance',
    'Go longer',
    'Runs, rides, long circuits',
    Icons.directions_run,
  ),
  _Choice('agility', 'Move quicker', 'Speed, balance, footwork', Icons.bolt),
  _Choice(
    'consistency',
    'Show up often',
    'A routine you can keep',
    Icons.event_repeat,
  ),
  _Choice(
    'mobility',
    'Move without pain',
    'Mobility, stretching, recovery',
    Icons.self_improvement,
  ),
];

const List<_Choice> _equipmentChoices = <_Choice>[
  _Choice(
    'bodyweight',
    'Bodyweight only',
    'No equipment at all',
    Icons.accessibility_new,
  ),
  _Choice(
    'home',
    'Home basics',
    'Bands, dumbbells, a bench',
    Icons.home_outlined,
  ),
  _Choice(
    'gym',
    'Full gym',
    'Barbells, machines, cables',
    Icons.fitness_center,
  ),
  _Choice(
    'outdoors',
    'Outdoors and track',
    'Park, road, trail, pool',
    Icons.landscape_outlined,
  ),
];

const List<_Choice> _experienceChoices = <_Choice>[
  _Choice('new', 'Brand new', 'Little or no training yet', Icons.flag_outlined),
  _Choice(
    'returning',
    'Coming back',
    'Trained before, paused for a while',
    Icons.replay,
  ),
  _Choice(
    'steady',
    'Steady for a while',
    'Training most weeks for 6+ months',
    Icons.insights,
  ),
  _Choice(
    'veteran',
    'Years in',
    'Consistent training for years',
    Icons.emoji_events_outlined,
  ),
];

const List<_Choice> _injuryChoices = <_Choice>[
  _Choice(
    'none',
    'Nothing right now',
    'All clear',
    Icons.check_circle_outline,
  ),
  _Choice('knees', 'Knees', 'Pain or a past injury', Icons.directions_walk),
  _Choice('back', 'Lower back', 'Pain or a past injury', Icons.accessibility),
  _Choice(
    'shoulders',
    'Shoulders',
    'Pain or a past injury',
    Icons.fitness_center,
  ),
  _Choice('ankles', 'Ankles and feet', 'Sprains or pain', Icons.directions_run),
  _Choice(
    'heart',
    'Heart or blood pressure',
    'A condition to respect',
    Icons.favorite_border,
  ),
  _Choice('other', 'Something else', 'Tell us in the box below', Icons.more_horiz),
];
