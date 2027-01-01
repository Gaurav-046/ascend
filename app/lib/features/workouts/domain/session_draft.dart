import 'package:uuid/uuid.dart';

/// Activity types accepted by POST /v1/sessions (docs/backend-architecture.md).
const List<String> kActivityTypes = <String>[
  'strength',
  'endurance',
  'agility',
  'circuit',
  'hiit',
  'sprint',
  'mobility',
];

/// Intensities accepted by POST /v1/sessions.
const List<String> kIntensities = <String>['light', 'moderate', 'hard', 'max'];

/// One workout session waiting to be sent to the API.
///
/// The same JSON is used for the offline queue file and for the request body
/// of POST /v1/sessions. [clientSessionId] is the server-side idempotency key,
/// so a retry after a lost response cannot award XP twice.
class SessionDraft {
  const SessionDraft({
    required this.clientSessionId,
    this.workoutId,
    required this.activityKey,
    required this.activityType,
    required this.durationMinutes,
    required this.intensity,
    required this.performedAtUtc,
    this.notes,
  });

  final String clientSessionId;
  final String? workoutId;
  final String activityKey;
  final String activityType;
  final int durationMinutes;
  final String intensity;
  final DateTime performedAtUtc;
  final String? notes;

  /// Deterministic client id (UUID v4) for a new draft.
  static String newId() => const Uuid().v4();

  /// Custom (non-catalog) workouts share an activity key when the type,
  /// duration and intensity match. That makes the server repeat penalty
  /// count identical sessions correctly.
  static String customActivityKey({
    required String activityType,
    required int durationMinutes,
    required String intensity,
  }) {
    return 'custom:$activityType:$durationMinutes:$intensity';
  }

  Map<String, dynamic> toJson() {
    final Map<String, dynamic> json = <String, dynamic>{
      'client_session_id': clientSessionId,
      'activity_key': activityKey,
      'activity_type': activityType,
      'duration_minutes': durationMinutes,
      'intensity': intensity,
      'performed_at': performedAtUtc.toUtc().toIso8601String(),
    };
    final String? id = workoutId;
    if (id != null) json['workout_id'] = id;
    final String? n = notes?.trim();
    if (n != null && n.isNotEmpty) json['notes'] = n;
    return json;
  }

  static SessionDraft? fromJson(Map<String, dynamic> json) {
    final String? id = json['client_session_id'] as String?;
    final String? key = json['activity_key'] as String?;
    final String? type = json['activity_type'] as String?;
    final int? minutes = (json['duration_minutes'] as num?)?.toInt();
    final String? intensity = json['intensity'] as String?;
    final DateTime? performedAt = DateTime.tryParse(
      json['performed_at'] as String? ?? '',
    );
    if (id == null ||
        key == null ||
        type == null ||
        minutes == null ||
        intensity == null ||
        performedAt == null) {
      return null;
    }
    return SessionDraft(
      clientSessionId: id,
      workoutId: json['workout_id'] as String?,
      activityKey: key,
      activityType: type,
      durationMinutes: minutes,
      intensity: intensity,
      performedAtUtc: performedAt.toUtc(),
      notes: json['notes'] as String?,
    );
  }
}
