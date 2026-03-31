// lib/screens/grn/grn_picker_screen.dart
// IN flow: picker receives delivery boxes.
// GRN created by biller. Picker taps a GRN → full data downloaded once →
// all scanning runs against local Hive cache → results sync at end / on WiFi.

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:vibration/vibration.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../../main.dart';
import '../../models/models.dart';
import '../../services/db_service.dart';
import '../../services/barcode_parser.dart';
import '../../services/device_service.dart';
import '../../services/local_cache_service.dart';
import '../../services/sync_manager.dart';

class GrnPickerScreen extends ConsumerStatefulWidget {
  const GrnPickerScreen({super.key});
  @override
  ConsumerState<GrnPickerScreen> createState() => _GrnPickerScreenState();
}

class _GrnPickerScreenState extends ConsumerState<GrnPickerScreen>
    with SingleTickerProviderStateMixin {

  // ── Navigation state ──────────────────────────────────────
  List<GrnHeader> _grns    = [];
  GrnHeader?      _activeGrn;

  // Lines + local progress
  List<GrnLine>           _lines        = [];
  Map<String, double>     _localProgress = {};
  Set<String>             _receivedSerials = {};
  Map<String, Map>        _binMap       = {};
  Map<String, String>     _nameMap      = {};
  int?                    _lastSynced;

  GrnLine?        _activeLine;
  bool _loading     = true;
  bool _isOffline   = false;

  // Last scanned part (held until bin confirmed)
  ParsedPartBarcode? _lastPart;
  String?            _expectedBin;
  bool               _binConfirmed = false;

  // Flash
  late final AnimationController _flash;
  Color _flashColor = Colors.green;

  // HID scanner
  final FocusNode    _wedgeFocus = FocusNode();
  final StringBuffer _wedgeBuf  = StringBuffer();
  Timer?             _wedgeTimer;

  // Camera
  MobileScannerController? _camera;

  // Overlay flags
  bool   _showOverflow  = false;
  bool   _showWrongBin  = false;
  bool   _showDuplicate = false;
  bool   _wrongPartAlert = false;
  String _scannedBin    = '';
  String _dupSerial     = '';
  String _wrongPartNo   = '';
  String _wrongPartName = '';

  @override
  void initState() {
    super.initState();
    WakelockPlus.enable();
    _flash = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 120));
    _camera = MobileScannerController(
        detectionSpeed: DetectionSpeed.noDuplicates, returnImage: false);
    _loadGrns();
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _wedgeFocus.requestFocus());
    SyncManager.setOnSyncComplete(() {
      if (mounted) _reloadFromCache();
    });
  }

  @override
  void dispose() {
    WakelockPlus.disable();
    _flash.dispose();
    _wedgeFocus.dispose();
    _wedgeTimer?.cancel();
    _camera?.dispose();
    super.dispose();
  }

  // ── Load GRN list (cache-first) ───────────────────────────
  Future<void> _loadGrns() async {
    // Show cached GRNs immediately
    final cached = LocalCacheService.getAllCachedGrns();
    if (cached.isNotEmpty) {
      final headers = cached
          .map((c) => GrnHeader.fromMap(
              Map<String, dynamic>.from(c['grn'] as Map)))
          .toList();
      if (mounted) setState(() { _grns = headers; _loading = false; });
    } else {
      if (mounted) setState(() => _loading = true);
    }

    // Refresh from Supabase in background
    try {
      final fresh = await DbService.fetchGrns(status: 'OPEN');
      if (mounted) setState(() { _grns = fresh; _loading = false; });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  // ── Open a GRN (download + cache) ─────────────────────────
  Future<void> _openGrn(GrnHeader grn) async {
    setState(() { _activeGrn = grn; _loading = true; });

    bool useCache = false;
    try {
      await DbService.downloadAndCacheGrn(grn.id);
    } catch (_) {
      if (LocalCacheService.getGrn(grn.id) == null) {
        setState(() { _activeGrn = null; _loading = false; });
        _showSnack('No internet and no cached data for this GRN', error: true);
        return;
      }
      useCache = true;
    }

    _loadFromCache();
    setState(() { _loading = false; _isOffline = useCache; });
    if (useCache) _showSnack('Using offline cached data');
    DeviceService.heartbeat('GRN', grn.grnNumber);
  }

  // ── Populate state from Hive cache ────────────────────────
  void _loadFromCache() {
    if (_activeGrn == null) return;
    final cached = LocalCacheService.getGrn(_activeGrn!.id);
    if (cached == null) return;

    final rawLines = List<Map>.from(cached['lines'] as List);
    _lines = rawLines
        .map((m) => GrnLine.fromMap(Map<String, dynamic>.from(m)))
        .toList();

    _binMap = {};
    (cached['bins'] as Map).forEach((k, v) => _binMap[k as String] = v as Map);

    _nameMap = {};
    (cached['names'] as Map).forEach((k, v) => _nameMap[k as String] = v as String);

    _lastSynced = cached['last_synced'] as int? ?? cached['cached_at'] as int?;

    // Restore local progress from Hive line_progress box
    _localProgress.clear();
    for (final line in _lines) {
      final p = LocalCacheService.getLocalLineProgress(line.id);
      if (p != null) {
        _localProgress[line.id] =
            (p['picked_qty'] as num?)?.toDouble() ?? line.receivedQty;
      }
    }

    // Populate received serials from pending scan queue
    _receivedSerials.clear();
    final pending = LocalCacheService.getAllPendingScans();
    for (final scan in pending.values) {
      if (scan['type'] == 'grn_movement') {
        final d = scan['data'] as Map;
        if (d['grn_id'] == _activeGrn!.id) {
          final serial = d['upi_serial'] as String?;
          if (serial != null) _receivedSerials.add(serial);
        }
      }
    }
  }

  // ── Reload after auto-sync ────────────────────────────────
  void _reloadFromCache() {
    if (_activeGrn == null || !mounted) return;
    _loadFromCache();
    setState(() {
      if (_activeLine != null) {
        _activeLine = _effectiveLines
            .where((l) => l.id == _activeLine!.id)
            .firstOrNull;
      }
    });
  }

  // ── Effective lines (cache + local progress overlay) ──────
  List<GrnLine> get _effectiveLines => _lines.map((line) {
    final localQty = _localProgress[line.id];
    final partName = line.partName ?? _nameMap[line.partNo];
    if (localQty == null) {
      return partName == line.partName
          ? line
          : GrnLine(
              id: line.id, grnId: line.grnId, partNo: line.partNo,
              partName: partName, invoicedQty: line.invoicedQty,
              receivedQty: line.receivedQty, status: line.status);
    }
    final newStatus = localQty >= line.invoicedQty
        ? 'COMPLETE'
        : localQty > 0 ? 'PARTIAL' : 'PENDING';
    return GrnLine(
      id: line.id, grnId: line.grnId, partNo: line.partNo,
      partName: partName, invoicedQty: line.invoicedQty,
      receivedQty: localQty, status: newStatus,
    );
  }).toList();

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
    if (raw.length > 3) _handleScan(raw);
  }

  // ── Scan router ───────────────────────────────────────────
  void _handleScan(String raw) {
    final result = BarcodeParser.parseAuto(raw);
    if (result is ParsedBinBarcode) {
      _handleBinScan(result);
    } else if (result is ParsedPartBarcode) {
      _handlePartScan(result);
    }
  }

  // ── Bin scan — confirm location, then commit pending part ─
  Future<void> _handleBinScan(ParsedBinBarcode bin) async {
    final expected = _expectedBin?.toUpperCase() ?? '';
    final scanned  = bin.binCode.toUpperCase();

    if (expected.isNotEmpty && expected != scanned) {
      setState(() { _showWrongBin = true; _scannedBin = scanned; });
      _vibrate(error: true);
      return;
    }

    setState(() { _binConfirmed = true; _showWrongBin = false; });
    _doFlash(Colors.green);
    _vibrate();

    // Commit the pending part scan (bin is now confirmed)
    if (_lastPart != null && _activeLine != null && !_showDuplicate) {
      final effectiveLine = _effectiveLines
          .where((l) => l.id == _activeLine!.id)
          .firstOrNull ?? _activeLine!;
      await _commitReceive(
          effectiveLine, _lastPart!.partNo, _lastPart!.uniqueSerial,
          bin.binCode, _expectedBin);
    }
  }

  // ── Part scan — validate, look up bin, wait for bin confirm ─
  Future<void> _handlePartScan(ParsedPartBarcode part) async {
    if (_activeGrn == null) return;

    // Local serial duplicate check
    if (_receivedSerials.contains(part.uniqueSerial)) {
      final line = _effectiveLines
          .where((l) => l.partNo.toUpperCase() == part.partNo.toUpperCase())
          .firstOrNull;
      setState(() {
        _showDuplicate = true;
        _dupSerial     = part.uniqueSerial;
        _activeLine    = line;
        _lastPart      = part;
      });
      _vibrate(error: true);
      return;
    }

    // Find matching line
    final line = _effectiveLines
        .where((l) => l.partNo.toUpperCase() == part.partNo.toUpperCase())
        .firstOrNull;

    if (line == null) {
      final name = await DbService.fetchPartName(part.partNo) ?? part.partNo;
      if (!mounted) return;
      setState(() {
        _wrongPartAlert = true;
        _wrongPartNo    = part.partNo;
        _wrongPartName  = name;
      });
      HapticFeedback.vibrate();
      return;
    }

    // Overflow check using effective qty
    final effectiveReceived = _localProgress[line.id] ?? line.receivedQty;
    if (effectiveReceived + 1 > line.invoicedQty) {
      setState(() { _showOverflow = true; _activeLine = line; _lastPart = part; });
      _vibrate(error: true);
      return;
    }

    // Look up bin from cache
    final binData = _binMap[part.partNo] ?? _binMap[part.partNo.toUpperCase()];
    final binLabel = binData?['label'] as String? ?? binData?['qr_code'] as String?;

    setState(() {
      _activeLine   = line;
      _lastPart     = part;
      _expectedBin  = binLabel;
      _binConfirmed = false;
    });

    // No bin assigned → commit immediately
    if (_expectedBin == null) {
      await _commitReceive(line, part.partNo, part.uniqueSerial, null, null);
    } else {
      _showSnack('Now scan the bin: $_expectedBin');
    }
  }

  // ── Commit — update local cache + queue for sync ─────────
  Future<void> _commitReceive(GrnLine line, String partNo,
      String? uniqueSerial, String? binQr, String? binLabel,
      {bool forceAdd = false}) async {
    final currentQty = _localProgress[line.id] ?? line.receivedQty;
    final newQty     = currentQty + 1;
    final newStatus  = newQty >= line.invoicedQty
        ? 'COMPLETE' : newQty > 0 ? 'PARTIAL' : 'PENDING';

    // 1. Update local progress immediately
    await LocalCacheService.updateLocalLineProgress(line.id, newQty, newStatus, {
      'part_no': partNo, 'unique_serial': uniqueSerial,
      'ts': DateTime.now().toIso8601String(),
    });

    // 2. Track serial locally for dupe detection
    if (uniqueSerial != null) _receivedSerials.add(uniqueSerial);

    // 3. Queue for Supabase sync
    await LocalCacheService.queueScan('grn_movement', {
      'grn_id':      _activeGrn!.id,
      'grn_line_id': line.id,
      'part_no':     partNo,
      'bin_qr_code': binQr ?? '',
      'bin_label':   binLabel ?? _expectedBin ?? '',
      'qty_placed':  1.0,
      'upi_serial':  uniqueSerial,
      'was_manual':  forceAdd,
    });

    // 4. Update UI from local state — no Supabase call
    final partName = line.partName ?? _nameMap[line.partNo];
    setState(() {
      _showOverflow  = false;
      _showDuplicate = false;
      _binConfirmed  = false;
      _localProgress[line.id] = newQty;
      _lastPart = null;
      _activeLine = GrnLine(
        id: line.id, grnId: line.grnId, partNo: line.partNo,
        partName: partName, invoicedQty: line.invoicedQty,
        receivedQty: newQty, status: newStatus,
      );
    });

    _doFlash(Colors.green);
    _vibrate();
    DeviceService.heartbeat('GRN', partNo);
  }

  // ── Manual entry (damaged QR) ─────────────────────────────
  void _showManualDialog() {
    if (_activeGrn == null) return;
    final partCtrl = TextEditingController();
    final qtyCtrl  = TextEditingController(text: '1');
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => Padding(
        padding: EdgeInsets.fromLTRB(
            24, 24, 24, MediaQuery.of(context).viewInsets.bottom + 24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('QR Damaged — Enter Manually',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 16),
          TextField(controller: partCtrl, autofocus: true,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(
                  labelText: 'Part Number', border: OutlineInputBorder())),
          const SizedBox(height: 10),
          TextField(controller: qtyCtrl, keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                  labelText: 'Qty', border: OutlineInputBorder())),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: OutlinedButton(
              onPressed: () => Navigator.pop(context),
              style: OutlinedButton.styleFrom(
                  side: const BorderSide(color: kError)),
              child: const Text('CANCEL',
                  style: TextStyle(color: kError, fontWeight: FontWeight.w700)),
            )),
            const SizedBox(width: 12),
            Expanded(child: ElevatedButton(
              onPressed: () async {
                final pn  = partCtrl.text.trim().toUpperCase();
                final qty = double.tryParse(qtyCtrl.text) ?? 1;
                if (pn.isEmpty) return;
                Navigator.pop(context);
                final line = _effectiveLines
                    .where((l) => l.partNo.toUpperCase() == pn)
                    .firstOrNull;
                if (line == null) {
                  _showSnack('$pn not on this GRN', error: true);
                  return;
                }
                double currentQty = _localProgress[line.id] ?? line.receivedQty;
                for (var i = 0; i < qty.toInt(); i++) {
                  currentQty += 1;
                  final newStatus = currentQty >= line.invoicedQty
                      ? 'COMPLETE' : 'PARTIAL';
                  await LocalCacheService.updateLocalLineProgress(line.id, currentQty, newStatus, {
                    'part_no': pn, 'ts': DateTime.now().toIso8601String(),
                  });
                  await LocalCacheService.queueScan('grn_movement', {
                    'grn_id':      _activeGrn!.id,
                    'grn_line_id': line.id,
                    'part_no':     pn,
                    'bin_qr_code': '',
                    'bin_label':   '',
                    'qty_placed':  1.0,
                    'upi_serial':  null,
                    'was_manual':  true,
                  });
                }
                if (mounted) setState(() => _localProgress[line.id] = currentQty);
                _doFlash(Colors.green);
                _vibrate();
              },
              style: ElevatedButton.styleFrom(
                  backgroundColor: kSuccess, foregroundColor: Colors.white),
              child: const Text('ADD',
                  style: TextStyle(fontWeight: FontWeight.w700)),
            )),
          ]),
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

  void _showSnack(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: error ? kError : kSuccess,
      duration: const Duration(seconds: 2),
    ));
  }

  String _timeSince(int ms) {
    final mins = (DateTime.now().millisecondsSinceEpoch - ms) ~/ 60000;
    if (mins < 1)  return 'just now';
    if (mins < 60) return '$mins min';
    return '${mins ~/ 60}h';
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
            title: Text(_activeGrn?.grnNumber.isNotEmpty == true
                ? _activeGrn!.grnNumber
                : _activeGrn?.invoiceNumber ?? 'GRN IN'),
            leading: _activeGrn != null
                ? IconButton(
                    icon: const Icon(Icons.arrow_back_rounded),
                    onPressed: () => setState(() {
                      _activeGrn       = null;
                      _activeLine      = null;
                      _lines           = [];
                      _localProgress   = {};
                      _receivedSerials = {};
                      _binMap          = {};
                      _nameMap         = {};
                      _isOffline       = false;
                      _lastSynced      = null;
                      _wrongPartAlert  = false;
                    }))
                : null,
            actions: [
              if (_activeGrn != null)
                IconButton(
                    icon: const Icon(Icons.keyboard_rounded),
                    tooltip: 'QR Damaged',
                    onPressed: _showManualDialog),
            ],
            bottom: _activeGrn != null
                ? PreferredSize(
                    preferredSize: const Size.fromHeight(18),
                    child: Container(
                      color: kDark,
                      width: double.infinity,
                      padding: const EdgeInsets.only(bottom: 3),
                      child: Text(
                        _lastSynced != null
                            ? 'Synced ${_timeSince(_lastSynced!)} ago'
                            : 'Not synced yet',
                        style: const TextStyle(
                            color: Colors.white54, fontSize: 11),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                : null,
          ),
          body: _loading
              ? const Center(
                  child: CircularProgressIndicator(color: kYellow))
              : _activeGrn == null
                  ? _buildGrnList()
                  : _buildGrnDetail(),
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

        // Overlays
        if (_showOverflow)   _buildOverflowAlert(),
        if (_showWrongBin)   _buildWrongBinAlert(),
        if (_showDuplicate)  _buildDuplicateAlert(),
        if (_wrongPartAlert) _buildWrongPartOverlay(),
      ]),
    );
  }

  // ── GRN list ──────────────────────────────────────────────
  Widget _buildGrnList() {
    if (_grns.isEmpty) {
      return Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Icon(Icons.local_shipping_outlined,
            size: 56, color: Colors.black26),
        const SizedBox(height: 12),
        const Text('No open GRNs',
            style: TextStyle(fontSize: 16, color: Colors.black45)),
        const SizedBox(height: 16),
        ElevatedButton(
          onPressed: _loadGrns,
          style: ElevatedButton.styleFrom(
              backgroundColor: kYellow, foregroundColor: Colors.black),
          child: const Text('Refresh'),
        ),
      ]));
    }
    return RefreshIndicator(
      color: kYellow,
      onRefresh: _loadGrns,
      child: ListView.separated(
        padding: const EdgeInsets.all(16),
        itemCount: _grns.length,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (_, i) => _GrnCard(_grns[i],
            onTap: () => _openGrn(_grns[i])),
      ),
    );
  }

  // ── GRN detail ────────────────────────────────────────────
  Widget _buildGrnDetail() {
    final effectiveLines = _effectiveLines;
    final complete = effectiveLines.where((l) => l.isComplete).length;

    return Column(children: [
      // Offline banner
      if (_isOffline)
        Container(
          color: Colors.amber,
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: const Row(children: [
            Icon(Icons.cloud_off_rounded, size: 15, color: Colors.black87),
            SizedBox(width: 6),
            Text('Offline — scans will sync when connected',
                style: TextStyle(fontSize: 12, color: Colors.black87,
                    fontWeight: FontWeight.w600)),
          ]),
        ),

      // Progress
      LinearProgressIndicator(
        value: effectiveLines.isEmpty ? 0 : complete / effectiveLines.length,
        backgroundColor: Colors.black12, color: kYellow, minHeight: 6,
      ),

      // Camera
      SizedBox(
        height: 160,
        child: MobileScanner(
          controller: _camera!,
          onDetect: (capture) {
            final raw = capture.barcodes.firstOrNull?.rawValue;
            if (raw != null) _handleScan(raw);
          },
        ),
      ),

      // Active line info
      if (_activeLine != null) _buildActiveLineCard(),

      // Lines list
      Expanded(
        child: ListView.separated(
          padding: const EdgeInsets.all(12),
          itemCount: effectiveLines.length,
          separatorBuilder: (_, __) => const SizedBox(height: 8),
          itemBuilder: (_, i) => _GrnLineCard(effectiveLines[i],
              isActive: _activeLine?.id == effectiveLines[i].id),
        ),
      ),
    ]);
  }

  Widget _buildActiveLineCard() {
    final line = _effectiveLines
        .where((l) => l.id == _activeLine!.id)
        .firstOrNull ?? _activeLine!;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
          color: kDark, borderRadius: BorderRadius.circular(12)),
      child: Row(children: [
        Expanded(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(line.partName ?? line.partNo,
              style: const TextStyle(color: Colors.white,
                  fontSize: 15, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          if (_expectedBin != null)
            Row(children: [
              Icon(_binConfirmed ? Icons.check_circle_rounded
                  : Icons.location_on_rounded,
                  color: _binConfirmed ? Colors.green : kYellow, size: 16),
              const SizedBox(width: 4),
              Text(_expectedBin!,
                  style: TextStyle(
                      color: _binConfirmed ? Colors.green : kYellow,
                      fontSize: 20, fontWeight: FontWeight.w900)),
            ]),
        ])),
        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text('${line.receivedQty.toInt()}/${line.invoicedQty.toInt()}',
              style: const TextStyle(color: Colors.white, fontSize: 22,
                  fontWeight: FontWeight.w800)),
          SizedBox(width: 80, child: LinearProgressIndicator(
            value: line.progressPct, minHeight: 6,
            backgroundColor: Colors.white24,
            color: line.isExcess ? kError : Colors.green,
          )),
        ]),
      ]),
    );
  }

  // ── Overflow alert ────────────────────────────────────────
  Widget _buildOverflowAlert() {
    final line = _activeLine != null
        ? _effectiveLines.where((l) => l.id == _activeLine!.id).firstOrNull
        : null;
    return _FullScreenAlert(
      color: const Color(0xFF991B1B),
      icon: Icons.warning_rounded,
      title: '🚨  TOO MANY!',
      lines: [
        'Expected: ${line?.invoicedQty.toInt()} pieces',
        'You scanned: ${((_localProgress[line?.id ?? ''] ?? line?.receivedQty ?? 0) + 1).toInt()}',
        if (line?.partName != null) 'Part: ${line!.partName}',
      ],
      leftLabel: 'UNDO LAST SCAN',
      rightLabel: 'KEEP EXTRA',
      onLeft:  () => setState(() => _showOverflow = false),
      onRight: () {
        if (_lastPart != null && _activeLine != null) {
          final el = _effectiveLines
              .where((l) => l.id == _activeLine!.id)
              .firstOrNull ?? _activeLine!;
          _commitReceive(el, _lastPart!.partNo, _lastPart!.uniqueSerial,
              null, null, forceAdd: true);
        }
      },
    );
  }

  // ── Wrong bin alert ───────────────────────────────────────
  Widget _buildWrongBinAlert() => _FullScreenAlert(
    color: const Color(0xFF92400E),
    icon: Icons.wrong_location_rounded,
    title: '⚠️  WRONG SHELF?',
    lines: [
      'This part goes to: ${_expectedBin ?? "?"}',
      'You scanned: $_scannedBin',
    ],
    leftLabel: 'SCAN AGAIN',
    rightLabel: 'PLACE HERE ANYWAY',
    onLeft:  () => setState(() => _showWrongBin = false),
    onRight: () => setState(() {
      _showWrongBin = false;
      _binConfirmed = true;
      // Commit with the wrong bin code
      if (_lastPart != null && _activeLine != null) {
        final el = _effectiveLines
            .where((l) => l.id == _activeLine!.id)
            .firstOrNull ?? _activeLine!;
        _commitReceive(el, _lastPart!.partNo, _lastPart!.uniqueSerial,
            _scannedBin, _scannedBin);
      }
    }),
  );

  // ── Duplicate alert ───────────────────────────────────────
  Widget _buildDuplicateAlert() => _FullScreenAlert(
    color: const Color(0xFF92400E),
    icon: Icons.content_copy_rounded,
    title: '⚠️  ALREADY SCANNED',
    lines: [
      'This exact box was already received.',
      'Serial: $_dupSerial',
    ],
    leftLabel: 'CANCEL',
    rightLabel: 'FORCE ADD',
    onLeft:  () => setState(() => _showDuplicate = false),
    onRight: () {
      if (_lastPart != null && _activeLine != null) {
        final el = _effectiveLines
            .where((l) => l.id == _activeLine!.id)
            .firstOrNull ?? _activeLine!;
        _commitReceive(el, _lastPart!.partNo, _lastPart!.uniqueSerial,
            null, null, forceAdd: true);
      }
    },
  );

  Widget _buildWrongPartOverlay() => Positioned.fill(
    child: Container(
      color: const Color(0xFF1C1C1E).withValues(alpha: 0.95),
      child: SafeArea(child: Column(
          mainAxisAlignment: MainAxisAlignment.center, children: [
        const Icon(Icons.cancel_rounded, color: Colors.red, size: 64),
        const SizedBox(height: 16),
        const Text('NOT IN THIS GRN',
            style: TextStyle(color: Colors.red, fontSize: 24,
                fontWeight: FontWeight.w900, letterSpacing: 0.5)),
        const SizedBox(height: 16),
        Text(_wrongPartNo,
            style: const TextStyle(color: Colors.white,
                fontSize: 20, fontFamily: 'monospace',
                fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        Text(_wrongPartName,
            style: const TextStyle(color: Colors.white70, fontSize: 14),
            textAlign: TextAlign.center),
        const SizedBox(height: 12),
        const Text('This part is not expected in this delivery',
            style: TextStyle(color: Colors.white38, fontSize: 13),
            textAlign: TextAlign.center),
        const SizedBox(height: 40),
        SizedBox(
          width: 220,
          child: ElevatedButton(
            onPressed: () => setState(() => _wrongPartAlert = false),
            style: ElevatedButton.styleFrom(
                backgroundColor: kYellow,
                foregroundColor: Colors.black,
                padding: const EdgeInsets.symmetric(vertical: 16)),
            child: const Text('OK — SCAN NEXT BOX',
                style: TextStyle(fontSize: 14,
                    fontWeight: FontWeight.w800)),
          ),
        ),
      ])),
    ),
  );
}

// ── Full-screen alert ──────────────────────────────────────────

class _FullScreenAlert extends StatelessWidget {
  final Color        color;
  final IconData     icon;
  final String       title;
  final List<String> lines;
  final String       leftLabel, rightLabel;
  final VoidCallback onLeft, onRight;

  const _FullScreenAlert({
    required this.color, required this.icon,
    required this.title, required this.lines,
    required this.leftLabel, required this.rightLabel,
    required this.onLeft, required this.onRight,
  });

  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: Container(
      color: color.withValues(alpha: 0.95),
      child: SafeArea(child: Column(
          mainAxisAlignment: MainAxisAlignment.center, children: [
        Icon(icon, color: Colors.white, size: 72),
        const SizedBox(height: 16),
        Text(title, style: const TextStyle(color: Colors.white,
            fontSize: 26, fontWeight: FontWeight.w900),
            textAlign: TextAlign.center),
        const SizedBox(height: 12),
        ...lines.map((l) => Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Text(l, style: const TextStyle(
              color: Colors.white70, fontSize: 15),
              textAlign: TextAlign.center),
        )),
        const SizedBox(height: 40),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          SizedBox(width: 160, child: ElevatedButton(
            onPressed: onLeft,
            style: ElevatedButton.styleFrom(
                backgroundColor: Colors.white24,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 16)),
            child: Text(leftLabel, style: const TextStyle(
                fontSize: 14, fontWeight: FontWeight.w800)),
          )),
          const SizedBox(width: 16),
          SizedBox(width: 160, child: ElevatedButton(
            onPressed: onRight,
            style: ElevatedButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: color,
                padding: const EdgeInsets.symmetric(vertical: 16)),
            child: Text(rightLabel, style: const TextStyle(
                fontSize: 14, fontWeight: FontWeight.w800)),
          )),
        ]),
      ])),
    ),
  );
}

// ── Card widgets ───────────────────────────────────────────────

class _GrnCard extends StatelessWidget {
  final GrnHeader    grn;
  final VoidCallback onTap;
  const _GrnCard(this.grn, {required this.onTap});

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.green.withValues(alpha: 0.3))),
    child: InkWell(borderRadius: BorderRadius.circular(12), onTap: onTap,
        child: Padding(padding: const EdgeInsets.all(14), child: Row(children: [
      Container(width: 4, height: 48,
          decoration: BoxDecoration(color: Colors.green,
              borderRadius: BorderRadius.circular(2))),
      const SizedBox(width: 12),
      Expanded(child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(grn.invoiceNumber, style: const TextStyle(
            fontSize: 15, fontWeight: FontWeight.w700)),
        Text(grn.grnNumber.isNotEmpty ? grn.grnNumber : 'Pending GRN no.',
            style: const TextStyle(fontSize: 12, color: Colors.black45)),
      ])),
      const Icon(Icons.qr_code_scanner_rounded, color: kYellow, size: 22),
    ]))),
  );
}

class _GrnLineCard extends StatelessWidget {
  final GrnLine line;
  final bool    isActive;
  const _GrnLineCard(this.line, {this.isActive = false});

  Color get _statusColor => line.isComplete ? Colors.green
      : line.isExcess ? kError
      : line.status == 'PARTIAL' ? Colors.amber
      : Colors.grey;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
        color: isActive ? kYellow.withValues(alpha: 0.08) : Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
            color: isActive ? kYellow : _statusColor.withValues(alpha: 0.3),
            width: isActive ? 2 : 1)),
    child: Padding(padding: const EdgeInsets.all(10), child: Row(children: [
      Container(width: 4, height: 40,
          decoration: BoxDecoration(color: _statusColor,
              borderRadius: BorderRadius.circular(2))),
      const SizedBox(width: 10),
      Expanded(child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(line.partName ?? line.partNo, style: const TextStyle(
            fontSize: 13, fontWeight: FontWeight.w600)),
        Text(line.partNo, style: const TextStyle(
            fontSize: 11, color: Colors.black38,
            fontFamily: 'monospace')),
      ])),
      Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Text('${line.receivedQty.toInt()}/${line.invoicedQty.toInt()}',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        SizedBox(width: 72, child: LinearProgressIndicator(
          value: line.progressPct, minHeight: 5,
          backgroundColor: Colors.black12, color: _statusColor,
        )),
      ]),
    ])),
  );
}
