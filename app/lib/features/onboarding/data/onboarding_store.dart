import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/providers.dart';
import '../../../core/storage/secure_storage.dart';
import '../domain/onboarding_answers.dart';

/// Local storage for the onboarding quiz answers (secure storage, same
/// mechanism as tokens and flags; no SharedPreferences).
class OnboardingStore {
  OnboardingStore(this._store);

  final SecureKeyValueStore _store;

  static const String _key = 'ascend.onboarding_profile';

  Future<void> save(OnboardingAnswers answers) {
    return _store.write(_key, jsonEncode(answers.toJson()));
  }

  Future<OnboardingAnswers?> read() async {
    final String? raw = await _store.read(_key);
    if (raw == null) return null;
    try {
      final dynamic decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return OnboardingAnswers.fromJson(decoded);
      }
      if (decoded is Map) {
        return OnboardingAnswers.fromJson(decoded.cast<String, dynamic>());
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<void> clear() => _store.delete(_key);
}

final Provider<OnboardingStore> onboardingStoreProvider =
    Provider<OnboardingStore>((Ref ref) {
      return OnboardingStore(ref.watch(secureStoreProvider));
    });
