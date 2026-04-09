// lib/services/sync_manager.dart
// Bounded, backoff-aware sync with starvation prevention.

import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'local_cache_service.dart';
import 'db_service.dart';

class SyncResult {
  final int synced, failed;
  const SyncResult({required this.synced, required this.failed});
}

class SyncManager {
  static bool _isSyncing = false;
  static int  _offset    = 0;
  static Timer? _timer;

  /// Called after each successful sync batch. Screens set this to refresh UI.
  static VoidCallback? onSyncComplete;

  /// Backward-compat shim for existing screens.
  static void setOnSyncComplete(VoidCallback cb) => onSyncComplete = cb;

  static void start() {
    _timer?.cancel();
    _timer = Timer.periodic(
      const Duration(minutes: 10), (_) => _doSync());
    Connectivity().onConnectivityChanged.listen((results) {
      final hasConn = results.any((r) => r != ConnectivityResult.none);
      if (hasConn) {
        Future.delayed(const Duration(seconds: 3), _doSync);
      }
    });
  }

  static void stop() => _timer?.cancel();

  static Future<SyncResult> forceSyncNow() => _doSync();

  static Future<SyncResult> _doSync() async {
    if (_isSyncing) return const SyncResult(synced: 0, failed: 0);
    final results = await Connectivity().checkConnectivity();
    final hasConn = results.any((r) => r != ConnectivityResult.none);
    if (!hasConn) return const SyncResult(synced: 0, failed: 0);

    _isSyncing = true;
    int synced = 0, failed = 0;
    const batchSize = 10;

    try {
      final pending = LocalCacheService.getAllPendingScans();
      if (pending.isEmpty) return const SyncResult(synced: 0, failed: 0);

      // Sort oldest first, then rotate offset to prevent starvation
      final all = pending.entries.toList()
        ..sort((a, b) {
          final ta = (a.value['queued_at'] as String?) ?? '';
          final tb = (b.value['queued_at'] as String?) ?? '';
          return ta.compareTo(tb);
        });
      _offset = (_offset + 1) % all.length.clamp(1, 999);
      final batch = [
        ...all.skip(_offset),
        ...all.take(_offset),
      ].take(batchSize).toList();

      for (final entry in batch) {
        final item     = entry.value;
        final attempts = (item['attempts'] as int?) ?? 0;

        // Exponential backoff
        if (attempts > 0) {
          final lastTry = item['last_try'] as String?;
          if (lastTry != null) {
            final elapsed = DateTime.now()
              .difference(DateTime.parse(lastTry)).inMinutes;
            final wait = [0, 1, 2, 4, 8, 15][attempts.clamp(0, 5)];
            if (elapsed < wait) continue;
          }
        }

        // Permanently failed after 5 attempts
        if (attempts >= 5) {
          await LocalCacheService.markScanFailed(entry.key, item);
          continue;
        }

        try {
          final type = item['type'] as String;
          final data = Map<String, dynamic>.from(item['data'] as Map);
          await DbService.syncItem(type, data);
          await LocalCacheService.removePendingScan(entry.key);
          synced++;
        } catch (e) {
          debugPrint('[Sync] Failed ${entry.key}: $e');
          await LocalCacheService.updateScanAttempt(
            entry.key, attempts + 1);
          failed++;
        }
      }

      if (synced > 0) onSyncComplete?.call();
    } finally {
      _isSyncing = false;
    }

    return SyncResult(synced: synced, failed: failed);
  }

  static bool get isSyncing => _isSyncing;
}
