// lib/services/db_service.dart
// All Supabase calls — stock count + GRN
// Project: wqdpvalgkfqyfntalfxd (same as billing app)

import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/models.dart';
import 'local_cache_service.dart';

SupabaseClient get _db  => Supabase.instance.client;
String?        get _uid => _db.auth.currentUser?.id;

// ── Sync result ───────────────────────────────────────────────
class SyncResult {
  final int synced, failed;
  const SyncResult({required this.synced, required this.failed});
}

class DbService {

  // ══ AUTH ════════════════════════════════════════════════════
  static Future<void> signIn(String email, String password) =>
      _db.auth.signInWithPassword(email: email, password: password)
          .then((_) {});
  static Future<void> signOut() => _db.auth.signOut();
  static User? get currentUser => _db.auth.currentUser;

  // ══ SHARED — BIN + PART LOOKUP ══════════════════════════════
  static Future<BinInfo?> fetchBinByQr(String qrCode) async {
    final res = await _db
        .from('warehouse_bins')
        .select('id,qr_code,label,zone,rack,shelf,bin,'
                'primary_part_no,primary_part_name,assigned_part_nos')
        .eq('qr_code', qrCode)
        .eq('is_active', true)
        .maybeSingle();
    return res != null ? BinInfo.fromMap(res) : null;
  }

  static Future<List<BinInfo>> fetchBinsForPart(String partNo) async {
    final primary  = await _db
        .from('warehouse_bins')
        .select('id,qr_code,label,zone,rack,shelf,bin,'
                'primary_part_no,primary_part_name,assigned_part_nos')
        .eq('primary_part_no', partNo)
        .eq('is_active', true);
    final assigned = await _db
        .from('warehouse_bins')
        .select('id,qr_code,label,zone,rack,shelf,bin,'
                'primary_part_no,primary_part_name,assigned_part_nos')
        .contains('assigned_part_nos', [partNo])
        .eq('is_active', true);
    final seen   = <String>{};
    final result = <BinInfo>[];
    for (final r in [...primary as List, ...assigned as List]) {
      final qr = r['qr_code'] as String;
      if (seen.add(qr)) result.add(BinInfo.fromMap(r));
    }
    result.sort((a, b) =>
        (a.primaryPartNo == partNo ? 0 : 1)
            .compareTo(b.primaryPartNo == partNo ? 0 : 1));
    return result;
  }

  static Future<String?> fetchPartName(String partNo) async {
    final res = await _db
        .from('parts_master')
        .select('b_parts_name,manual_desc,market_name,official_desc')
        .eq('part_no', partNo)
        .maybeSingle();
    if (res == null) return null;
    for (final col in ['b_parts_name','manual_desc',
                       'market_name','official_desc']) {
      final v = res[col] as String?;
      if (v != null && v.isNotEmpty) return v;
    }
    return null;
  }

  // ══ STOCK COUNT — SESSIONS ═══════════════════════════════════
  static Future<List<StockSession>> fetchSessions() async {
    final res = await _db
        .from('stock_session_summary')
        .select()
        .order('created_at', ascending: false);
    return res.map((e) => StockSession.fromMap(e)).toList();
  }

  static Future<StockSession> createSession(String name) async {
    final res = await _db.from('stock_sessions').insert({
      'name': name,
      if (_uid != null) 'started_by': _uid,
    }).select().single();
    return StockSession.fromMap(
        {...res, 'bins_counted': 0, 'total_qty': 0});
  }

  static Future<void> closeSession(String id) async {
    await _db.from('stock_sessions').update({
      'status': 'CLOSED',
      if (_uid != null) 'closed_by': _uid,
      'closed_at': DateTime.now().toIso8601String(),
    }).eq('id', id);
  }

  // ══ STOCK COUNT — COUNTS ════════════════════════════════════
  static Future<List<StockCount>> fetchCounts(String sessionId) async {
    final res = await _db
        .from('stock_counts')
        .select()
        .eq('session_id', sessionId)
        .order('scanned_at', ascending: false);
    return res.map((e) => StockCount.fromMap(e)).toList();
  }

  static Future<StockCount> upsertCount({
    required String sessionId,
    required String binQrCode,
    required String binLabel,
    required String partNo,
    required String partName,
    required int    physicalQty,
    String? upiSerial,
    String? notes,
  }) async {
    final res = await _db.from('stock_counts').upsert({
      'session_id':   sessionId,
      'bin_qr_code':  binQrCode,
      'bin_label':    binLabel,
      'part_no':      partNo,
      'part_name':    partName,
      'physical_qty': physicalQty,
      if (_uid != null) 'scanned_by': _uid,
      'scanned_at':   DateTime.now().toIso8601String(),
      'upi_serial':   upiSerial,
      'notes':        notes,
    }, onConflict: 'session_id,bin_qr_code').select().single();
    return StockCount.fromMap(res);
  }

  static Future<void> deleteCount(String id) async =>
      _db.from('stock_counts').delete().eq('id', id);

  static RealtimeChannel subscribeToSession(
      String sessionId, void Function() onUpdate) =>
    _db.channel('sc_$sessionId')
        .onPostgresChanges(
          event:    PostgresChangeEvent.all,
          schema:   'public',
          table:    'stock_counts',
          filter:   PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'session_id', value: sessionId),
          callback: (_) => onUpdate(),
        ).subscribe();

  // ══ GRN — HEADERS ════════════════════════════════════════════
  static Future<List<GrnHeader>> fetchGrns({String? status}) async {
    var q = _db.from('grn_headers').select();
    if (status != null) q = q.eq('status', status);
    final res = await q.order('created_at', ascending: false);
    return res.map((e) => GrnHeader.fromMap(e)).toList();
  }

  static Future<GrnHeader> createGrn({
    required String invoiceNumber,
    String? invoiceDate,
    String? notes,
  }) async {
    final res = await _db.from('grn_headers').insert({
      'invoice_number': invoiceNumber,
      'invoice_date':   invoiceDate,
      'notes':          notes,
      if (_uid != null) 'created_by': _uid,
      'grn_number':     '',
    }).select().single();
    return GrnHeader.fromMap(res);
  }

  static Future<void> closeGrn(String id) async {
    await _db.from('grn_headers').update({
      'status':     'CLOSED',
      'closed_at':  DateTime.now().toIso8601String(),
      if (_uid != null) 'closed_by': _uid,
      'updated_at': DateTime.now().toIso8601String(),
    }).eq('id', id);
  }

  // ══ GRN — LINES ══════════════════════════════════════════════
  static Future<List<GrnLine>> fetchLines(String grnId) async {
    final res = await _db
        .from('grn_lines')
        .select()
        .eq('grn_id', grnId)
        .order('part_no');
    return res.map((e) => GrnLine.fromMap(e)).toList();
  }

  static Future<GrnLine> addLine({
    required String grnId,
    required String partNo,
    String?  partName,
    required double invoicedQty,
  }) async {
    final name = partName ?? await fetchPartName(partNo);
    final res  = await _db.from('grn_lines').insert({
      'grn_id': grnId, 'part_no': partNo,
      'part_name': name, 'invoiced_qty': invoicedQty,
    }).select().single();
    return GrnLine.fromMap(res);
  }

  static Future<void> addLines(
      String grnId, List<Map<String, dynamic>> lines) async {
    final enriched = await Future.wait(lines.map((l) async {
      final name = (l['part_name']?.toString().isNotEmpty == true)
          ? l['part_name']
          : await fetchPartName(l['part_no'] as String);
      return {
        'grn_id':       grnId,
        'part_no':      l['part_no'],
        'part_name':    name,
        'invoiced_qty': l['invoiced_qty'],
      };
    }));
    await _db.from('grn_lines').insert(enriched);
  }

  static Future<void> deleteLine(String lineId) async =>
      _db.from('grn_lines').delete().eq('id', lineId);

  // ══ GRN — MOVEMENTS ══════════════════════════════════════════
  static Future<void> recordMovement({
    required String grnId,
    required String grnLineId,
    required String partNo,
    required double qtyPlaced,
    String? binQrCode,
    String? binLabel,
    String? upiSerial,
    bool    wasBypassed   = false,
    String? bypassReason,
  }) async {
    await _db.from('grn_movements').insert({
      'grn_id':        grnId,
      'grn_line_id':   grnLineId,
      'part_no':       partNo,
      'qty_placed':    qtyPlaced,
      'bin_qr_code':   binQrCode,
      'bin_label':     binLabel,
      'upi_serial':    upiSerial,
      if (_uid != null) 'scanned_by': _uid,
      'was_bypassed':  wasBypassed,
      'bypass_reason': bypassReason,
    });
    // DB trigger sync_grn_line_qty fires automatically
  }

  /// Named alias used by syncPendingScans.
  static Future<void> insertGrnMovement({
    required String grnId,
    required String grnLineId,
    required String partNo,
    required String binQrCode,
    required String binLabel,
    required double qtyPlaced,
    String? upiSerial,
    bool wasManual = false,
  }) =>
      recordMovement(
        grnId:        grnId,
        grnLineId:    grnLineId,
        partNo:       partNo,
        qtyPlaced:    qtyPlaced,
        binQrCode:    binQrCode.isNotEmpty ? binQrCode : null,
        binLabel:     binLabel.isNotEmpty  ? binLabel  : null,
        upiSerial:    upiSerial,
        wasBypassed:  wasManual,
      );

  static RealtimeChannel subscribeToGrnLines(
      String grnId, void Function(List<GrnLine>) onUpdate) =>
    _db.channel('grn_$grnId')
        .onPostgresChanges(
          event:    PostgresChangeEvent.all,
          schema:   'public',
          table:    'grn_lines',
          filter:   PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'grn_id', value: grnId),
          callback: (_) async {
            final lines = await fetchLines(grnId);
            onUpdate(lines);
          },
        ).subscribe();

  // ══ GRN — SERIAL CHECK ═══════════════════════════════════════
  static Future<bool> isSerialAlreadyReceived(
      String grnId, String uniqueSerial) async {
    final res = await _db.from('grn_movements')
        .select('id')
        .eq('grn_id', grnId)
        .eq('upi_serial', uniqueSerial)
        .maybeSingle();
    return res != null;
  }

  // ══ AUDIT ═══════════════════════════════════════════════════
  static Future<List<AuditSession>> fetchAuditSessions() async {
    final res = await _db.from('audit_summary').select()
        .order('created_at', ascending: false);
    return (res as List).map((e) => AuditSession.fromMap(e as Map<String, dynamic>)).toList();
  }

  static Future<AuditSession> createAuditSession(String name) async {
    final res = await _db.from('audit_sessions')
        .insert({'name': name, if (_uid != null) 'created_by': _uid})
        .select().single();
    return AuditSession.fromMap({...res, 'parts_counted': 0, 'total_pieces': 0});
  }

  static Future<void> closeAuditSession(String id) async {
    await _db.from('audit_sessions').update({
      'status': 'CLOSED',
      if (_uid != null) 'closed_by': _uid,
      'closed_at': DateTime.now().toIso8601String(),
    }).eq('id', id);
  }

  static Future<void> reopenAuditSession(String id) async {
    await _db.from('audit_sessions').update({
      'status': 'OPEN',
      'closed_by': null,
      'closed_at': null,
    }).eq('id', id);
  }

  static Future<void> deleteAuditSession(String id) async {
    await _db.from('audit_sessions').delete().eq('id', id);
  }

  /// Returns the most recently closed audit session {id, name, closed_at},
  /// or null if none exists.
  static Future<Map<String, dynamic>?> fetchLatestClosedAuditSession() async {
    final res = await _db
        .from('audit_sessions')
        .select('id,name,closed_at')
        .eq('status', 'CLOSED')
        .order('closed_at', ascending: false)
        .limit(1)
        .maybeSingle();
    return res;
  }

  /// Returns part_no → row count from audit_counts for [sessionId]
  /// filtered to [partNos].
  static Future<Map<String, int>> fetchAuditCountsForParts(
      String sessionId, List<String> partNos) async {
    if (partNos.isEmpty) return {};
    final res = await _db
        .from('audit_counts')
        .select('part_no')
        .eq('session_id', sessionId)
        .inFilter('part_no', partNos);
    final counts = <String, int>{};
    for (final r in res as List) {
      final pn = r['part_no'] as String;
      counts[pn] = (counts[pn] ?? 0) + 1;
    }
    return counts;
  }

  /// Returns [{part_no, name, stock_qty}] for the given part numbers.
  static Future<List<Map<String, dynamic>>> fetchPartsWithStock(
      List<String> partNos) async {
    if (partNos.isEmpty) return [];
    final res = await _db
        .from('parts_master')
        .select('part_no,b_parts_name,manual_desc,market_name,'
                'official_desc,stock_qty')
        .inFilter('part_no', partNos);
    return List<Map<String, dynamic>>.from(res as List);
  }

  static Future<bool> isSerialAlreadyScanned(
      String sessionId, String uniqueSerial) async {
    final res = await _db.from('audit_counts')
        .select('id')
        .eq('session_id', sessionId)
        .eq('unique_serial', uniqueSerial)
        .maybeSingle();
    return res != null;
  }

  static Future<void> insertAuditCount({
    required String sessionId,
    required String partNo,
    String? partName,
    String? uniqueSerial,
    String? deviceLabel,
  }) async {
    await _db.from('audit_counts').insert({
      'session_id':    sessionId,
      'part_no':       partNo,
      'part_name':     partName,
      'unique_serial': uniqueSerial,
      if (_uid != null) 'scanned_by': _uid,
      'device_label':  deviceLabel,
    });
  }

  static Future<Map<String, int>> getAuditCountsForSession(
      String sessionId) async {
    final res = await _db.from('audit_counts')
        .select('part_no')
        .eq('session_id', sessionId);
    final counts = <String, int>{};
    for (final r in res as List) {
      final pn = r['part_no'] as String;
      counts[pn] = (counts[pn] ?? 0) + 1;
    }
    return counts;
  }

  /// Fetches raw audit count rows — used for Excel export and session reload.
  static Future<List<Map<String, dynamic>>> fetchAuditCountsRaw(
      String sessionId) async {
    try {
      final res = await _db
          .from('audit_counts')
          .select('part_no,part_name,unique_serial,scanned_at,device_label')
          .eq('session_id', sessionId)
          .order('part_no');
      return List<Map<String, dynamic>>.from(res as List);
    } catch (_) {
      // Offline fallback — read from pending queue
      final pending = LocalCacheService.getAllPendingScans();
      return pending.values
          .where((v) =>
              v['type'] == 'audit_count' &&
              v['data']['session_id'] == sessionId)
          .map((v) => Map<String, dynamic>.from(v['data'] as Map))
          .toList();
    }
  }

  // ══ PICK LISTS ═══════════════════════════════════════════════
  static Future<List<PickList>> fetchPickLists() async {
    final res = await _db.from('pick_lists').select()
        .neq('status', 'DONE').neq('status', 'CANCELLED')
        .order('created_at', ascending: false);
    return (res as List).map((e) => PickList.fromMap(e as Map<String, dynamic>)).toList();
  }

  static Future<List<PickListLine>> fetchPickListLines(
      String pickListId) async {
    final res = await _db.from('pick_list_lines').select()
        .eq('pick_list_id', pickListId)
        .order('status');
    return (res as List).map((e) => PickListLine.fromMap(e as Map<String, dynamic>)).toList();
  }

  static Future<void> claimPickList(
      String pickListId, String deviceLabel) async {
    await _db.from('pick_lists').update({
      'status': 'IN_PROGRESS',
    }).eq('id', pickListId);
  }

  static Future<void> insertPickScan({
    required String pickListId,
    required String lineId,
    required String partNo,
    String? uniqueSerial,
    double qty = 1,
    bool wasManual = false,
    String? manualReason,
    String? deviceLabel,
  }) async {
    await _db.from('pick_list_scans').insert({
      'pick_list_id':  pickListId,
      'line_id':       lineId,
      'part_no':       partNo,
      'unique_serial': uniqueSerial,
      'qty':           qty,
      'was_manual':    wasManual,
      'manual_reason': manualReason,
      if (_uid != null) 'scanned_by': _uid,
      'device_label':  deviceLabel,
    });
  }

  static Future<void> completePickList(String pickListId) async {
    await _db.from('pick_lists').update({
      'status': 'DONE', 'updated_at': DateTime.now().toIso8601String(),
    }).eq('id', pickListId);
  }

  static RealtimeChannel subscribeToPickLines(
      String pickListId, void Function(List<PickListLine>) onUpdate) =>
    _db.channel('pick_$pickListId')
        .onPostgresChanges(
          event:  PostgresChangeEvent.all,
          schema: 'public',
          table:  'pick_list_lines',
          filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'pick_list_id', value: pickListId),
          callback: (_) async {
            final lines = await fetchPickListLines(pickListId);
            onUpdate(lines);
          },
        ).subscribe();

  // ══ DEVICE SESSIONS ══════════════════════════════════════════
  static Future<List<DeviceSession>> fetchDeviceSessions() async {
    final cutoff = DateTime.now().subtract(const Duration(hours: 12));
    final res = await _db.from('device_sessions').select()
        .gte('last_seen_at', cutoff.toIso8601String())
        .order('last_seen_at', ascending: false);
    return (res as List).map((e) => DeviceSession.fromMap(e as Map<String, dynamic>)).toList();
  }

  // ══ OPEN COUNT BADGES ════════════════════════════════════════
  static Future<int> countOpenGrns() async {
    final res = await _db.from('grn_headers')
        .select('id').eq('status', 'OPEN');
    return (res as List).length;
  }

  static Future<int> countOpenPickLists() async {
    final res = await _db.from('pick_lists').select('id')
        .or('status.eq.OPEN,status.eq.IN_PROGRESS');
    return (res as List).length;
  }

  // ══ OFFLINE — DOWNLOAD & CACHE ═══════════════════════════════

  /// Downloads a complete GRN with all supporting data in one go.
  /// Call this when picker taps a GRN. After this, everything works offline.
  static Future<void> downloadAndCacheGrn(String grnId) async {
    // 1. Fetch GRN header
    final grn = await _db.from('grn_headers')
        .select().eq('id', grnId).single();

    // 2. Fetch all lines
    final lines = await _db.from('grn_lines')
        .select().eq('grn_id', grnId).order('created_at');

    // 3. Unique part numbers
    final partNos = (lines as List)
        .map((l) => l['part_no'] as String)
        .toSet()
        .toList();

    // 4. Bin locations
    final binRows = await _db
        .from('warehouse_bins')
        .select('qr_code,label,zone,rack,shelf,bin,primary_part_no,assigned_part_nos')
        .inFilter('primary_part_no', partNos)
        .eq('is_active', true);

    // 5. Part names
    final partRows = await _db
        .from('parts_master')
        .select('part_no,b_parts_name,manual_desc,market_name,official_desc')
        .inFilter('part_no', partNos);

    // 6. Build lookup maps
    final binMap = <String, Map>{};
    for (final b in binRows as List) {
      final pn = b['primary_part_no'] as String?;
      if (pn != null) binMap[pn] = Map.from(b);
      for (final ap in (b['assigned_part_nos'] as List?) ?? []) {
        if (!binMap.containsKey(ap)) binMap[ap as String] = Map.from(b);
      }
    }

    final nameMap = <String, String>{};
    for (final p in partRows as List) {
      final pn = p['part_no'] as String;
      for (final col in ['b_parts_name', 'manual_desc', 'market_name', 'official_desc']) {
        final v = p[col] as String?;
        if (v != null && v.isNotEmpty) { nameMap[pn] = v; break; }
      }
    }

    // 7. Cache everything locally
    await LocalCacheService.cacheGrn(
        Map.from(grn), List.from(lines), binMap, nameMap);
  }

  /// Downloads a complete pick list with all supporting data.
  static Future<void> downloadAndCachePickList(String pickListId) async {
    final pick = await _db.from('pick_lists')
        .select().eq('id', pickListId).single();

    final lines = await _db.from('pick_list_lines')
        .select().eq('pick_list_id', pickListId).order('status');

    final partNos = (lines as List)
        .map((l) => l['part_no'] as String)
        .toSet()
        .toList();

    final binRows = await _db
        .from('warehouse_bins')
        .select('qr_code,label,zone,rack,shelf,bin,primary_part_no,assigned_part_nos')
        .inFilter('primary_part_no', partNos)
        .eq('is_active', true);

    final partRows = await _db
        .from('parts_master')
        .select('part_no,b_parts_name,manual_desc,market_name,official_desc')
        .inFilter('part_no', partNos);

    final binMap = <String, Map>{};
    for (final b in binRows as List) {
      final pn = b['primary_part_no'] as String?;
      if (pn != null) binMap[pn] = Map.from(b);
      for (final ap in (b['assigned_part_nos'] as List?) ?? []) {
        if (!binMap.containsKey(ap)) binMap[ap as String] = Map.from(b);
      }
    }

    final nameMap = <String, String>{};
    for (final p in partRows as List) {
      final pn = p['part_no'] as String;
      for (final col in ['b_parts_name', 'manual_desc', 'market_name', 'official_desc']) {
        final v = p[col] as String?;
        if (v != null && v.isNotEmpty) { nameMap[pn] = v; break; }
      }
    }

    await LocalCacheService.cachePickList(
        Map.from(pick), List.from(lines), binMap, nameMap);
  }

  // ══ OFFLINE — SYNC PENDING SCANS ═════════════════════════════

  /// Pushes all queued offline scans to Supabase.
  static Future<SyncResult> syncPendingScans() async {
    final pending = LocalCacheService.getAllPendingScans();
    int synced = 0, failed = 0;
    for (final entry in pending.entries) {
      try {
        final type = entry.value['type'] as String;
        final data = Map<String, dynamic>.from(entry.value['data'] as Map);
        switch (type) {
          case 'audit_count':
            await insertAuditCount(
              sessionId:    data['session_id'],
              partNo:       data['part_no'],
              partName:     data['part_name'],
              uniqueSerial: data['unique_serial'],
              deviceLabel:  data['device_label'],
            );
          case 'pick_scan':
            await insertPickScan(
              pickListId:   data['pick_list_id'],
              lineId:       data['line_id'],
              partNo:       data['part_no'],
              uniqueSerial: data['unique_serial'],
              qty:          (data['qty'] as num).toDouble(),
              wasManual:    data['was_manual'] as bool? ?? false,
              deviceLabel:  data['device_label'],
            );
          case 'grn_movement':
            await insertGrnMovement(
              grnId:      data['grn_id'],
              grnLineId:  data['grn_line_id'],
              partNo:     data['part_no'],
              binQrCode:  data['bin_qr_code'] as String? ?? '',
              binLabel:   data['bin_label']   as String? ?? '',
              qtyPlaced:  (data['qty_placed'] as num).toDouble(),
              upiSerial:  data['upi_serial'],
              wasManual:  data['was_manual'] as bool? ?? false,
            );
        }
        await LocalCacheService.removePendingScan(entry.key);
        synced++;
      } catch (_) {
        failed++;
      }
    }
    return SyncResult(synced: synced, failed: failed);
  }
}
