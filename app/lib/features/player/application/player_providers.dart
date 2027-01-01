import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../domain/player_card.dart';

/// Player card always comes from the database (never from the JWT premium
/// claim). It refetches whenever XP or premium state changes.
final playerCardProvider = FutureProvider.autoDispose<PlayerCard>((Ref ref) async {
  ref.watch(syncRevisionProvider);
  final ApiClient api = ref.watch(apiClientProvider);
  final Map<String, dynamic> json = await api.getJson('/v1/player/card');
  return PlayerCard.fromJson(json);
});
