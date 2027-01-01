/// Build-time configuration. Values arrive through --dart-define or
/// --dart-define-from-file (see tool/build_release.sh and env/prod.example.json).
class AppConfig {
  const AppConfig({
    required this.apiBaseUrl,
    required this.supabaseUrl,
    required this.supabaseAnonKey,
    required this.certPins,
    required this.strictPinning,
    required this.environment,
  });

  final Uri apiBaseUrl;
  final String supabaseUrl;
  final String supabaseAnonKey;

  /// Base64 (standard, with padding) SHA-256 hashes of the DER-encoded
  /// certificates we accept for [apiBaseUrl]. One primary pin plus one backup
  /// pin is the minimum for safe rotation.
  final List<String> certPins;

  /// true  = trust ONLY pinned certificates (no system roots).
  /// false = normal system trust; pins also rescue rejected certs (dev only).
  final bool strictPinning;

  final String environment;

  bool get isRelease => environment == 'prod' || environment == 'production';

  static const String _apiBaseUrl = String.fromEnvironment('API_BASE_URL');
  static const String _supabaseUrl = String.fromEnvironment('SUPABASE_URL');
  static const String _supabaseAnonKey =
      String.fromEnvironment('SUPABASE_ANON_KEY');
  static const String _certPins = String.fromEnvironment('API_CERT_PINS');
  static const bool _strictPinning = bool.fromEnvironment(
    'STRICT_PINNING',
    defaultValue: true,
  );
  static const String _environment = String.fromEnvironment(
    'APP_ENV',
    defaultValue: 'dev',
  );

  factory AppConfig.fromEnv() {
    return AppConfig(
      apiBaseUrl: Uri.parse(_apiBaseUrl),
      supabaseUrl: _supabaseUrl,
      supabaseAnonKey: _supabaseAnonKey,
      certPins: _certPins
          .split(',')
          .map((String p) => p.trim())
          .where((String p) => p.isNotEmpty)
          .toList(growable: false),
      strictPinning: _strictPinning,
      environment: _environment,
    );
  }

  /// Fails fast at startup. Never start a release build without pins or HTTPS.
  void assertValid() {
    if (!apiBaseUrl.hasScheme || apiBaseUrl.host.isEmpty) {
      throw StateError(
        'API_BASE_URL is missing or invalid. Pass --dart-define=API_BASE_URL=https://api.example.com',
      );
    }
    if (supabaseUrl.isEmpty || supabaseAnonKey.isEmpty) {
      throw StateError(
        'SUPABASE_URL and SUPABASE_ANON_KEY are required '
        '(--dart-define-from-file=env/prod.json).',
      );
    }
    if (isRelease) {
      if (apiBaseUrl.scheme != 'https') {
        throw StateError('Release builds require an https:// API_BASE_URL.');
      }
      if (strictPinning && certPins.isEmpty) {
        throw StateError(
          'Release builds require API_CERT_PINS (comma separated base64 '
          'SHA-256 certificate hashes). See docs/mobile-client.md section 5.',
        );
      }
      if (certPins.isNotEmpty && certPins.length < 2) {
        throw StateError(
          'Provide at least two pins (current + backup) so certificates can rotate '
          'without blocking old app versions.',
        );
      }
    }
  }
}
