import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/app_config.dart';
import '../../../core/providers.dart';
import '../../../core/sync/sync_service.dart';
import '../../auth/application/auth_controller.dart';
import '../../auth/domain/auth_user.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  Future<void> _confirmSignOut(BuildContext context, WidgetRef ref) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('Sign out?'),
        content: const Text(
          'Pending offline sessions stay on this device until you sign in again.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Sign out'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await ref.read(authControllerProvider.notifier).signOut();
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AuthState auth = ref.watch(authControllerProvider);
    final SyncState sync = ref.watch(syncControllerProvider);
    final AppConfig config = ref.watch(appConfigProvider);
    final AuthUser? user = auth.user;

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          Card(
            child: ListTile(
              leading: const Icon(Icons.person_outline),
              title: Text(user?.displayName ?? 'Hunter'),
              subtitle: Text(
                user == null
                    ? 'Profile loads after the next sync'
                    : '${user.rank}-Rank · Level ${user.level} · '
                          '${user.username == null ? user.id : '@${user.username}'}',
              ),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.cloud_upload_outlined),
              title: Text('Offline queue: ${sync.pendingCount} pending'),
              subtitle: Text(
                sync.lastSyncAt == null
                    ? 'No sync yet'
                    : 'Last sync ${sync.lastSyncAt!.toLocal()}',
              ),
              trailing: TextButton(
                onPressed: sync.syncing
                    ? null
                    : () => ref.read(syncControllerProvider.notifier).flush(),
                child: Text(sync.syncing ? 'Syncing...' : 'Sync now'),
              ),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.dns_outlined),
              title: const Text('Service'),
              subtitle: Text(
                '${config.environment} · ${config.apiBaseUrl.host}\n'
                'Certificate pinning: ${config.strictPinning ? 'strict' : 'system trust'} '
                '(${config.certPins.length} pins)',
              ),
              isThreeLine: true,
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.logout),
              title: const Text('Sign out'),
              onTap: () => _confirmSignOut(context, ref),
            ),
          ),
        ],
      ),
    );
  }
}
