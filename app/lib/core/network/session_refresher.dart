import 'package:dio/dio.dart';

import '../storage/secure_storage.dart';

/// Rotates the refresh token through POST /v1/auth/refresh.
/// Single implementation used by the auth bootstrap and by [AuthInterceptor].
class SessionRefresher {
  SessionRefresher({required Dio refreshDio, required TokenStore tokenStore})
    : _dio = refreshDio,
      _tokenStore = tokenStore;

  final Dio _dio;
  final TokenStore _tokenStore;

  /// Returns true when a new token pair was saved. On 401 the stored tokens
  /// are cleared (the session is gone). On network errors the tokens are kept
  /// so a later retry can still succeed.
  Future<bool> refresh() async {
    final StoredTokens? current = await _tokenStore.read();
    if (current == null) return false;

    try {
      final Response<dynamic> response = await _dio.post<dynamic>(
        '/v1/auth/refresh',
        data: <String, dynamic>{'refresh_token': current.refreshToken},
        options: Options(extra: const <String, dynamic>{'skipAuth': true}),
      );
      final dynamic data = response.data;
      if (data is! Map) return false;
      await _tokenStore.saveFromAuthResponse(data.cast<String, dynamic>());
      return true;
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) {
        await _tokenStore.clear();
      }
      return false;
    }
  }
}
