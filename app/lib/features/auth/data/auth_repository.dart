import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/network/session_refresher.dart';
import '../../../core/storage/secure_storage.dart';
import '../domain/auth_user.dart';

/// Identity flow from docs/backend-architecture.md section 2:
///  * Supabase Auth verifies the person (password / OAuth / OTP).
///  * The Go API exchanges the Supabase access token for an Ascend access JWT
///    (10 min, with a signed premium claim) and a rotating refresh token.
class AuthRepository {
  AuthRepository({
    required ApiClient api,
    required TokenStore tokenStore,
    required SessionRefresher refresher,
  }) : _api = api,
       _tokenStore = tokenStore,
       _refresher = refresher;

  final ApiClient _api;
  final TokenStore _tokenStore;
  final SessionRefresher _refresher;

  Future<AuthUser> signInWithPassword({
    required String email,
    required String password,
  }) async {
    final AuthResponse response = await Supabase.instance.client.auth
        .signInWithPassword(email: email, password: password);
    final String? supabaseToken = response.session?.accessToken;
    if (supabaseToken == null) {
      throw const ApiException(
        code: 'sign_in_failed',
        message: 'Supabase did not return a session.',
      );
    }
    return _exchangeSupabaseToken(supabaseToken);
  }

  Future<AuthUser> _exchangeSupabaseToken(String supabaseToken) async {
    final Map<String, dynamic> data = await _api.postJson(
      '/v1/auth/session',
      body: <String, dynamic>{'supabase_access_token': supabaseToken},
      auth: false,
    );
    await _tokenStore.saveFromAuthResponse(data);
    final dynamic user = data['user'];
    if (user is! Map) {
      throw const ApiException(
        code: 'bad_response',
        message: 'Auth response is missing the user object.',
      );
    }
    return AuthUser.fromJson(user.cast<String, dynamic>());
  }

  Future<AuthUser?> fetchMe() async {
    final Map<String, dynamic> data = await _api.getJson('/v1/me');
    if (data['id'] == null) return null;
    return AuthUser.fromJson(data);
  }

  /// Mints a fresh access JWT (and rotates the refresh token) so a changed
  /// premium status reaches the signed claim.
  Future<bool> refreshSession() => _refresher.refresh();

  Future<void> signOut() async {
    final StoredTokens? tokens = await _tokenStore.read();
    if (tokens != null) {
      try {
        await _api.postJson(
          '/v1/auth/logout',
          body: <String, dynamic>{'refresh_token': tokens.refreshToken},
          auth: false,
        );
      } on ApiException {
        // Best effort: local sign-out must still succeed.
      }
    }
    await _tokenStore.clear();
    try {
      await Supabase.instance.client.auth.signOut();
    } catch (_) {
      // Supabase session may already be gone.
    }
  }
}
