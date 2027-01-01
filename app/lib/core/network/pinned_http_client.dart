import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';

import '../config/app_config.dart';

/// Creates an [HttpClient] that only accepts certificates whose DER bytes hash
/// to one of the configured pins (SHA-256, base64).
///
/// In strict mode (`AppConfig.strictPinning == true`, the default) the client
/// does not trust the system root store at all. Every TLS handshake then has to
/// present a pinned certificate, so a user-installed or corporate CA cannot
/// intercept API traffic. The matching hosts still need a valid, pinned
/// certificate; a wrong certificate fails the handshake.
HttpClient createPinnedHttpClient(AppConfig config) {
  final SecurityContext context = SecurityContext(
    withTrustedRoots: !config.strictPinning,
  );
  final HttpClient client = HttpClient(context: context);
  final Set<String> pins = config.certPins.toSet();

  client.badCertificateCallback =
      (X509Certificate cert, String host, int port) {
        if (pins.isEmpty) {
          // No pins configured (debug/dev only): keep the platform decision.
          return false;
        }
        final String fingerprint = base64.encode(sha256.convert(cert.der).bytes);
        return pins.contains(fingerprint);
      };

  return client;
}

/// Creates the single Dio instance shape used for ALL Ascend API calls.
/// Every API client in the app is built from this function so pinning cannot
/// be bypassed by a stray default Dio.
Dio createPinnedDio(AppConfig config) {
  final Dio dio = Dio(
    BaseOptions(
      baseUrl: config.apiBaseUrl.toString(),
      connectTimeout: const Duration(seconds: 10),
      sendTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(seconds: 20),
      headers: const <String, String>{'Accept': 'application/json'},
    ),
  );
  dio.httpClientAdapter = IOHttpClientAdapter(
    createHttpClient: () => createPinnedHttpClient(config),
  );
  return dio;
}
