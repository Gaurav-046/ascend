import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'config/app_config.dart';
import 'network/api_client.dart';
import 'network/auth_interceptor.dart';
import 'network/pinned_http_client.dart';
import 'network/session_refresher.dart';
import 'storage/offline_queue_store.dart';
import 'storage/secure_storage.dart';

/// Overridden in main() with the value parsed from --dart-define.
final Provider<AppConfig> appConfigProvider = Provider<AppConfig>(
  (Ref ref) => throw StateError('appConfigProvider must be overridden'),
);

final Provider<SecureKeyValueStore> secureStoreProvider =
    Provider<SecureKeyValueStore>((Ref ref) {
      return SecureKeyValueStore(SecureKeyValueStore.defaultStorage());
    });

final Provider<TokenStore> tokenStoreProvider = Provider<TokenStore>((Ref ref) {
  return TokenStore(ref.watch(secureStoreProvider));
});

final Provider<AppFlags> appFlagsProvider = Provider<AppFlags>((Ref ref) {
  return AppFlags(ref.watch(secureStoreProvider));
});

/// Pinned Dio without auth handling. Used only by [SessionRefresher] and by
/// the sign-in exchange, both of which must not send an Authorization header.
final Provider<Dio> refreshDioProvider = Provider<Dio>((Ref ref) {
  final Dio dio = createPinnedDio(ref.watch(appConfigProvider));
  ref.onDispose(dio.close);
  return dio;
});

final Provider<SessionRefresher> sessionRefresherProvider =
    Provider<SessionRefresher>((Ref ref) {
      return SessionRefresher(
        refreshDio: ref.watch(refreshDioProvider),
        tokenStore: ref.watch(tokenStoreProvider),
      );
    });

/// The single pinned Dio used for every authenticated API call.
final Provider<Dio> dioProvider = Provider<Dio>((Ref ref) {
  final Dio dio = createPinnedDio(ref.watch(appConfigProvider));
  dio.interceptors.add(
    AuthInterceptor(
      dio: dio,
      tokenStore: ref.watch(tokenStoreProvider),
      refresher: ref.watch(sessionRefresherProvider),
    ),
  );
  ref.onDispose(dio.close);
  return dio;
});

final Provider<ApiClient> apiClientProvider = Provider<ApiClient>((Ref ref) {
  return ApiClient(ref.watch(dioProvider));
});

final Provider<Connectivity> connectivityProvider = Provider<Connectivity>(
  (Ref ref) => Connectivity(),
);

/// Incremented whenever awarded XP changes (session synced, quest completed,
/// premium redeemed). Feature providers watch it to refetch the player card.
final StateProvider<int> syncRevisionProvider = StateProvider<int>(
  (Ref ref) => 0,
);

final Provider<OfflineQueueStore> offlineQueueProvider =
    Provider<OfflineQueueStore>((Ref ref) => OfflineQueueStore());
