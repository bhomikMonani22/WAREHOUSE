// lib/screens/audit/audit_screen.dart
// April stock count — part-first scanning.
// Counts unique serials per part_no. Serial is only for dedup — no GRN link.
// Excel export + session summary sheet.

import 'dart:async';
import 'dart:io';
import 'package:excel/excel.dart' hide Border;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibration/vibration.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../../main.dart';
import '../../models/models.dart';
import '../../services/db_service.dart';
import '../../services/barcode_parser.dart';
import '../../services/device_service.dart';
import '../../services/local_cache_service.dart';

class AuditScreen extends ConsumerStatefulWidget {
  const AuditScreen({super.key});
  @override
  ConsumerState<AuditScreen> createState() => _AuditScreenState();
}

class _AuditScreenState extends ConsumerState<AuditScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {

  // ── State ─────────────────────────────────────────────────
  List<AuditSession>         _sessions      = [];
  AuditSession?              _activeSession;

  // key = part_no, value = Set of unique serials (or fake keys for manuals)
  Map<String, Set<String>>   _counts        = {};

  final Map<String, String>        _partNames     = {};
  final Map<String, List<BinInfo>> _binCache      = {};
  bool                       _loading       = true;

  // Scan debounce
  bool _isProcessing = false;

  // Last scanned
  String?       _lastPartNo;
  String?       _lastPartName;
  List<BinInfo> _lastBins = [];

  // Overlay
  bool   _showDuplicate = false;
  String _dupSerial     = '';
  String _dupPartNo     = '';

  // Flash
  late final AnimationController _flash;
  Color _flashColor = Colors.green;

  // HID scanner
  final FocusNode    _wedgeFocus = FocusNode();
  final StringBuffer _wedgeBuf  = StringBuffer();
  Timer?             _wedgeTimer;

  // Camera
  MobileScannerController? _camera;

  static const _kActiveSessionKey = 'audit_active_session_id';

  int get _totalPieces => _counts.values.fold(0, (s, v) => s + v.length);
  int get _totalParts  => _counts.length;

  @override
  void initState() {
    super.initState();
    _flash = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 120));
    _camera = MobileScannerController(
      detectionSpeed: DetectionSpeed.noDuplicates,
      returnImage: false,
      formats: [
        BarcodeFormat.qrCode,
        BarcodeFormat.code128,
        BarcodeFormat.dataMatrix,
      ],
    );
    WakelockPlus.enable();
    WidgetsBinding.instance.addObserver(this);
    _loadSessions();
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _wedgeFocus.requestFocus());
  }

  @override
  void dispose() {
    WakelockPlus.disable();
    WidgetsBinding.instance.removeObserver(this);
    _flash.dispose();
    _wedgeFocus.dispose();
    _wedgeTimer?.cancel();
    _camera?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _loadSavedSession();
    }
  }

  Future<void> _loadSavedSession() async {
    final prefs   = await SharedPreferences.getInstance();
    final savedId = prefs.getString(_kActiveSessionKey);
    if (savedId == null) return;
    try {
      final sessions = await DbService.fetchAuditSessions();
      final session  = sessions.firstWhere((s) => s.id == savedId);
      if (!mounted) return;
      setState(() => _activeSession = session);
      await _loadCountsForSession(session.id);
    } catch (_) {}
  }

  // ── Load sessions ─────────────────────────────────────────
  Future<void> _loadSessions() async {
    setState(() => _loading = true);
    try {
      final sessions = await DbService.fetchAuditSessions();
      if (!mounted) return;

      final prefs   = await SharedPreferences.getInstance();
      final savedId = prefs.getString(_kActiveSessionKey);

      AuditSession? restored;
      if (savedId != null) {
        try {
          restored = sessions.firstWhere((s) => s.id == savedId);
        } catch (_) {}
      }

      setState(() { _sessions = sessions; _loading = false; });

      if (restored != null) await _selectSession(restored);
    } catch (e) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _selectSession(AuditSession s) async {
    setState(() { _activeSession = s; _loading = true; });
    await _loadCountsForSession(s.id);
    if (!mounted) return;
    setState(() => _loading = false);

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kActiveSessionKey, s.id);
    DeviceService.heartbeat('AUDIT', s.name);
  }

  // ── Load counts from DB into Set-based map ────────────────
  Future<void> _loadCountsForSession(String sessionId) async {
    try {
      final rows = await DbService.fetchAuditCountsRaw(sessionId);
      final map  = <String, Set<String>>{};
      for (final row in rows) {
        final pn     = row['part_no']       as String;
        final serial = row['unique_serial'] as String?;
        map[pn] ??= {};
        map[pn]!.add(serial ?? 'manual_${row['scanned_at']}');
      }
      if (mounted) setState(() => _counts = map);
    } catch (_) {
      // Offline — start with empty counts, local check catches dupes
    }
  }

  // ── HID keyboard scanner ─────────────────────────────────
  void _onKey(KeyEvent event) {
    final isTrigger =
        event.logicalKey.keyId == 0x100070068 ||
        event.logicalKey.keyId == 293 ||
        event.logicalKey.keyId == 294 ||
        event.physicalKey.usbHidUsage == 0x70068;
    if (isTrigger && event is KeyDownEvent) {
      _camera?.start();
      return;
    }
    if (event is! KeyDownEvent) return;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      _flush(); return;
    }
    final ch = event.character;
    if (ch != null && ch.isNotEmpty) {
      _wedgeBuf.write(ch);
      _wedgeTimer?.cancel();
      _wedgeTimer = Timer(const Duration(milliseconds: 220), _flush);
    }
  }

  void _flush() {
    final raw = _wedgeBuf.toString().trim();
    _wedgeBuf.clear();
    _wedgeTimer?.cancel();
    if (raw.length > 3) _onScan(raw);
  }

  // ── Process scan ─────────────────────────────────────────
  Future<void> _onScan(String raw) async {
    if (_isProcessing) return;
    if (_activeSession == null) {
      _showSnack('Select a session first', error: true);
      return;
    }
    _isProcessing = true;
    try {
      final parsed = BarcodeParser.parsePartQr(raw);
      if (parsed == null || !parsed.isValid) {
        _doFlash(Colors.red);
        _vibrate(error: true);
        _showSnack('Not a Hero box barcode', error: true);
        return;
      }

      // Local duplicate check (instant, no DB call)
      if (await _isAlreadyScanned(parsed.uniqueSerial)) {
        setState(() {
          _showDuplicate = true;
          _dupSerial     = parsed.uniqueSerial;
          _dupPartNo     = parsed.partNo;
        });
        _vibrate(error: true);
        return;
      }

      await _commitScan(parsed.partNo, parsed.uniqueSerial);
    } catch (e) {
      if (mounted) _showSnack('Scan error: $e', error: true);
    } finally {
      _isProcessing = false;
    }
  }

  // ── Duplicate check (local-first) ────────────────────────
  Future<bool> _isAlreadyScanned(String? uniqueSerial) async {
    if (uniqueSerial == null) return false;
    for (final serials in _counts.values) {
      if (serials.contains(uniqueSerial)) return true;
    }
    return false;
  }

  // ── Commit a scan ─────────────────────────────────────────
  Future<void> _commitScan(String partNo, String? uniqueSerial) async {
    if (_activeSession == null) return;

    // Look up name (cached locally first, then Supabase)
    String? name = _partNames[partNo] ?? LocalCacheService.getPartName(partNo);
    if (name == null) {
      try {
        name = await DbService.fetchPartName(partNo);
        if (name != null) _partNames[partNo] = name;
      } catch (_) {}
    }

    // Queue audit count for sync
    final label = await DeviceService.getDeviceLabel();
    await LocalCacheService.queueScan('audit_count', {
      'session_id':    _activeSession!.id,
      'part_no':       partNo,
      'part_name':     name,
      'unique_serial': uniqueSerial,
      'device_label':  label,
    });

    // Also try to insert directly if online
    try {
      await DbService.insertAuditCount(
        sessionId:    _activeSession!.id,
        partNo:       partNo,
        partName:     name,
        uniqueSerial: uniqueSerial,
        deviceLabel:  label,
      );
      // Remove from queue since it succeeded
      final pending = LocalCacheService.getAllPendingScans();
      for (final entry in pending.entries) {
        final d = entry.value['data'] as Map?;
        if (entry.value['type'] == 'audit_count' &&
            d?['unique_serial'] == uniqueSerial &&
            d?['part_no'] == partNo &&
            d?['session_id'] == _activeSession!.id) {
          await LocalCacheService.removePendingScan(entry.key);
          break;
        }
      }
    } catch (_) {
      // Offline — stays in queue
    }

    // Look up bins (cached)
    if (!_binCache.containsKey(partNo)) {
      try {
        _binCache[partNo] = await DbService.fetchBinsForPart(partNo);
      } catch (_) {
        _binCache[partNo] = [];
      }
    }

    if (!mounted) return;
    setState(() {
      _counts[partNo] ??= {};
      if (uniqueSerial != null) {
        _counts[partNo]!.add(uniqueSerial);
      } else {
        _counts[partNo]!.add('manual_${DateTime.now().millisecondsSinceEpoch}');
      }
      _lastPartNo    = partNo;
      _lastPartName  = name;
      _lastBins      = _binCache[partNo] ?? [];
      _showDuplicate = false;
    });

    // Persist local count so session list can show it without a network call
    SharedPreferences.getInstance().then(
        (p) => p.setInt('audit_local_count_${_activeSession!.id}', _totalPieces));

    _doFlash(Colors.green);
    _vibrate();
    DeviceService.heartbeat('AUDIT', partNo);
  }

  // ── Excel export ──────────────────────────────────────────
  Future<void> _exportToExcel() async {
    if (_activeSession == null) return;

    // Fetch raw counts
    List<Map<String, dynamic>> rows = [];
    try {
      rows = await DbService.fetchAuditCountsRaw(_activeSession!.id);
    } catch (_) {
      // Offline — build from local _counts
      for (final entry in _counts.entries) {
        final pn = entry.key;
        for (final serial in entry.value) {
          rows.add({
            'part_no':       pn,
            'part_name':     LocalCacheService.getPartName(pn) ?? '',
            'unique_serial': serial.startsWith('manual_') ? null : serial,
            'scanned_at':    DateTime.now().toIso8601String(),
          });
        }
      }
    }

    // Group by part_no — count unique serials
    final grouped = <String, Map<String, dynamic>>{};
    for (final row in rows) {
      final pn = row['part_no'] as String;
      if (!grouped.containsKey(pn)) {
        grouped[pn] = {
          'part_no':   pn,
          'part_name': row['part_name'] ?? LocalCacheService.getPartName(pn) ?? '',
          'count':     0,
        };
      }
      grouped[pn]!['count'] = (grouped[pn]!['count'] as int) + 1;
    }

    if (grouped.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('No data to export')));
      }
      return;
    }

    // Build Excel manually using cell-by-cell approach
    final excel = Excel.createExcel();
    excel.rename('Sheet1', 'Audit Count');
    final sheet = excel['Audit Count'];

    // Write header
    sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 0)).value =
        TextCellValue('Part Number');
    sheet.cell(CellIndex.indexByColumnRow(columnIndex: 1, rowIndex: 0)).value =
        TextCellValue('Description');
    sheet.cell(CellIndex.indexByColumnRow(columnIndex: 2, rowIndex: 0)).value =
        TextCellValue('Physical Count');
    sheet.cell(CellIndex.indexByColumnRow(columnIndex: 3, rowIndex: 0)).value =
        TextCellValue('Bin Location');
    sheet.cell(CellIndex.indexByColumnRow(columnIndex: 4, rowIndex: 0)).value =
        TextCellValue('Session');
    sheet.cell(CellIndex.indexByColumnRow(columnIndex: 5, rowIndex: 0)).value =
        TextCellValue('Exported At');

    // Write data rows
    int rowIndex = 1;
    final exportedAt = DateTime.now().toString().substring(0, 16);
    for (final entry in grouped.values) {
      final pn      = entry['part_no'] as String;
      final binData = LocalCacheService.getBinForPart(pn);
      final binLabel = binData?['label'] as String? ??
          binData?['qr_code'] as String? ?? '';

      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: rowIndex))
          .value = TextCellValue(pn);
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 1, rowIndex: rowIndex))
          .value = TextCellValue(entry['part_name'] as String? ?? '');
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 2, rowIndex: rowIndex))
          .value = IntCellValue(entry['count'] as int);
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 3, rowIndex: rowIndex))
          .value = TextCellValue(binLabel);
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 4, rowIndex: rowIndex))
          .value = TextCellValue(_activeSession!.name);
      sheet.cell(CellIndex.indexByColumnRow(columnIndex: 5, rowIndex: rowIndex))
          .value = TextCellValue(exportedAt);
      rowIndex++;
    }

    // Save file
    final bytes = excel.encode();
    if (bytes == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Failed to generate Excel')));
      }
      return;
    }

    final dir      = await getTemporaryDirectory();
    final fileName = 'Audit_${_activeSession!.name.replaceAll(' ', '_')}_'
        '${DateTime.now().millisecondsSinceEpoch}.xlsx';
    final file = File('${dir.path}/$fileName');
    await file.writeAsBytes(bytes, flush: true);

    await Share.shareXFiles(
      [XFile(file.path)],
      subject: 'Audit — ${_activeSession!.name}',
      text: '${grouped.length} parts, '
          '${grouped.values.fold(0, (s, r) => s + (r['count'] as int))} pieces',
    );
  }

  // ── Session summary bottom sheet ──────────────────────────
  void _showSessionSummary() {
    if (_activeSession == null) return;
    final sorted = _counts.entries.toList()
      ..sort((a, b) => b.value.length.compareTo(a.value.length));

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => DraggableScrollableSheet(
        initialChildSize: 0.75,
        maxChildSize: 0.95,
        minChildSize: 0.4,
        expand: false,
        builder: (_, sc) => Column(children: [
          // Handle
          Padding(padding: const EdgeInsets.only(top: 12, bottom: 8),
            child: Container(width: 40, height: 4,
                decoration: BoxDecoration(color: Colors.black26,
                    borderRadius: BorderRadius.circular(2)))),

          // Header
          Padding(padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(children: [
              Expanded(child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(_activeSession!.name, style: const TextStyle(
                    fontSize: 17, fontWeight: FontWeight.w700)),
                Text('$_totalParts parts · $_totalPieces pieces',
                    style: const TextStyle(fontSize: 13, color: Colors.black54)),
              ])),
            ]),
          ),
          const Divider(height: 20),

          // Table header
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Row(children: [
              Expanded(flex: 3, child: Text('PART NO',
                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700,
                      color: Colors.black45, letterSpacing: 1))),
              Expanded(flex: 4, child: Text('DESCRIPTION',
                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700,
                      color: Colors.black45, letterSpacing: 1))),
              SizedBox(width: 44, child: Text('QTY',
                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700,
                      color: Colors.black45, letterSpacing: 1),
                  textAlign: TextAlign.right)),
            ]),
          ),

          // Data
          Expanded(
            child: ListView.builder(
              controller: sc,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: sorted.length,
              itemBuilder: (_, i) {
                final entry  = sorted[i];
                final pn     = entry.key;
                final cnt    = entry.value.length;
                final name   = _partNames[pn] ??
                    LocalCacheService.getPartName(pn) ?? '—';
                final bin    = LocalCacheService.getBinForPart(pn);
                final binLbl = bin?['label'] as String? ??
                    bin?['qr_code'] as String? ?? '';
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(children: [
                    Expanded(flex: 3, child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text(pn, style: const TextStyle(
                          fontSize: 11, fontFamily: 'monospace',
                          fontWeight: FontWeight.w600)),
                      if (binLbl.isNotEmpty)
                        Text(binLbl, style: TextStyle(
                            fontSize: 10, color: Colors.grey.shade500)),
                    ])),
                    Expanded(flex: 4, child: Text(name,
                        style: const TextStyle(fontSize: 12),
                        maxLines: 2, overflow: TextOverflow.ellipsis)),
                    SizedBox(width: 44, child: Text('$cnt',
                        style: const TextStyle(fontSize: 16,
                            fontWeight: FontWeight.w800),
                        textAlign: TextAlign.right)),
                  ]),
                );
              },
            ),
          ),

          // Buttons
          Padding(
            padding: EdgeInsets.fromLTRB(
                16, 8, 16, MediaQuery.of(ctx).padding.bottom + 16),
            child: Column(children: [
              SizedBox(width: double.infinity, child: ElevatedButton.icon(
                onPressed: () { Navigator.pop(ctx); _exportToExcel(); },
                icon: const Icon(Icons.download_rounded),
                label: const Text('EXPORT EXCEL',
                    style: TextStyle(fontWeight: FontWeight.w700)),
                style: ElevatedButton.styleFrom(
                    backgroundColor: kYellow, foregroundColor: Colors.black,
                    padding: const EdgeInsets.symmetric(vertical: 14)),
              )),
              const SizedBox(height: 8),
              SizedBox(width: double.infinity, child: OutlinedButton.icon(
                onPressed: () async {
                  Navigator.pop(ctx);
                  try {
                    await DbService.closeAuditSession(_activeSession!.id);
                    final prefs = await SharedPreferences.getInstance();
                    await prefs.remove(_kActiveSessionKey);
                    if (mounted) {
                      setState(() { _activeSession = null; _counts = {}; });
                      _loadSessions();
                    }
                  } catch (e) {
                    if (mounted) _showSnack('Failed to close: $e', error: true);
                  }
                },
                icon: const Icon(Icons.lock_outline_rounded),
                label: const Text('CLOSE SESSION',
                    style: TextStyle(fontWeight: FontWeight.w700)),
                style: OutlinedButton.styleFrom(
                    foregroundColor: kError,
                    side: const BorderSide(color: kError),
                    padding: const EdgeInsets.symmetric(vertical: 14)),
              )),
            ]),
          ),
        ]),
      ),
    );
  }

  void _doFlash(Color c) {
    _flashColor = c;
    _flash.forward().then((_) => _flash.reverse());
  }

  void _vibrate({bool error = false}) async {
    final hasVib = await Vibration.hasVibrator();
    if (hasVib == true) {
      Vibration.vibrate(duration: error ? 300 : 80);
    } else {
      HapticFeedback.mediumImpact();
    }
  }

  // ── Manual entry ──────────────────────────────────────────
  void _showManualEntry() async {
    if (_activeSession == null) return;
    final partCtrl = TextEditingController();
    final qtyCtrl  = TextEditingController(text: '1');
    String? resolvedName;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => Padding(
          padding: EdgeInsets.fromLTRB(
              24, 24, 24, MediaQuery.of(ctx).viewInsets.bottom + 32),
          child: Column(mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('QR Damaged — Manual Entry',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            const SizedBox(height: 20),
            TextField(
              controller: partCtrl,
              autofocus: true,
              textCapitalization: TextCapitalization.characters,
              style: const TextStyle(fontFamily: 'monospace',
                  fontWeight: FontWeight.w700, fontSize: 16),
              decoration: const InputDecoration(
                labelText: 'Part Number',
                hintText: 'e.g. 13011AAT000S',
                border: OutlineInputBorder(),
              ),
              onChanged: (val) async {
                final pn = val.trim().toUpperCase();
                if (pn.length >= 8) {
                  final name = LocalCacheService.getPartName(pn) ??
                      await DbService.fetchPartName(pn);
                  if (mounted) setSheet(() => resolvedName = name);
                } else {
                  setSheet(() => resolvedName = null);
                }
              },
            ),
            if (resolvedName != null)
              Padding(
                padding: const EdgeInsets.only(top: 6, left: 4),
                child: Text(resolvedName!,
                    style: const TextStyle(fontSize: 13, color: Colors.black54)),
              ),
            const SizedBox(height: 16),
            TextField(
              controller: qtyCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                  labelText: 'Qty', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 20),
            Row(children: [
              Expanded(child: OutlinedButton(
                onPressed: () => Navigator.pop(ctx),
                style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    side: const BorderSide(color: kError)),
                child: const Text('CANCEL',
                    style: TextStyle(color: kError, fontWeight: FontWeight.w700)),
              )),
              const SizedBox(width: 12),
              Expanded(child: ValueListenableBuilder<TextEditingValue>(
                valueListenable: partCtrl,
                builder: (_, v, __) {
                  final enabled = v.text.trim().isNotEmpty;
                  return ElevatedButton(
                    onPressed: enabled ? () async {
                      final pn  = partCtrl.text.trim().toUpperCase();
                      final qty = int.tryParse(qtyCtrl.text.trim()) ?? 1;
                      Navigator.pop(ctx);
                      for (var i = 0; i < qty; i++) {
                        await _commitScan(pn, null);
                      }
                      _doFlash(Colors.green);
                    } : null,
                    style: ElevatedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        backgroundColor: kSuccess,
                        foregroundColor: Colors.white),
                    child: const Text('CONFIRM',
                        style: TextStyle(fontWeight: FontWeight.w700)),
                  );
                },
              )),
            ]),
          ]),
        ),
      ),
    );
    await Future.delayed(const Duration(milliseconds: 300));
    if (mounted) _camera?.start();
  }

  // ── New session ───────────────────────────────────────────
  void _showNewSession() {
    final ctrl = TextEditingController(text: 'Audit April 2026');
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New Audit Session'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
              labelText: 'Session name', border: OutlineInputBorder()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () async {
              final name = ctrl.text.trim();
              if (name.isEmpty) return;
              Navigator.pop(ctx);
              setState(() => _loading = true);
              try {
                final s = await DbService.createAuditSession(name);
                if (!mounted) return;
                final prefs = await SharedPreferences.getInstance();
                await prefs.setString(_kActiveSessionKey, s.id);
                setState(() {
                  _sessions      = [s, ..._sessions];
                  _activeSession = s;
                  _counts        = {};
                  _loading       = false;
                });
              } catch (e) {
                if (!mounted) return;
                setState(() => _loading = false);
                _showSnack('Failed to create session: $e', error: true);
              }
            },
            style: ElevatedButton.styleFrom(
                backgroundColor: kYellow, foregroundColor: Colors.black),
            child: const Text('CREATE',
                style: TextStyle(fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
  }

  void _showSnack(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: error ? kError : kSuccess,
      duration: const Duration(seconds: 2),
    ));
  }

  // ── Build ─────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return KeyboardListener(
      focusNode: _wedgeFocus,
      onKeyEvent: _onKey,
      child: Stack(children: [
        Scaffold(
          backgroundColor: kBg,
          appBar: AppBar(
            title: GestureDetector(
              onTap: _showSessionSummary,
              child: Row(children: [
                Text(_activeSession?.name ?? 'AUDIT'),
                if (_activeSession != null) ...[
                  const SizedBox(width: 6),
                  const Icon(Icons.expand_more_rounded,
                      size: 18, color: Colors.white54),
                ],
              ]),
            ),
            actions: [
              if (_activeSession != null)
                IconButton(
                    icon: const Icon(Icons.download_rounded),
                    tooltip: 'Export Excel',
                    onPressed: _exportToExcel),
              IconButton(
                  icon: const Icon(Icons.add_circle_outline_rounded),
                  onPressed: _showNewSession),
            ],
          ),
          body: _loading
              ? const Center(child: CircularProgressIndicator(color: kYellow))
              : _activeSession == null
                  ? _buildSessionPicker()
                  : _buildScanUI(),
          floatingActionButton: _activeSession != null
              ? FloatingActionButton(
                  backgroundColor: const Color(0xFFF5C800),
                  child: const Icon(Icons.camera_alt, color: Colors.black),
                  onPressed: () async {
                    await _camera?.start();
                    setState(() {});
                  },
                )
              : null,
        ),

        // Flash
        AnimatedBuilder(
          animation: _flash,
          builder: (_, __) => _flash.value == 0
              ? const SizedBox.shrink()
              : Positioned.fill(
                  child: IgnorePointer(child: Container(
                      color: _flashColor.withValues(
                          alpha: _flash.value * 0.35)))),
        ),

        if (_showDuplicate) _buildDuplicateOverlay(),
      ]),
    );
  }

  // ── Session picker ────────────────────────────────────────
  void _showClosedSessionOptions(AuditSession s) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
            child: Text(s.name,
                style: const TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w700)),
          ),
          ListTile(
            leading: const Icon(Icons.lock_open_rounded, color: Colors.green),
            title: const Text('Reopen Session'),
            onTap: () async {
              Navigator.pop(ctx);
              try {
                await DbService.reopenAuditSession(s.id);
                _loadSessions();
              } catch (e) {
                if (mounted) _showSnack('Failed to reopen: $e', error: true);
              }
            },
          ),
          ListTile(
            leading: const Icon(Icons.delete_outline_rounded, color: Colors.red),
            title: const Text('Delete Session',
                style: TextStyle(color: Colors.red)),
            onTap: () async {
              Navigator.pop(ctx);
              final confirm = await showDialog<bool>(
                context: context,
                builder: (dCtx) => AlertDialog(
                  title: const Text('Delete Session?'),
                  content: Text(
                      'Delete "${s.name}" and all its counts? This cannot be undone.'),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(dCtx, false),
                        child: const Text('Cancel')),
                    ElevatedButton(
                        onPressed: () => Navigator.pop(dCtx, true),
                        style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.red,
                            foregroundColor: Colors.white),
                        child: const Text('Delete')),
                  ],
                ),
              );
              if (confirm == true) {
                try {
                  await DbService.deleteAuditSession(s.id);
                  _loadSessions();
                } catch (e) {
                  if (mounted) _showSnack('Failed to delete: $e', error: true);
                }
              }
            },
          ),
          const SizedBox(height: 8),
        ]),
      ),
    );
  }

  Widget _buildSessionPicker() => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      const Text('SELECT SESSION',
          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700,
              letterSpacing: 1.2, color: Colors.black45)),
      const SizedBox(height: 8),
      ..._sessions.map((s) => _SessionCard(
        s,
        onTap: s.isOpen ? () => _selectSession(s) : null,
        onLongPress: !s.isOpen ? () => _showClosedSessionOptions(s) : null,
      )),
      const SizedBox(height: 16),
      ElevatedButton.icon(
        onPressed: _showNewSession,
        icon: const Icon(Icons.add_rounded),
        label: const Text('New Session',
            style: TextStyle(fontWeight: FontWeight.w700)),
        style: ElevatedButton.styleFrom(
            backgroundColor: kYellow, foregroundColor: Colors.black,
            padding: const EdgeInsets.symmetric(vertical: 14)),
      ),
    ],
  );

  // ── Main scan UI ──────────────────────────────────────────
  Widget _buildScanUI() => Column(children: [
    // Stats bar
    Container(
      color: kDark,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(children: [
        _StatChip(label: 'PARTS',  value: '$_totalParts'),
        const SizedBox(width: 16),
        _StatChip(label: 'PIECES', value: '$_totalPieces'),
        const Spacer(),
        TextButton(
          onPressed: () async {
            try { await DbService.syncPendingScans(); } catch (_) {}
            if (!mounted) return;
            setState(() => _activeSession = null);
            _loadSessions();
          },
          child: const Text('CHANGE SESSION',
              style: TextStyle(color: kYellow, fontSize: 11)),
        ),
      ]),
    ),

    // Camera
    SizedBox(
      height: 180,
      child: MobileScanner(
        controller: _camera!,
        onDetect: (capture) {
          final raw = capture.barcodes.firstOrNull?.rawValue;
          if (raw != null) _onScan(raw);
        },
      ),
    ),

    // Result card
    Expanded(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: _lastPartNo == null
            ? _buildIdleCard()
            : _buildResultCard(),
      ),
    ),

    SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 80),
        child: Row(children: [
          Expanded(child: OutlinedButton.icon(
            onPressed: _showManualEntry,
            icon: const Icon(Icons.keyboard_rounded, size: 18),
            label: const Text('QR DAMAGED?',
                style: TextStyle(fontWeight: FontWeight.w700)),
            style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 14),
                side: const BorderSide(color: Colors.black26)),
          )),
        ]),
      ),
    ),
  ]);

  Widget _buildIdleCard() => Container(
    padding: const EdgeInsets.all(24),
    decoration: BoxDecoration(color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.black12)),
    child: const Column(children: [
      Icon(Icons.qr_code_scanner_rounded, size: 56, color: Colors.black26),
      SizedBox(height: 12),
      Text('Scan a Hero box QR code',
          style: TextStyle(fontSize: 18, color: Colors.black45,
              fontWeight: FontWeight.w500)),
      SizedBox(height: 4),
      Text('Camera above + Honeywell scanner supported',
          style: TextStyle(fontSize: 12, color: Colors.black38)),
    ]),
  );

  Widget _buildResultCard() {
    final count = _counts[_lastPartNo!]?.length ?? 0;
    return Container(
      decoration: BoxDecoration(color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.black12)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // Part header
        Container(
          padding: const EdgeInsets.all(16),
          decoration: const BoxDecoration(
              color: Color(0xFFF5C800),
              borderRadius: BorderRadius.vertical(top: Radius.circular(15))),
          child: Row(children: [
            Expanded(child: Column(
                crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_lastPartNo!,
                  style: const TextStyle(fontSize: 13,
                      fontFamily: 'monospace', fontWeight: FontWeight.w700)),
              if (_lastPartName != null)
                Text(_lastPartName!, style: const TextStyle(
                    fontSize: 16, fontWeight: FontWeight.w600)),
            ])),
          ]),
        ),

        // Count
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
          child: Row(children: [
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('SESSION COUNT',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700,
                      letterSpacing: 1.2, color: Colors.black45)),
              Text('$count',
                  style: const TextStyle(fontSize: 56,
                      fontWeight: FontWeight.w900, color: kDark, height: 1.0)),
              const Text('pieces',
                  style: TextStyle(fontSize: 14, color: Colors.black45)),
            ]),
          ]),
        ),

        const Divider(height: 1),

        // Bin location
        Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Row(children: [
              Text('📦  PUT BACK IN:',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700,
                      letterSpacing: 0.5)),
            ]),
            const SizedBox(height: 10),
            if (_lastBins.isEmpty)
              const Text('No bin assigned',
                  style: TextStyle(fontSize: 14, color: Colors.black38))
            else
              Wrap(spacing: 8, runSpacing: 8,
                  children: _lastBins.map((b) => _BinChip(b)).toList()),
          ]),
        ),
      ]),
    );
  }

  // ── Duplicate overlay ─────────────────────────────────────
  Widget _buildDuplicateOverlay() => Positioned.fill(
    child: Container(
      color: const Color(0xFFEF4444).withValues(alpha: 0.92),
      child: SafeArea(child: Column(
          mainAxisAlignment: MainAxisAlignment.center, children: [
        const Icon(Icons.warning_amber_rounded, color: Colors.white, size: 72),
        const SizedBox(height: 16),
        const Text('ALREADY SCANNED!',
            style: TextStyle(color: Colors.white, fontSize: 28,
                fontWeight: FontWeight.w900)),
        const SizedBox(height: 8),
        const Text('Same box scanned twice?',
            style: TextStyle(color: Colors.white70, fontSize: 16)),
        const SizedBox(height: 8),
        Text('Serial: $_dupSerial',
            style: const TextStyle(color: Colors.white70,
                fontSize: 13, fontFamily: 'monospace')),
        const SizedBox(height: 40),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          SizedBox(width: 160, child: ElevatedButton(
            onPressed: () => setState(() => _showDuplicate = false),
            style: ElevatedButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: const Color(0xFFEF4444),
                padding: const EdgeInsets.symmetric(vertical: 16)),
            child: const Text('CANCEL',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
          )),
          const SizedBox(width: 16),
          SizedBox(width: 160, child: ElevatedButton(
            onPressed: () => _commitScan(_dupPartNo, null),
            style: ElevatedButton.styleFrom(
                backgroundColor: Colors.white24,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 16)),
            child: const Text('COUNT ANYWAY',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
          )),
        ]),
        const SizedBox(height: 16),
        // Clarification note
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 32),
          child: Text(
            'The serial number is only used to detect duplicate boxes.\n'
            'It does not affect GRN or order picking.',
            style: TextStyle(color: Colors.white38, fontSize: 11),
            textAlign: TextAlign.center,
          ),
        ),
      ])),
    ),
  );
}

// ── Small widgets ──────────────────────────────────────────────

class _SessionCard extends StatefulWidget {
  final AuditSession s;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  const _SessionCard(this.s, {this.onTap, this.onLongPress});

  @override
  State<_SessionCard> createState() => _SessionCardState();
}

class _SessionCardState extends State<_SessionCard> {
  int? _localCount;

  @override
  void initState() {
    super.initState();
    _loadLocalCount();
  }

  @override
  void didUpdateWidget(_SessionCard old) {
    super.didUpdateWidget(old);
    if (old.s.id != widget.s.id) _loadLocalCount();
  }

  Future<void> _loadLocalCount() async {
    final prefs = await SharedPreferences.getInstance();
    final v = prefs.getInt('audit_local_count_${widget.s.id}');
    if (v != null && mounted) setState(() => _localCount = v);
  }

  static String _fmtDate(String iso) {
    try {
      final dt = DateTime.parse(iso).toLocal();
      return '${dt.day}/${dt.month}/${dt.year}';
    } catch (_) {
      return iso.length >= 10 ? iso.substring(0, 10) : iso;
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.s;
    final displayPieces = _localCount ?? s.totalPieces;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
              color: s.isOpen
                  ? Colors.green.withValues(alpha: 0.4)
                  : Colors.black12)),
      child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: widget.onTap,
          onLongPress: widget.onLongPress,
          child: Padding(padding: const EdgeInsets.all(14),
              child: Row(children: [
            Container(width: 4, height: 52,
                decoration: BoxDecoration(
                    color: s.isOpen ? Colors.green : Colors.grey,
                    borderRadius: BorderRadius.circular(2))),
            const SizedBox(width: 12),
            Expanded(child: Column(
                crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(s.name, style: const TextStyle(
                  fontSize: 15, fontWeight: FontWeight.w700)),
              Text('${s.partsCounted} parts · $displayPieces pieces',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade600)),
              const SizedBox(height: 2),
              Text(_fmtDate(s.createdAt),
                  style: const TextStyle(fontSize: 11, color: Colors.black38)),
            ])),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                      color: (s.isOpen ? Colors.green : Colors.grey)
                          .withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(20)),
                  child: Text(s.status, style: TextStyle(
                      fontSize: 10, fontWeight: FontWeight.w700,
                      color: s.isOpen ? Colors.green : Colors.grey))),
              if (!s.isOpen) ...[
                const SizedBox(height: 4),
                const Text('long press',
                    style: TextStyle(fontSize: 9, color: Colors.black26)),
              ],
            ]),
          ]))),
    );
  }
}

class _StatChip extends StatelessWidget {
  final String label, value;
  const _StatChip({required this.label, required this.value});
  @override
  Widget build(BuildContext context) => Column(
      crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text(label, style: const TextStyle(fontSize: 10,
        color: Colors.white54, letterSpacing: 1)),
    Text(value, style: const TextStyle(fontSize: 22,
        fontWeight: FontWeight.w800, color: Colors.white)),
  ]);
}

class _BinChip extends StatelessWidget {
  final BinInfo bin;
  const _BinChip(this.bin);

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
    decoration: BoxDecoration(
        color: kYellow.withValues(alpha: 0.15),
        border: Border.all(color: kYellow, width: 1.5),
        borderRadius: BorderRadius.circular(10)),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      Text(bin.displayLabel,
          style: const TextStyle(fontSize: 28,
              fontWeight: FontWeight.w900, color: kDark)),
      if (bin.rack != null)
        Text('Rack ${bin.rack}',
            style: const TextStyle(fontSize: 12, color: Colors.black54)),
    ]),
  );
}
