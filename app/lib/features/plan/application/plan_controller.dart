import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/plan_repository.dart';
import '../domain/plan_models.dart';

enum PlanStatus { idle, loading, ready, error }

class PlanState {
  const PlanState({
    required this.status,
    this.request,
    this.plan,
    this.errorMessage,
  });

  final PlanStatus status;
  final PlanRequest? request;
  final PlanDraft? plan;
  final String? errorMessage;
}

final NotifierProvider<PlanController, PlanState> planControllerProvider =
    NotifierProvider<PlanController, PlanState>(PlanController.new);

/// Owns the plan screen flow: idle (brief form) -> loading -> ready / error.
final class PlanController extends Notifier<PlanState> {
  @override
  PlanState build() => const PlanState(status: PlanStatus.idle);

  Future<void> generate(PlanRequest request) async {
    state = PlanState(status: PlanStatus.loading, request: request);
    try {
      final PlanDraft plan = await ref
          .read(planRepositoryProvider)
          .generate(request);
      state = PlanState(
        status: PlanStatus.ready,
        request: request,
        plan: plan,
      );
    } catch (_) {
      state = PlanState(
        status: PlanStatus.error,
        request: request,
        errorMessage:
            'The planner did not answer. Check your connection and try again.',
      );
    }
  }

  void reset() {
    state = const PlanState(status: PlanStatus.idle);
  }
}
