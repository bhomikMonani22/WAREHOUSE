// lib/services/local_cache_service.dart
// Merged: new bounded/deduped queue + existing GRN/pick/line-progress cache.

import 'package:hive/hive.dart';
import 'package:flutter/foundation.dart';

class LocalCacheService {
  static const _maxQueue = 500;

  static Box get _scans  => Hive.box('pending_scans');
  static Box get _failed => Hive.box('failed_scans');
  static Box get _cache  => Hive.box('local_cache');
  static Box get _grns   => Hive.box('grn_cache');
  static Box get _picks  => Hive.box('pick_cache');
  static Box get _parts  => Hive.box('parts_cache');
  static Box get _bins   => Hive.box('bins_cache');

  // ── Queue (bounded + deduped) ──────────────────────────────
  static Future<void> queueScan(
      String type, Map<String, dynamic> data) async {
    // Hard limit
    if (_scans.length >= _maxQueue) {
      await _scans.delete(_scans.keys.first);
    }
    // Dedup by idempotency key
    final ikey = data['idempotency_key'] as String?
      ?? '${type}_${data['part_no'] ?? ''}_'
         '${data['unique_serial'] ?? data['upi_serial'] ?? data['line_id'] ?? ''}_'
         '${DateTime.now().millisecondsSinceEpoch ~/ 1000}';
    final exists = _scans.values.any((v) =>
      (v as Map?)?['ikey'] == ikey);
    if (exists) return;

    final key = '${type}_${DateTime.now().millisecondsSinceEpoch}';
    await _scans.put(key, {
      'type': type, 'data': data, 'ikey': ikey,
      'attempts': 0,
      'queued_at': DateTime.now().toIso8601String(),
    });
  }

  static Map<String, Map> getAllPendingScans() =>
    Map.fromEntries(_scans.keys.map((k) =>
      MapEntry(k.toString(), Map.from(_scans.get(k) as Map))));

  static Future<void> removePendingScan(String key) async {
    await _scans.delete(key);
  }

  static Future<void> updateScanAttempt(
      String key, int attempts) async {
    final item = _scans.get(key) as Map?;
    if (item == null) return;
    await _scans.put(key, {
      ...Map.from(item),
      'attempts': attempts,
      'last_try': DateTime.now().toIso8601String(),
    });
  }

  static int get pendingCount => _scans.length;

  // ── Failed ─────────────────────────────────────────────────
  static Future<void> markScanFailed(String key, Map item) async {
    await _failed.put(key, {
      ...Map.from(item),
      'failed_at': DateTime.now().toIso8601String(),
    });
    await _scans.delete(key);
    debugPrint('[CRITICAL] Scan permanently failed: $key');
  }

  static int get failedCount => _failed.length;

  static Map<String, Map> getFailedScans() =>
    Map.fromEntries(_failed.keys.map((k) =>
      MapEntry(k.toString(), Map.from(_failed.get(k) as Map))));

  static Future<void> removeFailedScan(String key) async {
    await _failed.delete(key);
  }

  // ── Generic cache ──────────────────────────────────────────
  static Future<void> set(String key, dynamic val) async {
    await _cache.put(key, val);
  }
  static dynamic get(String key) => _cache.get(key);

  // ── GRN cache ──────────────────────────────────────────────
  static Future<void> cacheGrn(
      Map grn, List lines, Map<String, Map> binMap,
      Map<String, String> nameMap) async {
    await _grns.put(grn['id'], {
      'grn': grn, 'lines': lines, 'bins': binMap, 'names': nameMap,
      'cached_at': DateTime.now().millisecondsSinceEpoch,
    });
  }

  static Map? getGrn(String grnId) => _grns.get(grnId) as Map?;

  static List<Map> getAllCachedGrns() {
    return _grns.values
        .map((v) => Map.from(v as Map))
        .where((v) => (v['grn'] as Map)['status'] == 'OPEN')
        .toList()
      ..sort((a, b) {
        final ta = (a['cached_at'] as int?) ?? 0;
        final tb = (b['cached_at'] as int?) ?? 0;
        return tb.compareTo(ta);
      });
  }

  static Future<void> removeGrn(String grnId) => _grns.delete(grnId);

  // ── Pick list cache ────────────────────────────────────────
  static Future<void> cachePickList(
      Map pick, List lines, Map<String, Map> binMap,
      Map<String, String> nameMap) async {
    await _picks.put(pick['id'], {
      'pick': pick, 'lines': lines, 'bins': binMap, 'names': nameMap,
      'cached_at': DateTime.now().millisecondsSinceEpoch,
    });
  }

  static Map? getPickList(String pickId) => _picks.get(pickId) as Map?;

  static List<Map> getAllCachedPickLists() {
    return _picks.values
        .map((v) => Map.from(v as Map))
        .where((v) {
          final status = (v['pick'] as Map)['status'] as String;
          return status == 'OPEN' || status == 'IN_PROGRESS';
        })
        .toList()
      ..sort((a, b) {
        final ta = (a['cached_at'] as int?) ?? 0;
        final tb = (b['cached_at'] as int?) ?? 0;
        return tb.compareTo(ta);
      });
  }

  static Future<void> removePickList(String pickId) =>
      _picks.delete(pickId);

  // ── Local line progress ────────────────────────────────────
  static Future<void> updateLocalLineProgress(
      String lineId, double pickedQty,
      String status, Map scanData) async {
    final box = Hive.box('line_progress');
    final existing = (box.get(lineId) as Map?) ?? {'scans': []};
    final scans = List.from(existing['scans'] as List? ?? []);
    scans.add(scanData);
    await box.put(lineId, {
      'picked_qty': pickedQty, 'status': status, 'scans': scans,
    });
  }

  static Map? getLocalLineProgress(String lineId) =>
      Hive.box('line_progress').get(lineId) as Map?;

  static Future<void> clearLineProgress(String lineId) =>
      Hive.box('line_progress').delete(lineId);

  // ── Parts cache ────────────────────────────────────────────
  static Future<void> cacheParts(List parts) async {
    for (final p in parts) {
      await _parts.put(p['part_no'], p);
    }
  }

  static String? getPartName(String partNo) {
    final p = _parts.get(partNo) as Map?;
    if (p == null) return null;
    for (final col in ['b_parts_name', 'manual_desc',
                       'market_name', 'official_desc']) {
      final v = p[col] as String?;
      if (v != null && v.isNotEmpty) return v;
    }
    return null;
  }

  // ── Bin cache ──────────────────────────────────────────────
  static Future<void> cacheBin(String partNo, Map binData) async {
    await _bins.put(partNo, binData);
  }

  static Map? getBinForPart(String partNo) =>
      _bins.get(partNo) as Map?;
}
