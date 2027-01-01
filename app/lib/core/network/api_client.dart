import 'package:dio/dio.dart';

import 'api_exception.dart';

/// Typed-by-convention JSON client. All feature repositories call this; the
/// underlying [Dio] is the pinned instance built in `core/providers.dart`.
class ApiClient {
  ApiClient(this._dio);

  final Dio _dio;

  Future<Map<String, dynamic>> getJson(
    String path, {
    Map<String, dynamic>? query,
    bool auth = true,
  }) async {
    try {
      final Response<dynamic> res = await _dio.get<dynamic>(
        path,
        queryParameters: query,
        options: Options(
          extra: auth ? null : const <String, dynamic>{'skipAuth': true},
        ),
      );
      return _asMap(res.data);
    } on DioException catch (e) {
      throw ApiException.fromDio(e);
    }
  }

  Future<Map<String, dynamic>> postJson(
    String path, {
    Object? body,
    bool auth = true,
  }) async {
    try {
      final Response<dynamic> res = await _dio.post<dynamic>(
        path,
        data: body ?? const <String, dynamic>{},
        options: Options(
          extra: auth ? null : const <String, dynamic>{'skipAuth': true},
        ),
      );
      return _asMap(res.data);
    } on DioException catch (e) {
      throw ApiException.fromDio(e);
    }
  }

  Map<String, dynamic> _asMap(dynamic data) {
    if (data is Map<String, dynamic>) return data;
    if (data is Map) return data.cast<String, dynamic>();
    if (data == null || data == '') return const <String, dynamic>{};
    throw const ApiException(
      code: 'bad_response',
      message: 'Unexpected response from the server.',
      statusCode: 200,
    );
  }
}
