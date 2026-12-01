import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/sync_queue_item.dart';
import '../providers/sync_status_provider.dart';

/// Compact, non-invasive banner displaying offline, syncing, demo, or sync
/// error status from [SyncStatusProvider].
class SyncStatusBanner extends StatelessWidget {
  const SyncStatusBanner({super.key});

  @override
  Widget build(BuildContext context) {
    return Consumer<SyncStatusProvider>(
      builder: (context, sync, _) {
        if (sync.state == AppSyncState.online && sync.pendingCount == 0) {
          return const SizedBox.shrink();
        }

        final (
          Color bg,
          Color fg,
          IconData icon,
          String text,
          bool showRetry,
        ) = switch (sync.state) {
          AppSyncState.offline => (
            Colors.amber.shade100,
            Colors.amber.shade900,
            Icons.cloud_off,
            sync.pendingCount > 0
                ? 'Offline · Showing cached data (${sync.pendingCount} pending)'
                : 'Offline · Showing cached data',
            false,
          ),
          AppSyncState.syncing => (
            Colors.teal.shade50,
            Colors.teal.shade900,
            Icons.sync,
            sync.pendingCount > 0
                ? 'Syncing ${sync.pendingCount} pending changes...'
                : 'Syncing with Firebase...',
            false,
          ),
          AppSyncState.syncError => (
            Colors.red.shade50,
            Colors.red.shade900,
            Icons.sync_problem,
            sync.failedCount > 0
                ? 'Sync error (${sync.failedCount} failed)'
                : 'Sync error · Firebase unreachable',
            true,
          ),
          AppSyncState.demoMode => (
            Colors.amber.shade50,
            Colors.amber.shade900,
            Icons.science_outlined,
            'Demo mode · Local simulation only',
            false,
          ),
          AppSyncState.online => (
            Colors.teal.shade50,
            Colors.teal.shade900,
            Icons.cloud_upload_outlined,
            'Online · ${sync.pendingCount} pending sync',
            true,
          ),
        };

        return Material(
          color: bg,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            child: Row(
              children: [
                if (sync.isSyncing)
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2, color: fg),
                  )
                else
                  Icon(icon, size: 16, color: fg),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    text,
                    style: TextStyle(
                      color: fg,
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                if (showRetry)
                  TextButton(
                    onPressed: sync.syncNow,
                    style: TextButton.styleFrom(
                      foregroundColor: fg,
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    child: const Text('Retry'),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
