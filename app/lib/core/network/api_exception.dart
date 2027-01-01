import 'package:dio/dio.dart';

/// Normalized API error. [statusCode] is null for network failures.
class ApiException implements Exception {
  const ApiException({
    required this.code,
    required this.message,
    this.statusCode,
    this.fields = const <String, dynamic>{},
  });

  final String code;
  final String message;
  final int? statusCode;
  final Map<String, dynamic> fields;

  bool get isNetwork => statusCode == null;

  bool get isAuthError => statusCode == 401;

  bool get isRetryable {
    final int? s = statusCode;
    return s == null || s == 408 || s == 429 || s >= 500;
  }

  factory ApiException.fromDio(DioException error) {
    final Response<dynamic>? response = error.response;
    if (response == null) {
      return const ApiException(
        code: 'network_error',
        message: 'No connection to the Ascend service.',
      );
    }
    final dynamic data = response.data;
    if (data is Map) {
      final dynamic err = data['error'];
      if (err is Map) {
        final Map<String, dynamic> fields = <String, dynamic>{};
        final dynamic rawFields = err['fields'];
        if (rawFields is Map) {
          rawFields.forEach((dynamic k, dynamic v) {
            fields[k.toString()] = v;
          });
        }
        return ApiException(
          code: err['code'] as String? ?? 'http_error',
          message: err['message'] as String? ?? 'Request failed.',
          statusCode: response.statusCode,
          fields: fields,
        );
      }
    }
    return ApiException(
      code: 'http_error',
      message: 'Request failed (${response.statusCode ?? 'unknown'}).',
      statusCode: response.statusCode,
    );
  }

  @override
  String toString() => 'ApiException($code, $statusCode): $message';
}
