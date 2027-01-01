import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Thin wrapper over flutter_secure_storage. All local secrets and flags go
/// through here. SharedPreferences is intentionally not a dependency.
class SecureKeyValueStore {
  SecureKeyValueStore(this._storage);

  final FlutterSecureStorage _storage;

  static FlutterSecureStorage defaultStorage() {
    return const FlutterSecureStorage(
      aOptions: AndroidOptions(encryptedSharedPreferences: true),
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.first_unlock_this_device,
      ),
    );
  }

  Future<String?> read(String key) => _storage.read(key: key);

  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  Future<void> delete(String key) => _storage.delete(key: key);
}

class StoredTokens {
  const StoredTokens({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAt,
  });

  final String accessToken;
  final String refreshToken;
  final DateTime expiresAt;

  bool get isAccessExpired {
    // 30 second leeway so a token never expires mid-request.
    return DateTime.now().toUtc().isAfter(
      expiresAt.subtract(const Duration(seconds: 30)),
    );
  }
}

/// Access JWT (10 min) + rotating refresh token, kept in secure storage only.
class TokenStore {
  TokenStore(this._store);

  final SecureKeyValueStore _store;

  static const String _accessKey = 'ascend.access_token';
  static const String _refreshKey = 'ascend.refresh_token';
  static const String _expiresKey = 'ascend.access_expires_at';

  Future<StoredTokens?> read() async {
    final String? access = await _store.read(_accessKey);
    final String? refresh = await _store.read(_refreshKey);
    final String? expiresRaw = await _store.read(_expiresKey);
    if (access == null || refresh == null || expiresRaw == null) {
      return null;
    }
    final DateTime? expires = DateTime.tryParse(expiresRaw);
    if (expires == null) return null;
    return StoredTokens(
      accessToken: access,
      refreshToken: refresh,
      expiresAt: expires.toUtc(),
    );
  }

  Future<void> save(StoredTokens tokens) async {
    await _store.write(_accessKey, tokens.accessToken);
    await _store.write(_refreshKey, tokens.refreshToken);
    await _store.write(_expiresKey, tokens.expiresAt.toUtc().toIso8601String());
  }

  /// Parses the envelope returned by /v1/auth/session and /v1/auth/refresh.
  Future<void> saveFromAuthResponse(Map<String, dynamic> data) async {
    final String? access = data['access_token'] as String?;
    final String? refresh = data['refresh_token'] as String?;
    final int expiresIn = (data['expires_in'] as num?)?.toInt() ?? 600;
    if (access == null || refresh == null) {
      throw StateError('Auth response is missing tokens.');
    }
    await save(
      StoredTokens(
        accessToken: access,
        refreshToken: refresh,
        expiresAt: DateTime.now().toUtc().add(Duration(seconds: expiresIn)),
      ),
    );
  }

  /// Used after POST /v1/premium/redeem, which returns a new access token
  /// (fresh premium claim) while the refresh token stays the same.
  Future<void> updateAccessToken(
    String accessToken, {
    int expiresInSeconds = 600,
  }) async {
    final StoredTokens? current = await read();
    if (current == null) return;
    await save(
      StoredTokens(
        accessToken: accessToken,
        refreshToken: current.refreshToken,
        expiresAt: DateTime.now().toUtc().add(
          Duration(seconds: expiresInSeconds),
        ),
      ),
    );
  }

  Future<void> clear() async {
    await _store.delete(_accessKey);
    await _store.delete(_refreshKey);
    await _store.delete(_expiresKey);
  }
}

/// Non-secret local flags. Stored in secure storage so the app has one
/// storage mechanism and no SharedPreferences dependency.
class AppFlags {
  AppFlags(this._store);

  final SecureKeyValueStore _store;

  static const String _onboardingKey = 'ascend.onboarding_done';

  Future<bool> readOnboardingDone() async {
    return (await _store.read(_onboardingKey)) == 'true';
  }

  Future<void> setOnboardingDone(bool value) =>
      _store.write(_onboardingKey, value ? 'true' : 'false');
}
