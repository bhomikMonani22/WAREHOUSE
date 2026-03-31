// lib/services/sync_manager.dart
// Auto-syncs pending scans every 10 minutes and on WiFi reconnect.

import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'db_service.dart';
import 'local_cache_service.dart';

class SyncManager {
  static Timer? _timer;
  static bool _isSyncing = false;

  /// Call once at app start (after Hive boxes are open).
  static void start() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(minutes: 10), (_) => _autoSync());

    // Also sync when connectivity returns
    Connectivity().onConnectivityChanged.listen((results) {
      final hasConnection =
          results.any((r) => r != ConnectivityResult.none);
      if (hasConnection) {
        Future.delayed(const Duration(seconds: 3), _autoSync);
      }
    });
  }

  static void stop() => _timer?.cancel();

  static Future<void> _autoSync() async {
    if (_isSyncing) return;
    final results = await Connectivity().checkConnectivity();
    final hasConnection =
        results.isNotEmpty && results.any((r) => r != ConnectivityResult.none);
    if (!hasConnection) return;

    _isSyncing = true;
    try {
      // 1. Push all pending scans
      await DbService.syncPendingScans();

      // 2. Pull fresh GRN line statuses
      for (final cached in LocalCacheService.getAllCachedGrns()) {
        final grnId = (cached['grn'] as Map)['id'] as String;
        try {
          final freshLines = await DbService.fetchLines(grnId);
          final existing = LocalCacheService.getGrn(grnId);
          if (existing != null) {
            await LocalCacheService.cacheGrn(
              Map.from(existing['grn'] as Map),
              freshLines.map((l) => {
                'id': l.id,
                'grn_id': l.grnId,
                'part_no': l.partNo,
                'part_name': l.partName,
                'invoiced_qty': l.invoicedQty,
                'received_qty': l.receivedQty,
                'status': l.status,
              }).toList(),
              Map<String, Map>.from(existing['bins'] as Map),
              Map<String, String>.from(existing['names'] as Map),
            );
          }
        } catch (_) {}
      }

      // 3. Pull fresh pick list line statuses
      for (final cached in LocalCacheService.getAllCachedPickLists()) {
        final pickId = (cached['pick'] as Map)['id'] as String;
        try {
          final freshLines = await DbService.fetchPickListLines(pickId);
          final existing = LocalCacheService.getPickList(pickId);
          if (existing != null) {
            await LocalCacheService.cachePickList(
              Map.from(existing['pick'] as Map),
              freshLines.map((l) => {
                'id': l.id,
                'pick_list_id': l.pickListId,
                'part_no': l.partNo,
                'part_name': l.partName,
                'bin_location': l.binLocation,
                'order_qty': l.orderQty,
                'picked_qty': l.pickedQty,
                'status': l.status,
              }).toList(),
              Map<String, Map>.from(existing['bins'] as Map),
              Map<String, String>.from(existing['names'] as Map),
            );
          }
        } catch (_) {}
      }

      _onSyncComplete?.call();
    } finally {
      _isSyncing = false;
    }
  }

  // Optional callback so screens can refresh after sync
  static VoidCallback? _onSyncComplete;
  static void setOnSyncComplete(VoidCallback cb) => _onSyncComplete = cb;

  /// Force a sync right now (e.g. banner tap). Returns sync result.
  static Future<SyncResult> forceSyncNow() async {
    if (_isSyncing) return const SyncResult(synced: 0, failed: 0);
    _isSyncing = true;
    try {
      return await DbService.syncPendingScans();
    } finally {
      _isSyncing = false;
      _onSyncComplete?.call();
    }
  }

  static bool get isSyncing => _isSyncing;
}
