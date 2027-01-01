import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/providers.dart';
import '../../../core/storage/secure_storage.dart';
import '../data/auth_repository.dart';
import '../domain/auth_user.dart';

final Provider<AuthRepository> authRepositoryProvider =
    Provider<AuthRepository>((Ref ref) {
      return AuthRepository(
        api: ref.watch(apiClientProvider),
        tokenStore: ref.watch(tokenStoreProvider),
        refresher: ref.watch(sessionRefresherProvider),
      );
    });

enum AuthStatus { bootstrapping, signedOut, signedIn }

class AuthState {
  const AuthState({
    required this.status,
    required this.onboardingDone,
    this.user,
  });

  final AuthStatus status;
  final bool onboardingDone;
  final AuthUser? user;

  AuthState copyWith({
    AuthStatus? status,
    bool? onboardingDone,
    AuthUser? user,
  }) {
    return AuthState(
      status: status ?? this.status,
      onboardingDone: onboardingDone ?? this.onboardingDone,
      user: user ?? this.user,
    );
  }
}

final NotifierProvider<AuthController, AuthState> authControllerProvider =
    NotifierProvider<AuthController, AuthState>(AuthController.new);

/// Owns the app session state used by the router:
///  bootstrapping -> splash
///  signedOut + !onboardingDone -> onboarding quiz
///  signedOut + onboardingDone -> sign-in
///  signedIn -> main shell
class AuthController extends Notifier<AuthState> {
  @override
  AuthState build() {
    Future<void>.microtask(bootstrap);
    return const AuthState(
      status: AuthStatus.bootstrapping,
      onboardingDone: false,
    );
  }

  AuthRepository get _repo => ref.read(authRepositoryProvider);

  Future<void> bootstrap() async {
    final AppFlags flags = ref.read(appFlagsProvider);
    final TokenStore tokenStore = ref.read(tokenStoreProvider);
    final bool onboardingDone = await flags.readOnboardingDone();

    StoredTokens? tokens = await tokenStore.read();
    if (tokens == null) {
      state = AuthState(
        status: AuthStatus.signedOut,
        onboardingDone: onboardingDone,
      );
      return;
    }

    if (tokens.isAccessExpired) {
      final bool refreshed = await ref.read(sessionRefresherProvider).refresh();
      tokens = refreshed ? await tokenStore.read() : null;
    }
    if (tokens == null) {
      state = AuthState(
        status: AuthStatus.signedOut,
        onboardingDone: onboardingDone,
      );
      return;
    }

    AuthUser? user;
    try {
      user = await _repo.fetchMe();
    } on ApiException catch (e) {
      if (e.isAuthError) {
        await tokenStore.clear();
        state = AuthState(
          status: AuthStatus.signedOut,
          onboardingDone: onboardingDone,
        );
        return;
      }
      // Network error with valid tokens: keep the user signed in. Screens
      // show their own retry state until the API is reachable again.
    }
    state = AuthState(
      status: AuthStatus.signedIn,
      onboardingDone: onboardingDone,
      user: user,
    );
  }

  /// Called at the end of the onboarding quiz.
  Future<void> completeOnboarding() async {
    await ref.read(appFlagsProvider).setOnboardingDone(true);
    state = state.copyWith(onboardingDone: true);
  }

  Future<void> signIn({required String email, required String password}) async {
    final AuthUser user = await _repo.signInWithPassword(
      email: email,
      password: password,
    );
    state = AuthState(
      status: AuthStatus.signedIn,
      onboardingDone: state.onboardingDone,
      user: user,
    );
  }

  Future<void> signOut() async {
    await _repo.signOut();
    state = AuthState(
      status: AuthStatus.signedOut,
      onboardingDone: state.onboardingDone,
    );
  }

  /// Re-mints the access JWT so the signed premium claim reflects the database.
  Future<void> refreshSessionClaims() async {
    await _repo.refreshSession();
    try {
      final AuthUser? user = await _repo.fetchMe();
      if (user != null) {
        state = state.copyWith(user: user);
      }
    } on ApiException {
      // Ignore: the fresh token is already stored.
    }
  }
}
