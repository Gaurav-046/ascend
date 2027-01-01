import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/workouts/domain/session_draft.dart';
import '../network/api_client.dart';
import '../network/api_exception.dart';
import '../providers.dart';
import '../storage/offline_queue_store.dart';

/// Result of one queued session during a flush.
class SessionSyncResult {
  const SessionSyncResult({
    required this.clientSessionId,
    this.award,
    this.error,
  });

  final String clientSessionId;

  /// The `award` object from POST /v1/sessions (null when rejected).
  final Map<String, dynamic>? award;

  /// Server-side rejection message (validation, conflict, ...).
  final String? error;

  bool get succeeded => award != null;
}

enum SubmitStatus { awarded, rejected, queued }

class SubmitOutcome {
  const SubmitOutcome({required this.status, this.result});

  final SubmitStatus status;
  final SessionSyncResult? result;
}

class SyncState {
  const SyncState({
    this.pending = const <SessionDraft>[],
    this.syncing = false,
    this.lastResults = const <SessionSyncResult>[],
    this.lastSyncAt,
    this.lastError,
  });

  final List<SessionDraft> pending;
  final bool syncing;
  final List<SessionSyncResult> lastResults;
  final DateTime? lastSyncAt;
  final String? lastError;

  int get pendingCount => pending.length;
}

final NotifierProvider<SyncController, SyncState> syncControllerProvider =
    NotifierProvider<SyncController, SyncState>(SyncController.new);

/// Owns the offline queue and drains it:
///  * on app start
///  * whenever connectivity comes back
///  * after every new session (online: instant; offline: stays queued)
///  * on demand from Settings ("Sync now")
///
/// Ordering is FIFO. A network error stops the run and keeps the draft for the
/// next attempt. A server-side rejection (4xx except 408/429) drops the draft
/// and reports the message, because retrying it can never succeed.
class SyncController extends Notifier<SyncState> {
  @override
  SyncState build() {
    final Connectivity connectivity = ref.watch(connectivityProvider);
    final StreamSubscription<List<ConnectivityResult>> sub = connectivity
        .onConnectivityChanged
        .listen((List<ConnectivityResult> results) {
          final bool online = results.any(
            (ConnectivityResult r) => r != ConnectivityResult.none,
          );
          if (online) {
            flush();
          }
        });
    ref.onDispose(sub.cancel);
    Future<void>.microtask(loadPending);
    return const SyncState();
  }

  OfflineQueueStore get _queue => ref.read(offlineQueueProvider);
  ApiClient get _api => ref.read(apiClientProvider);

  Future<void> loadPending() async {
    final List<SessionDraft> pending = await _queue.readAll();
    state = SyncState(
      pending: pending,
      syncing: state.syncing,
      lastResults: state.lastResults,
      lastSyncAt: state.lastSyncAt,
      lastError: state.lastError,
    );
  }

  /// Removes a queued draft that the user does not want to send.
  Future<void> discard(String clientSessionId) async {
    await _queue.remove(clientSessionId);
    await loadPending();
  }

  /// Saves the draft first, then tries to send it. The draft is never lost,
  /// even if the app is killed right after logging.
  Future<SubmitOutcome> submit(SessionDraft draft) async {
    await _queue.enqueue(draft);
    await loadPending();
    await flush();
    for (final SessionSyncResult result in state.lastResults) {
      if (result.clientSessionId != draft.clientSessionId) continue;
      if (result.succeeded) {
        return SubmitOutcome(status: SubmitStatus.awarded, result: result);
      }
      return SubmitOutcome(status: SubmitStatus.rejected, result: result);
    }
    final bool stillQueued = state.pending.any(
      (SessionDraft d) => d.clientSessionId == draft.clientSessionId,
    );
    return SubmitOutcome(
      status: stillQueued ? SubmitStatus.queued : SubmitStatus.rejected,
    );
  }

  Future<void> flush() async {
    if (state.syncing) return;

    final List<SessionDraft> pending = await _queue.readAll();
    if (pending.isEmpty) {
      state = SyncState(
        lastResults: state.lastResults,
        lastSyncAt: state.lastSyncAt,
      );
      return;
    }

    state = SyncState(
      pending: pending,
      syncing: true,
      lastResults: state.lastResults,
      lastSyncAt: state.lastSyncAt,
    );

    final List<SessionDraft> remaining = <SessionDraft>[];
    final List<SessionSyncResult> results = <SessionSyncResult>[];
    bool offline = false;
    bool awardedAnything = false;

    for (final SessionDraft draft in pending) {
      if (offline) {
        remaining.add(draft);
        continue;
      }
      try {
        final Map<String, dynamic> response = await _api.postJson(
          '/v1/sessions',
          body: draft.toJson(),
        );
        await _queue.remove(draft.clientSessionId);
        final dynamic award = response['award'];
        if (award is Map) {
          awardedAnything = true;
          results.add(
            SessionSyncResult(
              clientSessionId: draft.clientSessionId,
              award: award.cast<String, dynamic>(),
            ),
          );
        } else {
          results.add(
            SessionSyncResult(
              clientSessionId: draft.clientSessionId,
              award: const <String, dynamic>{},
            ),
          );
        }
      } on ApiException catch (e) {
        // 401 (signed out / session expired) keeps the draft: it must not be
        // dropped while the user simply has to sign in again.
        if (e.isRetryable || e.isAuthError) {
          offline = true;
          remaining.add(draft);
        } else {
          // Permanent rejection: drop it so it cannot block the queue forever.
          await _queue.remove(draft.clientSessionId);
          results.add(
            SessionSyncResult(
              clientSessionId: draft.clientSessionId,
              error: e.message,
            ),
          );
        }
      } catch (_) {
        offline = true;
        remaining.add(draft);
      }
    }

    state = SyncState(
      pending: remaining,
      syncing: false,
      lastResults: results,
      lastSyncAt: DateTime.now().toUtc(),
      lastError: offline
          ? 'You are offline. Sessions are saved and will sync automatically.'
          : null,
    );

    if (awardedAnything) {
      ref.read(syncRevisionProvider.notifier).state++;
    }
  }
}
