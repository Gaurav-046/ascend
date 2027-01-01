import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/sync/sync_service.dart';
import '../../../core/theme/ascend_palette.dart';
import '../../../core/utils/json_utils.dart';
import '../../../core/widgets/primary_button.dart';
import '../../../core/widgets/ridge_card.dart';
import '../../../core/widgets/stamp_chip.dart';
import '../../../core/widgets/stamp_tag.dart';
import '../../../core/widgets/topo_backdrop.dart';
import '../domain/session_draft.dart';

/// Screen 2: workout logging, manual entry + offline queue.
///
/// Trailhead look ("log sheet"): activity stamps, a ruler slider for minutes,
/// effort stamps with their XP factor, and a live XP estimate. The draft is
/// written to the durable queue first, then sent. No signal: it waits in the
/// queue list below with a WAITING stamp and syncs on reconnect.

const Map<String, String> _activityLabels = <String, String>{
  'strength': 'Strength',
  'endurance': 'Endurance',
  'agility': 'Agility',
  'circuit': 'Circuit',
  'hiit': 'HIIT',
  'sprint': 'Sprint',
  'mobility': 'Mobility',
};

const Map<String, IconData> _activityIcons = <String, IconData>{
  'strength': Icons.fitness_center,
  'endurance': Icons.directions_run,
  'agility': Icons.bolt,
  'circuit': Icons.loop,
  'hiit': Icons.local_fire_department_outlined,
  'sprint': Icons.speed,
  'mobility': Icons.self_improvement,
};

/// Effort names shown in the UI. The API values stay light/moderate/hard/max.
const Map<String, String> _intensityLabels = <String, String>{
  'light': 'Easy',
  'moderate': 'Steady',
  'hard': 'Hard',
  'max': 'All out',
};

const Map<String, String> _intensityFactors = <String, String>{
  'light': '×0.8',
  'moderate': '×1.0',
  'hard': '×1.3',
  'max': '×1.6',
};

const Map<String, double> _intensityValues = <String, double>{
  'light': 0.8,
  'moderate': 1.0,
  'hard': 1.3,
  'max': 1.6,
};

/// Which stats a custom session feeds (Stage 1 weights, names only for the
/// preview; the server applies the exact split).
const Map<String, List<String>> _activityStats = <String, List<String>>{
  'strength': <String>['Strength'],
  'endurance': <String>['Endurance'],
  'agility': <String>['Agility'],
  'circuit': <String>['Strength', 'Endurance'],
  'hiit': <String>['Endurance', 'Agility'],
  'sprint': <String>['Agility', 'Endurance'],
  'mobility': <String>['Agility', 'Discipline'],
};

/// Share of hybrid XP that goes to the first stat listed above.
const Map<String, double> _firstStatShare = <String, double>{
  'circuit': 0.6,
  'hiit': 0.5,
  'sprint': 0.6,
  'mobility': 0.6,
};

const List<int> _presetMinutes = <int>[15, 30, 45, 60, 90];
const List<String> _months = <String>[
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

class LogWorkoutScreen extends ConsumerStatefulWidget {
  const LogWorkoutScreen({super.key});

  @override
  ConsumerState<LogWorkoutScreen> createState() => _LogWorkoutScreenState();
}

class _LogWorkoutScreenState extends ConsumerState<LogWorkoutScreen> {
  String _activityType = 'strength';
  int _durationMinutes = 30;
  String _intensity = 'moderate';
  final TextEditingController _notes = TextEditingController();
  bool _submitting = false;
  SubmitOutcome? _lastOutcome;

  @override
  void dispose() {
    _notes.dispose();
    super.dispose();
  }

  /// Local preview of the Stage 1 formula for a custom (rank E, R = 1.0)
  /// session: 5 × minutes × I → length rule. The repeat penalty and daily
  /// caps depend on server state and are applied there.
  int _estimateXp() {
    if (_durationMinutes < 10) return 0;
    double xp = 5 * _durationMinutes * (_intensityValues[_intensity] ?? 1.0);
    if (_durationMinutes < 15) xp *= 0.75;
    return xp.round();
  }

  int _estimateStatXp(int totalXp) {
    // Custom sessions are split on the server; this is a display-only value
    // using the Stage 1 first-stat share for hybrid activity types.
    if (totalXp == 0) return 0;
    final List<String> stats = _activityStats[_activityType] ?? const <String>[];
    if (stats.length <= 1) return totalXp;
    final double share = _firstStatShare[_activityType] ?? 0.6;
    return (totalXp * share).round();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    FocusScope.of(context).unfocus();
    setState(() => _submitting = true);

    final SessionDraft draft = SessionDraft(
      clientSessionId: SessionDraft.newId(),
      activityKey: SessionDraft.customActivityKey(
        activityType: _activityType,
        durationMinutes: _durationMinutes,
        intensity: _intensity,
      ),
      activityType: _activityType,
      durationMinutes: _durationMinutes,
      intensity: _intensity,
      performedAtUtc: DateTime.now().toUtc(),
      notes: _notes.text,
    );

    final SubmitOutcome outcome = await ref
        .read(syncControllerProvider.notifier)
        .submit(draft);

    if (!mounted) return;
    setState(() {
      _submitting = false;
      _lastOutcome = outcome;
      if (outcome.status != SubmitStatus.queued) _notes.clear();
    });
    if (outcome.status == SubmitStatus.rejected) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(outcome.result?.error ?? 'The session was not saved.'),
        ),
      );
    }
  }

  Future<void> _confirmDiscard(SessionDraft draft) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('Discard this session?'),
        content: const Text('It has not reached the server yet. Discarding removes it for good.'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Keep'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await ref.read(syncControllerProvider.notifier).discard(draft.clientSessionId);
    }
  }

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    final SyncState sync = ref.watch(syncControllerProvider);
    final List<String> stats = _activityStats[_activityType] ?? const <String>[];

    return Scaffold(
      appBar: AppBar(
        title: const Text('Log workout'),
        actions: <Widget>[
          IconButton(
            tooltip: 'Sync queue now',
            icon: const Icon(Icons.sync),
            onPressed: sync.syncing
                ? null
                : () => ref.read(syncControllerProvider.notifier).flush(),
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
          ListView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 36),
            children: <Widget>[
              Text('ROUTE LEG · LOG SHEET', style: text.labelSmall),
              const SizedBox(height: 8),
              Text('Write the session down.', style: text.headlineMedium),
              const SizedBox(height: 8),
              Text(
                'Quick to fill in while you catch your breath. No signal needed: '
                'saved sessions wait in the queue below.',
                style: text.bodyMedium?.copyWith(color: AscendPalette.inkSoft),
              ),
              const SizedBox(height: 20),
              // ------------------------------------------------------------
              // Log sheet form
              // ------------------------------------------------------------
              RidgeCard(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    _FieldLabel(text: '01 · Activity'),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: <Widget>[
                        for (final String type in kActivityTypes)
                          StampChip(
                            label: _activityLabels[type] ?? type,
                            icon: _activityIcons[type],
                            selected: _activityType == type,
                            onTap: () => setState(() => _activityType = type),
                          ),
                      ],
                    ),
                    const SizedBox(height: 22),
                    _FieldLabel(text: '02 · Minutes'),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: <Widget>[
                        Text(
                          '$_durationMinutes',
                          style: text.displayMedium?.copyWith(
                            fontSize: 44,
                            fontWeight: FontWeight.w900,
                            height: 1.0,
                            fontFeatures: const <FontFeature>[
                              FontFeature.tabularFigures(),
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 5),
                          child: Text(
                            'min',
                            style: text.titleMedium?.copyWith(
                              color: AscendPalette.inkSoft,
                            ),
                          ),
                        ),
                      ],
                    ),
                    SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 6,
                        activeTrackColor: AscendPalette.summit,
                        inactiveTrackColor: AscendPalette.hill,
                        thumbColor: AscendPalette.ink,
                        overlayColor: AscendPalette.summit.withAlpha(30),
                        thumbShape: const RoundSliderThumbShape(
                          enabledThumbRadius: 12,
                        ),
                      ),
                      child: Slider(
                        value: _durationMinutes.toDouble(),
                        min: 5,
                        max: 120,
                        divisions: 23,
                        label: '$_durationMinutes min',
                        onChanged: (double value) {
                          setState(
                            () => _durationMinutes = (value / 5).round() * 5,
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: <Widget>[
                        for (final int minutes in _presetMinutes)
                          StampChip(
                            label: '$minutes',
                            caption: 'min',
                            selected: _durationMinutes == minutes,
                            onTap: () =>
                                setState(() => _durationMinutes = minutes),
                          ),
                      ],
                    ),
                    const SizedBox(height: 22),
                    _FieldLabel(text: '03 · Effort'),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: <Widget>[
                        for (final String level in kIntensities)
                          StampChip(
                            label: _intensityLabels[level] ?? level,
                            caption: _intensityFactors[level],
                            selected: _intensity == level,
                            onTap: () => setState(() => _intensity = level),
                          ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    _EstimateStrip(
                      xp: _estimateXp(),
                      statXp: _estimateStatXp(_estimateXp()),
                      stats: stats,
                    ),
                    const SizedBox(height: 20),
                    _FieldLabel(text: '04 · Notes'),
                    TextField(
                      controller: _notes,
                      maxLength: 500,
                      maxLines: 2,
                      textCapitalization: TextCapitalization.sentences,
                      decoration: const InputDecoration(
                        labelText: 'Anything worth remembering? (optional)',
                        hintText: 'e.g. last set felt easy',
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              PrimaryButton(
                label: 'Log session',
                icon: Icons.check,
                busy: _submitting,
                onPressed: _submit,
              ),
              if (_lastOutcome != null) ...<Widget>[
                const SizedBox(height: 16),
                _OutcomeCard(outcome: _lastOutcome!),
              ],
              const SizedBox(height: 26),
              // ------------------------------------------------------------
              // Queue
              // ------------------------------------------------------------
              Row(
                children: <Widget>[
                  Text('QUEUE', style: text.labelSmall),
                  const SizedBox(width: 8),
                  StampTag(
                    label: '${sync.pendingCount}',
                    color: sync.pendingCount == 0
                        ? AscendPalette.inkSoft
                        : AscendPalette.ember,
                  ),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: sync.syncing
                        ? null
                        : () => ref.read(syncControllerProvider.notifier).flush(),
                    icon: const Icon(Icons.sync, size: 18),
                    label: Text(sync.syncing ? 'Sending...' : 'Sync now'),
                  ),
                ],
              ),
              if (sync.lastError != null)
                Padding(
                  padding: const EdgeInsets.only(top: 2, bottom: 10),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      const Icon(
                        Icons.cloud_off_outlined,
                        size: 16,
                        color: AscendPalette.inkSoft,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          sync.lastError!,
                          style: text.bodySmall,
                        ),
                      ),
                    ],
                  ),
                ),
              if (sync.pending.isEmpty)
                RidgeCard(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: <Widget>[
                      const Icon(
                        Icons.check_circle_outline,
                        color: AscendPalette.moss,
                        size: 22,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Queue is clear. Sessions logged with no signal wait here.',
                          style: text.bodySmall,
                        ),
                      ),
                    ],
                  ),
                )
              else
                for (int i = 0; i < sync.pending.length; i++)
                  _QueueItem(
                    index: i,
                    draft: sync.pending[i],
                    syncing: sync.syncing,
                    onDiscard: () => _confirmDiscard(sync.pending[i]),
                  ),
            ],
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Form pieces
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

class _EstimateStrip extends StatelessWidget {
  const _EstimateStrip({
    required this.xp,
    required this.statXp,
    required this.stats,
  });

  final int xp;
  final int statXp;
  final List<String> stats;

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    final String statName = stats.join(' + ');
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: AscendPalette.hill,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AscendPalette.ink, width: 1.2),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Icon(Icons.bolt, size: 18, color: AscendPalette.ink),
          const SizedBox(width: 8),
          Expanded(
            child: xp == 0
                ? Text(
                    'Sessions under 10 minutes earn 0 XP. Add a few more minutes.',
                    style: text.bodySmall?.copyWith(color: AscendPalette.ink),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '≈ $xp XP → $statName',
                        style: text.titleMedium?.copyWith(fontSize: 15),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${stats.length > 1 ? 'Split across both stats, e.g. $statXp to the first. ' : ''}'
                        'Preview before the repeat penalty and daily caps.',
                        style: text.bodySmall,
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Result banner
// ---------------------------------------------------------------------------
class _OutcomeCard extends StatelessWidget {
  const _OutcomeCard({required this.outcome});

  final SubmitOutcome outcome;

  @override
  Widget build(BuildContext context) {
    switch (outcome.status) {
      case SubmitStatus.awarded:
        final Map<String, dynamic> award =
            outcome.result?.award ?? const <String, dynamic>{};
        return _banner(
          context,
          icon: Icons.check_circle,
          color: AscendPalette.moss,
          title: 'Leg logged. +${asIntOr(award['xp_awarded'])} XP',
          detail: _awardDetail(award),
          stamp: const StampTag(label: 'Synced', color: AscendPalette.moss),
        );
      case SubmitStatus.queued:
        return _banner(
          context,
          icon: Icons.cloud_queue,
          color: AscendPalette.slate,
          title: 'Saved to queue',
          detail:
              'No connection right now. It sends by itself when you are back online.',
          stamp: const StampTag(
            label: 'Waiting',
            color: AscendPalette.slate,
            icon: Icons.schedule,
          ),
        );
      case SubmitStatus.rejected:
        return _banner(
          context,
          icon: Icons.error_outline,
          color: AscendPalette.summit,
          title: 'Not saved',
          detail:
              outcome.result?.error ?? 'The server rejected this session.',
          stamp: const StampTag(
            label: 'Rejected',
            color: AscendPalette.summit,
          ),
        );
    }
  }

  Widget _banner(
    BuildContext context, {
    required IconData icon,
    required Color color,
    required String title,
    required String detail,
    required Widget stamp,
  }) {
    final TextTheme text = Theme.of(context).textTheme;
    return RidgeCard(
      padding: const EdgeInsets.all(14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(icon, color: color, size: 26),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        title,
                        style: text.titleMedium?.copyWith(fontSize: 16),
                      ),
                    ),
                    stamp,
                  ],
                ),
                if (detail.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 4),
                  Text(detail, style: text.bodySmall),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _awardDetail(Map<String, dynamic> award) {
    final List<String> parts = <String>[];
    final Map<String, dynamic> breakdown = asMapOrEmpty(award['breakdown']);
    final Map<String, dynamic> stats = asMapOrEmpty(breakdown['stats']);
    final List<String> statParts = <String>[];
    for (final MapEntry<String, dynamic> entry in stats.entries) {
      final int value = asIntOr(entry.value);
      if (value > 0) {
        final String name = entry.key;
        statParts.add(
          '${name.isEmpty ? name : '${name[0].toUpperCase()}${name.substring(1)}'} +$value',
        );
      }
    }
    if (statParts.isNotEmpty) parts.add(statParts.join(' · '));

    final int levelBefore = asIntOr(award['level_before']);
    final int levelAfter = asIntOr(award['level_after'], levelBefore);
    if (levelAfter > levelBefore) {
      parts.add('Overall level $levelBefore → $levelAfter');
    }

    final int repeatIndex = asIntOr(breakdown['repeat_index'], 1);
    if (repeatIndex > 1) {
      final double mult = asDoubleOr(breakdown['repeat_multiplier'], 1.0);
      parts.add('Repeat ×${mult.toStringAsFixed(2)} applied');
    }
    if (breakdown['capped'] == true) {
      parts.add('Daily cap reached for this stat');
    }
    return parts.join('\n');
  }
}

// ---------------------------------------------------------------------------
// Queue row (tear-off style)
// ---------------------------------------------------------------------------
class _QueueItem extends StatelessWidget {
  const _QueueItem({
    required this.index,
    required this.draft,
    required this.syncing,
    required this.onDiscard,
  });

  final int index;
  final SessionDraft draft;
  final bool syncing;
  final VoidCallback onDiscard;

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    final String label = _activityLabels[draft.activityType] ?? draft.activityType;
    final String intensity = _intensityLabels[draft.intensity] ?? draft.intensity;

    return RidgeCard(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(12, 12, 6, 12),
      child: Row(
        children: <Widget>[
          Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AscendPalette.hill,
              shape: BoxShape.circle,
              border: Border.all(color: AscendPalette.ink, width: 1.2),
            ),
            child: Text(
              '${index + 1}',
              style: text.titleMedium?.copyWith(
                fontSize: 14,
                fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '$label · ${draft.durationMinutes} min',
                  style: text.titleMedium?.copyWith(fontSize: 15),
                ),
                const SizedBox(height: 2),
                Text(
                  '$intensity · logged ${_formatWhen(draft.performedAtUtc)}',
                  style: text.bodySmall?.copyWith(fontSize: 12.5),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          StampTag(
            label: syncing ? 'Sending' : 'Waiting',
            color: syncing ? AscendPalette.slate : AscendPalette.ember,
            icon: syncing ? Icons.sync : Icons.schedule,
          ),
          if (!syncing)
            IconButton(
              tooltip: 'Discard',
              visualDensity: VisualDensity.compact,
              icon: const Icon(
                Icons.close,
                size: 18,
                color: AscendPalette.inkSoft,
              ),
              onPressed: onDiscard,
            )
          else
            const SizedBox(width: 8),
        ],
      ),
    );
  }
}

String _formatWhen(DateTime whenUtc) {
  final DateTime local = whenUtc.toLocal();
  final DateTime now = DateTime.now();
  final DateTime today = DateTime(now.year, now.month, now.day);
  final DateTime day = DateTime(local.year, local.month, local.day);
  final String hh =
      '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
  final int diff = today.difference(day).inDays;
  if (diff == 0) return 'today at $hh';
  if (diff == 1) return 'yesterday at $hh';
  return '${local.day} ${_months[local.month - 1]} at $hh';
}
