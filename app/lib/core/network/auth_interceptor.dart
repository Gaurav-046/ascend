import 'package:dio/dio.dart';

import '../storage/secure_storage.dart';
import 'session_refresher.dart';

/// Adds the Bearer access JWT to every API request (except routes marked
/// `extra: {'skipAuth': true}`). On a 401 it refreshes once through
/// [SessionRefresher] and replays the request with the new token.
///
/// QueuedInterceptor serializes refresh attempts, so parallel 401s trigger a
/// single rotation (important: refresh tokens are single-use).
class AuthInterceptor extends QueuedInterceptor {
  AuthInterceptor({
    required this.dio,
    required this.tokenStore,
    required this.refresher,
  });

  final Dio dio;
  final TokenStore tokenStore;
  final SessionRefresher refresher;

  bool _skipsAuth(RequestOptions options) =>
      options.extra['skipAuth'] == true;

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) async {
    if (_skipsAuth(options)) {
      handler.next(options);
      return;
    }
    final StoredTokens? tokens = await tokenStore.read();
    if (tokens != null && tokens.accessToken.isNotEmpty) {
      options.headers['Authorization'] = 'Bearer ${tokens.accessToken}';
    }
    handler.next(options);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) async {
    final RequestOptions options = err.requestOptions;
    final int? status = err.response?.statusCode;
    final bool alreadyRetried = options.extra['_retried'] == true;

    if (status != 401 || _skipsAuth(options) || alreadyRetried) {
      handler.next(err);
      return;
    }

    final bool refreshed = await refresher.refresh();
    if (!refreshed) {
      handler.next(err);
      return;
    }

    final StoredTokens? tokens = await tokenStore.read();
    if (tokens == null) {
      handler.next(err);
      return;
    }

    options.headers['Authorization'] = 'Bearer ${tokens.accessToken}';
    options.extra['_retried'] = true;
    try {
      final Response<dynamic> response = await dio.fetch<dynamic>(options);
      handler.resolve(response);
    } on DioException catch (e) {
      handler.next(e);
    }
  }
}
