// lib/screens/pick/pick_list_screen.dart
// OUT flow: picker takes parts FROM shelves to fulfill orders.
// 3 sub-screens: list → lines → scan mode.
// Full data downloaded on tap → all scanning offline → sync at end.

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:vibration/vibration.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../../main.dart';
import '../../models/models.dart';
import '../../services/db_service.dart';
import '../../services/barcode_parser.dart';
import '../../services/device_service.dart';
import '../../services/local_cache_service.dart';
import '../../services/sync_manager.dart';

// ═══════════════════════════════════════════════════════════════
// PICK LIST SELECTION SCREEN
// ═══════════════════════════════════════════════════════════════

class PickListSelectionScreen extends StatefulWidget {
  const PickListSelectionScreen({super.key});
  @override
  State<PickListSelectionScreen> createState() =>
      _PickListSelectionScreenState();
}

class _PickListSelectionScreenState
    extends State<PickListSelectionScreen> {
  List<Map<String, dynamic>> _lists = [];
  bool _loading = true;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() => _loading = true);
    try {
      final rows = await Supabase.instance.client
          .from('pick_lists')
          .select('*, pick_list_lines(id,status)')
          .inFilter('status', ['OPEN', 'IN_PROGRESS'])
          .order('created_at', ascending: false);
      if (mounted) {
        setState(() {
          _lists = List<Map<String, dynamic>>.from(rows);
          _loading = false;
        });
      }
    } catch (e) {
      debugPrint('[PLSelect] $e');
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: kBg,
    appBar: AppBar(
      title: const Text('PICK LISTS'),
      actions: [
        IconButton(icon: const Icon(Icons.refresh), onPressed: _load),
      ],
    ),
    body: _loading
        ? const Center(child: CircularProgressIndicator(color: kYellow))
        : _lists.isEmpty
            ? const Center(child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('📋', style: TextStyle(fontSize: 48)),
                  SizedBox(height: 12),
                  Text('No open pick lists',
                      style: TextStyle(fontSize: 18, color: kMuted)),
                  SizedBox(height: 6),
                  Text('Create one in the billing app',
                      style: TextStyle(fontSize: 13, color: kMuted)),
                ]))
            : RefreshIndicator(
                onRefresh: _load,
                child: ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: _lists.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (_, i) {
                    final pl    = _lists[i];
                    final lines = (pl['pick_list_lines'] as List?) ?? [];
                    final total = lines.length;
                    final done  = lines
                        .where((l) => l['status'] == 'COMPLETE').length;
                    final pct   = total > 0 ? done / total : 0.0;
                    return GestureDetector(
                      onTap: () => Navigator.push(context,
                          MaterialPageRoute(builder: (_) =>
                              PickListLinesScreen(
                                pickListId:  pl['id'] as String,
                                pickListNo:  pl['pick_list_no'] ?? '—',
                                partyName:   pl['party_name']   ?? '—',
                              ))).then((_) => _load()),
                      child: Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: kCard,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                              color: kYellow.withValues(alpha: 0.3))),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(children: [
                              Text(pl['pick_list_no'] ?? '—',
                                  style: const TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w800,
                                      color: kYellow,
                                      fontFamily: 'monospace')),
                              const Spacer(),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 3),
                                decoration: BoxDecoration(
                                  color: pct >= 1.0
                                      ? kSuccess.withValues(alpha: 0.15)
                                      : kYellow.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(12)),
                                child: Text('$done/$total lines',
                                    style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: pct >= 1.0
                                            ? kSuccess : kYellow))),
                            ]),
                            const SizedBox(height: 4),
                            Text(pl['party_name'] ?? '—',
                                style: const TextStyle(
                                    fontSize: 14, color: Colors.white70)),
                            const SizedBox(height: 10),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: LinearProgressIndicator(
                                value: pct,
                                backgroundColor: kBorder,
                                color: pct >= 1.0 ? kSuccess : kYellow,
                                minHeight: 6)),
                          ]),
                      ),
                    );
                  }),
              ),
  );
}

// ═══════════════════════════════════════════════════════════════
// PICK LIST LINES SCREEN
// ═══════════════════════════════════════════════════════════════

class PickListLinesScreen extends StatefulWidget {
  final String pickListId, pickListNo, partyName;
  const PickListLinesScreen({super.key,
    required this.pickListId,
    required this.pickListNo,
    required this.partyName});
  @override
  State<PickListLinesScreen> createState() =>
      _PickListLinesScreenState();
}

class _PickListLinesScreenState extends State<PickListLinesScreen> {
  List<Map<String, dynamic>> _lines = [];
  bool    _loading     = true;
  String  _deviceLabel = '';

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      _deviceLabel = await DeviceService.getDeviceLabel();
      final rows = await Supabase.instance.client
          .from('pick_list_lines')
          .select()
          .eq('pick_list_id', widget.pickListId)
          .order('status');
      if (mounted) {
        setState(() {
          _lines = List<Map<String, dynamic>>.from(rows);
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Color _lineColor(Map<String, dynamic> line) {
    if (line['status'] == 'COMPLETE') return kSuccess;
    if (line['is_short'] == true)     return kError;
    final c = line['claimed_by_device'] as String?;
    if (c != null && c != _deviceLabel) return kWarning;
    return kMuted;
  }

  String _lineLabel(Map<String, dynamic> line) {
    if (line['status'] == 'COMPLETE') return '✓ DONE';
    if (line['is_short'] == true)     return '⚠ SHORT';
    final c = line['claimed_by_device'] as String?;
    if (c != null && c != _deviceLabel) return '📱 $c';
    if (c == _deviceLabel) return '▶ YOU';
    return 'PENDING';
  }

  bool _tappable(Map<String, dynamic> line) {
    if (line['status'] == 'COMPLETE') return false;
    if (line['is_short'] == true)     return false;
    return true;
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: kBg,
    appBar: AppBar(
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.pickListNo,
              style: const TextStyle(
                  fontSize: 15, fontWeight: FontWeight.w800,
                  color: kYellow, fontFamily: 'monospace')),
          Text(widget.partyName,
              style: const TextStyle(
                  fontSize: 11, color: Colors.white60)),
        ]),
      actions: [
        IconButton(icon: const Icon(Icons.refresh), onPressed: _load),
      ],
    ),
    body: _loading
        ? const Center(child: CircularProgressIndicator(color: kYellow))
        : Column(children: [
            Container(
              color: kSurface,
              padding: const EdgeInsets.symmetric(
                  horizontal: 16, vertical: 10),
              child: Row(children: [
                Text(
                  '${_lines.where((l) => l['status'] == 'COMPLETE').length}'
                  '/${_lines.length} complete',
                  style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: kDark)),
                const Spacer(),
                Text(
                  '${_lines.where((l) =>
                    l['status'] != 'COMPLETE' &&
                    l['is_short'] != true).length} remaining',
                  style: const TextStyle(
                      fontSize: 13, color: kMuted)),
              ])),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _load,
                child: ListView.separated(
                  padding: const EdgeInsets.all(12),
                  itemCount: _lines.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (_, i) {
                    final line         = _lines[i];
                    final col          = _lineColor(line);
                    final tap          = _tappable(line);
                    final claimed      = line['claimed_by_device'] as String?;
                    final otherClaimed = claimed != null &&
                        claimed != _deviceLabel;
                    return GestureDetector(
                      onTap: !tap ? null : () async {
                        if (otherClaimed) {
                          final go = await showDialog<bool>(
                            context: context,
                            builder: (_) => AlertDialog(
                              backgroundColor: kCard,
                              title: const Text('Being Picked',
                                  style: TextStyle(color: kWarning)),
                              content: Text(
                                '$claimed is picking this line.'
                                '\n\nWait or pick anyway?',
                                style: const TextStyle(
                                    color: Colors.black87)),
                              actions: [
                                TextButton(
                                  onPressed: () =>
                                      Navigator.pop(context, false),
                                  child: const Text('WAIT')),
                                ElevatedButton(
                                  style: ElevatedButton.styleFrom(
                                      backgroundColor: kWarning),
                                  onPressed: () =>
                                      Navigator.pop(context, true),
                                  child: const Text('PICK ANYWAY',
                                      style: TextStyle(
                                          color: Colors.black))),
                              ]));
                          if (go != true) return;
                        }
                        if (!context.mounted) return;
                        final nav = Navigator.of(context);
                        await nav.push(MaterialPageRoute(builder: (_) =>
                            PickScanScreen(
                              pickListId: widget.pickListId,
                              pickListNo: widget.pickListNo,
                              line: line,
                            )));
                        _load();
                      },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: line['status'] == 'COMPLETE'
                              ? kSuccess.withValues(alpha: 0.08)
                              : kCard,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                              color: col.withValues(alpha: 0.4),
                              width: 1.5)),
                        child: Row(children: [
                          Expanded(child: Column(
                            crossAxisAlignment:
                                CrossAxisAlignment.start,
                            children: [
                              Row(children: [
                                Flexible(child: Text(
                                  line['part_no'] ?? '—',
                                  style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                      color: tap ? kYellow : kMuted,
                                      fontFamily: 'monospace'))),
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: col.withValues(alpha: 0.12),
                                    borderRadius:
                                        BorderRadius.circular(10)),
                                  child: Text(_lineLabel(line),
                                      style: TextStyle(
                                          fontSize: 10,
                                          fontWeight: FontWeight.w700,
                                          color: col))),
                              ]),
                              const SizedBox(height: 3),
                              Text(line['description'] ?? '—',
                                  style: const TextStyle(
                                      fontSize: 12,
                                      color: Colors.black54)),
                              if ((line['bin_location'] as String?)
                                      ?.isNotEmpty == true)
                                Padding(
                                  padding: const EdgeInsets.only(top: 5),
                                  child: Text(
                                    line['bin_location'] as String,
                                    style: const TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w800,
                                        color: kYellow,
                                        fontFamily: 'monospace'))),
                            ])),
                          Column(
                            crossAxisAlignment:
                                CrossAxisAlignment.end,
                            children: [
                              Text('${line['order_qty'] ?? 0}',
                                  style: const TextStyle(
                                      fontSize: 32,
                                      fontWeight: FontWeight.w900,
                                      color: kDark,
                                      fontFamily: 'monospace')),
                              const Text('needed',
                                  style: TextStyle(
                                      fontSize: 10, color: kMuted)),
                              if (!tap)
                                const Icon(Icons.lock_outline,
                                    size: 14, color: kMuted),
                            ]),
                        ]),
                      ),
                    );
                  }),
              )),
          ]),
  );
}

// ═══════════════════════════════════════════════════════════════
// PICK SCAN SCREEN  (single-line scan)
// ═══════════════════════════════════════════════════════════════

class PickScanScreen extends StatefulWidget {
  final String pickListId, pickListNo;
  final Map<String, dynamic> line;
  const PickScanScreen({super.key,
    required this.pickListId,
    required this.pickListNo,
    required this.line});
  @override
  State<PickScanScreen> createState() => _PickScanScreenState();
}

class _PickScanScreenState extends State<PickScanScreen>
    with SingleTickerProviderStateMixin {

  late double  _orderQty;
  late String  _partNo;
  late String? _binLocation;
  double       _localPicked  = 0;

  bool   _binConfirmed = false;
  bool   _showWrongPart = false;
  bool   _showDuplicate = false;
  bool   _showOverflow  = false;
  String _wrongPartNo   = '';

  final Set<String>  _scannedUUIDs = {};
  final List<String> _scanFeed     = [];

  late final AnimationController _flash;
  Color _flashColor = Colors.green;

  final FocusNode    _wedgeFocus = FocusNode();
  final StringBuffer _wedgeBuf  = StringBuffer();
  Timer?             _wedgeTimer;
  MobileScannerController? _camera;

  String _deviceLabel = '';

  @override
  void initState() {
    super.initState();
    WakelockPlus.enable();
    _flash = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 120));
    _camera = MobileScannerController(
        detectionSpeed: DetectionSpeed.noDuplicates,
        returnImage: false);
    _orderQty    = (widget.line['order_qty']    as num?)?.toDouble() ?? 1;
    _partNo      = (widget.line['part_no']      as String?) ?? '';
    _binLocation = widget.line['bin_location']  as String?;
    _localPicked = (widget.line['picked_qty']   as num?)?.toDouble() ?? 0;
    DeviceService.getDeviceLabel().then((l) => _deviceLabel = l);
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _wedgeFocus.requestFocus());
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

  // ── HID ───────────────────────────────────────────────────
  void _onKey(KeyEvent event) {
    final isTrigger =
        event.logicalKey.keyId == 0x100070068 ||
        event.logicalKey.keyId == 293 ||
        event.physicalKey.usbHidUsage == 0x70068;
    if (isTrigger && event is KeyDownEvent) { _camera?.start(); return; }
    if (event is! KeyDownEvent) return;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) { _flush(); return; }
    final ch = event.character;
    if (ch != null && ch.isNotEmpty) {
      _wedgeBuf.write(ch);
      _wedgeTimer?.cancel();
      _wedgeTimer =
          Timer(const Duration(milliseconds: 220), _flush);
    }
  }

  void _flush() {
    final raw = _wedgeBuf.toString().trim();
    _wedgeBuf.clear(); _wedgeTimer?.cancel();
    if (raw.length > 3) _handleScan(raw);
  }

  // ── Scan routing ─────────────────────────────────────────
  void _handleScan(String raw) {
    final result = BarcodeParser.parseAuto(raw);
    if (result is ParsedBinBarcode) {
      _handleBinScan(result);
    } else if (result is ParsedPartBarcode) {
      _handlePartScan(result);
    }
  }

  void _handleBinScan(ParsedBinBarcode bin) {
    final expected = _binLocation?.toUpperCase() ?? '';
    final scanned  = bin.binCode.toUpperCase();
    if (expected.isNotEmpty && expected != scanned) {
      _vibrate(error: true);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Wrong bin! Expected $_binLocation'),
        backgroundColor: kError,
      ));
      return;
    }
    setState(() { _binConfirmed = true; });
    _doFlash(kSuccess);
    _vibrate();
  }

  void _handlePartScan(ParsedPartBarcode part) {
    if (!_binConfirmed) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Scan bin QR first'),
        backgroundColor: kError,
        duration: Duration(seconds: 1),
      ));
      return;
    }
    if (part.uniqueSerial.isNotEmpty &&
        _scannedUUIDs.contains(part.uniqueSerial)) {
      setState(() => _showDuplicate = true);
      _vibrate(error: true);
      return;
    }
    if (part.partNo.toUpperCase() != _partNo.toUpperCase()) {
      setState(() { _showWrongPart = true; _wrongPartNo = part.partNo; });
      _vibrate(error: true);
      return;
    }
    final moq = part.moq;
    if (_localPicked + moq > _orderQty + 0.001) {
      setState(() => _showOverflow = true);
      _vibrate(error: true);
      return;
    }
    _commitScan(part.partNo, part.uniqueSerial, moq: moq);
  }

  Future<void> _commitScan(String partNo, String? serial,
      {int moq = 1, bool wasManual = false}) async {
    final newPicked = _localPicked + moq;
    final newStatus = newPicked >= _orderQty
        ? 'COMPLETE' : newPicked > 0 ? 'PARTIAL' : 'PENDING';
    final lineId = widget.line['id'] as String;

    await LocalCacheService.updateLocalLineProgress(
        lineId, newPicked, newStatus, {
      'part_no': partNo,
      'unique_serial': serial,
      'ts': DateTime.now().toIso8601String(),
    });
    await LocalCacheService.queueScan('pick_scan', {
      'pick_list_id':  widget.pickListId,
      'line_id':       lineId,
      'part_no':       partNo,
      'unique_serial': serial,
      'qty':           moq.toDouble(),
      'was_manual':    wasManual,
      'device_label':  _deviceLabel,
    });

    if (serial != null && serial.isNotEmpty) _scannedUUIDs.add(serial);
    final feedLabel = moq > 1 ? '$partNo ×$moq' : partNo;
    _scanFeed.insert(0, feedLabel);
    if (_scanFeed.length > 5) _scanFeed.removeLast();

    setState(() {
      _localPicked   = newPicked;
      _showOverflow  = false;
      _showDuplicate = false;
      _showWrongPart = false;
    });
    _doFlash(kSuccess);
    _vibrate();
    DeviceService.heartbeat('PICK', partNo);

    if (newPicked >= _orderQty) {
      await Future.delayed(const Duration(milliseconds: 600));
      if (mounted) Navigator.pop(context);
    }
  }

  Future<void> _showMarkShortDialog() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Mark Short?'),
        content: Text(
          'Picked ${_localPicked.toInt()} of '
          '${_orderQty.toInt()} pcs.\n'
          'Mark as SHORT and go back?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('CANCEL')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: kError),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('MARK SHORT',
                style: TextStyle(color: Colors.white))),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final lineId = widget.line['id'] as String;
    await LocalCacheService.queueScan('pick_scan', {
      'pick_list_id':  widget.pickListId,
      'line_id':       lineId,
      'part_no':       _partNo,
      'unique_serial': null,
      'qty':           0.0,
      'was_manual':    false,
      'was_short':     true,
      'device_label':  _deviceLabel,
    });
    if (mounted) Navigator.pop(context);
  }

  Future<void> _showAddManuallyDialog() async {
    final partCtrl = TextEditingController(text: _partNo);
    final qtyCtrl  = TextEditingController(text: '1');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Add Manually'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: partCtrl,
            decoration: const InputDecoration(labelText: 'Part No'),
            textCapitalization: TextCapitalization.characters),
          const SizedBox(height: 8),
          TextField(
            controller: qtyCtrl,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Qty')),
        ]),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('CANCEL')),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('ADD')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final partNo = partCtrl.text.trim().toUpperCase();
    final qty    = int.tryParse(qtyCtrl.text.trim()) ?? 1;
    if (partNo.isEmpty || qty <= 0) return;
    await _commitScan(partNo, null, moq: qty, wasManual: true);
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

  // ── Build ─────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final picked  = _localPicked.toInt();
    final ordered = _orderQty.toInt();

    return KeyboardListener(
      focusNode: _wedgeFocus,
      onKeyEvent: _onKey,
      child: Stack(children: [
        Scaffold(
          backgroundColor: kBg,
          appBar: AppBar(
            title: Text(widget.pickListNo,
                style: const TextStyle(fontFamily: 'monospace')),
          ),
          body: Column(children: [
            // Bin header
            Container(
              width: double.infinity,
              color: _binConfirmed ? kSuccess : kDark,
              padding: const EdgeInsets.symmetric(
                  vertical: 16, horizontal: 24),
              child: Column(children: [
                Text(_binConfirmed ? 'CONFIRMED ✓' : 'GO TO BIN',
                    style: const TextStyle(color: Colors.white60,
                        fontSize: 12, letterSpacing: 1.5)),
                const SizedBox(height: 4),
                Text(_binLocation ?? '—',
                    style: const TextStyle(color: Colors.white,
                        fontSize: 36, fontWeight: FontWeight.w900)),
                if (!_binConfirmed)
                  const Padding(padding: EdgeInsets.only(top: 6),
                      child: Text('↑ Scan bin QR to confirm',
                          style: TextStyle(
                              color: Colors.white54, fontSize: 13))),
              ]),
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

            // Main content
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(children: [
                  // Part info
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: kCard,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: kBorder)),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text(widget.line['description'] ?? '—',
                          style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: kDark)),
                      const SizedBox(height: 4),
                      Text(_partNo, style: const TextStyle(
                          fontSize: 13, fontFamily: 'monospace',
                          color: kMuted)),
                    ]),
                  ),
                  const SizedBox(height: 12),

                  // Big counter
                  Container(
                    padding: const EdgeInsets.symmetric(
                        vertical: 16, horizontal: 24),
                    decoration: BoxDecoration(
                      color: picked >= ordered
                          ? kSuccess.withValues(alpha: 0.1)
                          : Colors.black.withValues(alpha: 0.04),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                          color: picked >= ordered
                              ? kSuccess.withValues(alpha: 0.4)
                              : kBorder)),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        Text('$picked', style: TextStyle(
                            fontSize: 72, fontWeight: FontWeight.w900,
                            color: picked >= ordered
                                ? kSuccess : kDark,
                            height: 1)),
                        const SizedBox(width: 8),
                        Text('/ $ordered', style: const TextStyle(
                            fontSize: 28, color: kMuted,
                            fontWeight: FontWeight.w600)),
                      ]),
                  ),
                  const SizedBox(height: 8),

                  // Progress bar
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: LinearProgressIndicator(
                      value: ordered > 0
                          ? (picked / ordered).clamp(0.0, 1.0) : 0,
                      backgroundColor: kBorder,
                      color: kSuccess,
                      minHeight: 10)),
                  const SizedBox(height: 16),

                  // Action buttons
                  Row(children: [
                    Expanded(child: OutlinedButton.icon(
                      icon: const Icon(
                          Icons.warning_amber_rounded, size: 18),
                      label: const Text('MARK SHORT'),
                      onPressed: _showMarkShortDialog,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: kError,
                        side: BorderSide(
                            color: kError.withValues(alpha: 0.5)),
                        padding: const EdgeInsets.symmetric(
                            vertical: 12)))),
                    const SizedBox(width: 10),
                    Expanded(child: OutlinedButton.icon(
                      icon: const Icon(Icons.edit_rounded, size: 18),
                      label: const Text('ADD MANUALLY'),
                      onPressed: _showAddManuallyDialog,
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                            vertical: 12)))),
                  ]),

                  // Scan feed
                  if (_scanFeed.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    const Align(alignment: Alignment.centerLeft,
                        child: Text('Recent scans',
                            style: TextStyle(
                                fontSize: 11, color: kMuted,
                                letterSpacing: 0.5))),
                    const SizedBox(height: 4),
                    Wrap(spacing: 6, runSpacing: 4,
                      children: _scanFeed.map((s) => Chip(
                        label: Text(s, style: const TextStyle(
                            fontSize: 11, fontFamily: 'monospace')),
                        backgroundColor:
                            kSuccess.withValues(alpha: 0.1),
                        side: BorderSide(
                            color: kSuccess.withValues(alpha: 0.3)),
                        padding: EdgeInsets.zero,
                        materialTapTargetSize:
                            MaterialTapTargetSize.shrinkWrap,
                        visualDensity: VisualDensity.compact,
                      )).toList()),
                  ],
                ]),
              )),
          ]),
        ),

        // Flash
        AnimatedBuilder(
          animation: _flash,
          builder: (_, __) => _flash.value == 0
              ? const SizedBox.shrink()
              : Positioned.fill(child: IgnorePointer(
                  child: Container(color: _flashColor.withValues(
                      alpha: _flash.value * 0.35))))),

        // Overlays
        if (_showOverflow)  _buildOverflowOverlay(),
        if (_showDuplicate) _buildDuplicateOverlay(),
        if (_showWrongPart) _buildWrongPartOverlay(),
      ]),
    );
  }

  Widget _buildOverflowOverlay() => _ScanAlert(
    color: const Color(0xFF991B1B),
    icon: Icons.warning_rounded,
    title: '🚨  TOO MANY!',
    lines: [
      'Order is for ${_orderQty.toInt()} pieces only.',
      'Picked so far: ${_localPicked.toInt()}',
    ],
    leftLabel: 'DISMISS',
    rightLabel: 'FORCE ADD',
    onLeft:  () => setState(() => _showOverflow = false),
    onRight: () => _commitScan(_partNo, null),
  );

  Widget _buildDuplicateOverlay() => _ScanAlert(
    color: const Color(0xFF92400E),
    icon: Icons.content_copy_rounded,
    title: '⚠️  ALREADY SCANNED',
    lines: const ['This exact box was already picked.'],
    leftLabel: 'CANCEL',
    rightLabel: 'FORCE ADD',
    onLeft:  () => setState(() => _showDuplicate = false),
    onRight: () => _commitScan(_partNo, null),
  );

  Widget _buildWrongPartOverlay() => _ScanAlert(
    color: const Color(0xFF1E3A5F),
    icon: Icons.qr_code_2_rounded,
    title: '🚫  WRONG PART!',
    lines: [
      'Expected: $_partNo',
      'Scanned:  $_wrongPartNo',
    ],
    leftLabel: 'DISMISS',
    rightLabel: 'FORCE ADD',
    onLeft:  () => setState(() => _showWrongPart = false),
    onRight: () {
      setState(() => _showWrongPart = false);
      _commitScan(_wrongPartNo, null, wasManual: true);
    },
  );
}

// Shared alert overlay for PickScanScreen
class _ScanAlert extends StatelessWidget {
  final Color        color;
  final IconData     icon;
  final String       title;
  final List<String> lines;
  final String       leftLabel, rightLabel;
  final VoidCallback onLeft, onRight;
  const _ScanAlert({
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
              textAlign: TextAlign.center))),
        const SizedBox(height: 40),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          SizedBox(width: 150, child: ElevatedButton(
            onPressed: onLeft,
            style: ElevatedButton.styleFrom(
                backgroundColor: Colors.white24,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 16)),
            child: Text(leftLabel, style: const TextStyle(
                fontSize: 14, fontWeight: FontWeight.w800)))),
          const SizedBox(width: 16),
          SizedBox(width: 150, child: ElevatedButton(
            onPressed: onRight,
            style: ElevatedButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: color,
                padding: const EdgeInsets.symmetric(vertical: 16)),
            child: Text(rightLabel, style: const TextStyle(
                fontSize: 14, fontWeight: FontWeight.w800)))),
        ]),
      ])),
    ),
  );
}

class PickListScreen extends ConsumerStatefulWidget {
  const PickListScreen({super.key});
  @override
  ConsumerState<PickListScreen> createState() => _PickListScreenState();
}

class _PickListScreenState extends ConsumerState<PickListScreen>
    with SingleTickerProviderStateMixin {

  // ── Navigation state ──────────────────────────────────────
  List<PickList>      _pickLists   = [];
  PickList?           _activePick;
  List<PickListLine>  _lines       = [];
  PickListLine?       _activeLine;

  Map<String, double> _localProgress  = {};
  Map<String, Map>    _binMap         = {};
  int?                _lastSynced;

  bool _loading   = true;
  bool _isOffline = false;

  // Flash
  late final AnimationController _flash;
  Color _flashColor = Colors.green;

  // HID scanner
  final FocusNode    _wedgeFocus = FocusNode();
  final StringBuffer _wedgeBuf  = StringBuffer();
  Timer?             _wedgeTimer;

  // Camera
  MobileScannerController? _camera;

  // Overlay state
  bool   _showOverflow  = false;
  bool   _showWrongBin  = false;
  bool   _showDuplicate = false;
  bool   _showWrongPart = false;
  String _scannedBin    = '';
  String _wrongPartNo   = '';
  bool   _binConfirmed  = false;

  // Dedup + scan feed
  final Set<String>  _scannedUUIDs = {};
  final List<String> _scanFeed     = []; // last 5 scans (newest first)

  String _deviceLabel = 'Device';

  @override
  void initState() {
    super.initState();
    WakelockPlus.enable();
    _flash = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 120));
    _camera = MobileScannerController(
        detectionSpeed: DetectionSpeed.noDuplicates, returnImage: false);
    _loadPickLists();
    DeviceService.getDeviceLabel().then((l) => _deviceLabel = l);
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

  // ── Set active line (always clears dedup/feed) ────────────
  void _setActiveLine(PickListLine? line) {
    _activeLine = line;
    _scannedUUIDs.clear();
    _scanFeed.clear();
    _binConfirmed = line == null;
  }

  // ── Load pick list (cache-first) ──────────────────────────
  Future<void> _loadPickLists() async {
    final cached = LocalCacheService.getAllCachedPickLists();
    if (cached.isNotEmpty) {
      final picks = cached
          .map((c) => PickList.fromMap(
              Map<String, dynamic>.from(c['pick'] as Map)))
          .toList();
      if (mounted) setState(() { _pickLists = picks; _loading = false; });
    } else {
      if (mounted) setState(() => _loading = true);
    }
    try {
      final fresh = await DbService.fetchPickLists();
      if (mounted) setState(() { _pickLists = fresh; _loading = false; });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  // ── Claim and open a pick list (download + cache) ─────────
  Future<void> _claimAndOpen(PickList pl) async {
    setState(() { _loading = true; });

    bool useCache = false;
    try {
      await DbService.downloadAndCachePickList(pl.id);
      try { await DbService.claimPickList(pl.id, _deviceLabel); } catch (_) {}
    } catch (_) {
      if (LocalCacheService.getPickList(pl.id) == null) {
        setState(() => _loading = false);
        _showSnack('No internet and no cached data for this pick list',
            error: true);
        return;
      }
      useCache = true;
    }

    final cached = LocalCacheService.getPickList(pl.id);
    if (cached == null) {
      setState(() => _loading = false);
      _showSnack('Failed to load pick list data', error: true);
      return;
    }

    final pickMap = Map<String, dynamic>.from(cached['pick'] as Map);
    _activePick = PickList.fromMap(pickMap);
    _loadPickFromCache();

    setState(() { _loading = false; _isOffline = useCache; });
    if (useCache) _showSnack('Using offline cached data');
    DeviceService.heartbeat('PICK', pl.pickListNo);
  }

  // ── Populate state from Hive cache ────────────────────────
  void _loadPickFromCache() {
    if (_activePick == null) return;
    final cached = LocalCacheService.getPickList(_activePick!.id);
    if (cached == null) return;

    final rawLines = List<Map>.from(cached['lines'] as List);
    _lines = rawLines
        .map((m) => PickListLine.fromMap(Map<String, dynamic>.from(m)))
        .toList();

    _binMap = {};
    (cached['bins'] as Map).forEach((k, v) => _binMap[k as String] = v as Map);

    _lastSynced = cached['last_synced'] as int? ?? cached['cached_at'] as int?;

    // Restore local progress
    _localProgress.clear();
    for (final line in _lines) {
      final p = LocalCacheService.getLocalLineProgress(line.id);
      if (p != null) {
        _localProgress[line.id] =
            (p['picked_qty'] as num?)?.toDouble() ?? line.pickedQty;
      }
    }
  }

  // ── Reload after auto-sync ────────────────────────────────
  void _reloadFromCache() {
    if (_activePick == null || !mounted) return;
    _loadPickFromCache();
    setState(() {
      if (_activeLine != null) {
        _activeLine = _effectiveLines
            .where((l) => l.id == _activeLine!.id)
            .firstOrNull;
      }
      final cached = LocalCacheService.getPickList(_activePick!.id);
      _lastSynced =
          cached?['last_synced'] as int? ?? cached?['cached_at'] as int?;
    });
  }

  // ── Effective lines (cache + local progress overlay) ──────
  List<PickListLine> get _effectiveLines => _lines.map((line) {
    final localQty = _localProgress[line.id];
    if (localQty == null) return line;
    final newStatus = localQty >= line.orderQty
        ? 'COMPLETE' : localQty > 0 ? 'PARTIAL' : 'PENDING';
    return PickListLine(
      id: line.id, pickListId: line.pickListId, partNo: line.partNo,
      status: newStatus, partName: line.partName,
      binLocation: line.binLocation,
      orderQty: line.orderQty, pickedQty: localQty,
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
    if (_activeLine == null) return;
    final result = BarcodeParser.parseAuto(raw);
    if (result is ParsedBinBarcode) {
      _handleBinScan(result);
    } else if (result is ParsedPartBarcode) {
      _handlePartScan(result);
    }
  }

  void _handleBinScan(ParsedBinBarcode bin) {
    final expected = _activeLine!.binLocation?.toUpperCase() ?? '';
    final scanned  = bin.binCode.toUpperCase();

    if (expected.isNotEmpty && expected != scanned) {
      setState(() { _showWrongBin = true; _scannedBin = scanned; });
      _vibrate(error: true);
      return;
    }

    setState(() { _binConfirmed = true; _showWrongBin = false; });
    _doFlash(Colors.green);
    _vibrate();
  }

  Future<void> _handlePartScan(ParsedPartBarcode part) async {
    if (_activeLine == null || _activePick == null) return;
    if (!_binConfirmed) {
      _showSnack('Scan the bin QR first to confirm location', error: true);
      return;
    }

    // UUID dedup check
    if (part.uniqueSerial.isNotEmpty &&
        _scannedUUIDs.contains(part.uniqueSerial)) {
      setState(() => _showDuplicate = true);
      _vibrate(error: true);
      return;
    }

    // Wrong part check
    if (part.partNo.toUpperCase() != _activeLine!.partNo.toUpperCase()) {
      setState(() {
        _showWrongPart = true;
        _wrongPartNo   = part.partNo;
      });
      _vibrate(error: true);
      return;
    }

    final effectiveLine = _effectiveLines
        .where((l) => l.id == _activeLine!.id)
        .firstOrNull ?? _activeLine!;

    final currentPicked = _localProgress[effectiveLine.id] ?? effectiveLine.pickedQty;
    final moq = part.moq;

    if (currentPicked + moq > effectiveLine.orderQty + 0.001) {
      setState(() => _showOverflow = true);
      _vibrate(error: true);
      return;
    }

    await _commitPickScan(part.partNo, part.uniqueSerial, moq: moq);
  }

  Future<void> _commitPickScan(
    String partNo,
    String? uniqueSerial, {
    int moq = 1,
    bool keepExtra = false,
    bool wasManual = false,
  }) async {
    if (_activeLine == null || _activePick == null) return;
    final line = _effectiveLines
        .where((l) => l.id == _activeLine!.id)
        .firstOrNull ?? _activeLine!;

    final currentPicked = _localProgress[line.id] ?? line.pickedQty;
    final newPicked     = currentPicked + moq;
    final newStatus     = newPicked >= line.orderQty
        ? 'COMPLETE' : newPicked > 0 ? 'PARTIAL' : 'PENDING';

    // 1. Update local progress immediately
    await LocalCacheService.updateLocalLineProgress(line.id, newPicked, newStatus, {
      'part_no': partNo, 'unique_serial': uniqueSerial,
      'ts': DateTime.now().toIso8601String(),
    });

    // 2. Queue for Supabase sync
    await LocalCacheService.queueScan('pick_scan', {
      'pick_list_id':  _activePick!.id,
      'line_id':       line.id,
      'part_no':       partNo,
      'unique_serial': uniqueSerial,
      'qty':           moq.toDouble(),
      'was_manual':    wasManual,
      'device_label':  _deviceLabel,
    });

    // 3. Track UUID and update scan feed
    if (uniqueSerial != null && uniqueSerial.isNotEmpty) {
      _scannedUUIDs.add(uniqueSerial);
    }
    final feedLabel = moq > 1 ? '$partNo ×$moq' : partNo;
    _scanFeed.insert(0, feedLabel);
    if (_scanFeed.length > 5) _scanFeed.removeLast();

    // 4. Update UI from local state — no Supabase call
    setState(() {
      _showOverflow  = false;
      _showDuplicate = false;
      _showWrongPart = false;
      _localProgress[line.id] = newPicked;
    });

    _doFlash(Colors.green);
    _vibrate();

    // Auto-advance when line complete
    final updatedLine = _effectiveLines
        .where((l) => l.id == line.id)
        .firstOrNull;
    setState(() => _activeLine = updatedLine);

    if (updatedLine?.isComplete == true) {
      await Future.delayed(const Duration(milliseconds: 600));
      _advanceToNextPending();
    }

    // Check if ALL lines done
    if (_effectiveLines.every((l) => l.isComplete)) {
      _showCompleteCelebration();
    }

    DeviceService.heartbeat('PICK', partNo);
  }

  // ── Mark short ────────────────────────────────────────────
  Future<void> _showMarkShortDialog() async {
    if (_activeLine == null || _activePick == null) return;
    final line = _effectiveLines
        .where((l) => l.id == _activeLine!.id)
        .firstOrNull ?? _activeLine!;
    final picked = (_localProgress[line.id] ?? line.pickedQty).toInt();

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Mark Short?'),
        content: Text(
          'Picked $picked of ${line.orderQty.toInt()} pcs.\n'
          'This marks the line short and moves to the next one.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('CANCEL'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: kError),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('MARK SHORT',
                style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    await LocalCacheService.queueScan('pick_scan', {
      'pick_list_id':  _activePick!.id,
      'line_id':       line.id,
      'part_no':       line.partNo,
      'unique_serial': null,
      'qty':           0.0,
      'was_manual':    false,
      'was_short':     true,
      'device_label':  _deviceLabel,
    });

    setState(() => _setActiveLine(null));
    _advanceToNextPending();
  }

  // ── Add manually ─────────────────────────────────────────
  Future<void> _showAddManuallyDialog() async {
    if (_activeLine == null) return;
    final partCtrl = TextEditingController(text: _activeLine!.partNo);
    final qtyCtrl  = TextEditingController(text: '1');

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Add Manually'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: partCtrl,
            decoration: const InputDecoration(labelText: 'Part No'),
            textCapitalization: TextCapitalization.characters,
          ),
          const SizedBox(height: 8),
          TextField(
            controller: qtyCtrl,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Qty'),
          ),
        ]),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('CANCEL'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('ADD'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final partNo = partCtrl.text.trim().toUpperCase();
    final qty    = int.tryParse(qtyCtrl.text.trim()) ?? 1;
    if (partNo.isEmpty || qty <= 0) return;

    await _commitPickScan(partNo, null, moq: qty, wasManual: true);
  }

  void _advanceToNextPending() {
    final effective = _effectiveLines;
    final next = effective.where((l) => l.isPending).firstOrNull;
    setState(() => _setActiveLine(next));
  }

  Future<void> _showCompleteCelebration() async {
    try {
      await DbService.completePickList(_activePick!.id);
      // Update cached pick status
      final cached = LocalCacheService.getPickList(_activePick!.id);
      if (cached != null) {
        final updated = Map.from(cached);
        final pick    = Map.from(updated['pick'] as Map);
        pick['status'] = 'DONE';
        updated['pick'] = pick;
        await LocalCacheService.cachePickList(
          Map.from(pick),
          List.from(updated['lines'] as List),
          Map<String, Map>.from(updated['bins'] as Map),
          Map<String, String>.from(updated['names'] as Map),
        );
      }
    } catch (_) {
      // Will be marked done when online
    }
    if (!mounted) return;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        backgroundColor: kSuccess,
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.check_circle_rounded, color: Colors.white, size: 72),
          const SizedBox(height: 16),
          const Text('PICK LIST DONE!',
              style: TextStyle(color: Colors.white, fontSize: 28,
                  fontWeight: FontWeight.w900), textAlign: TextAlign.center),
          const SizedBox(height: 8),
          Text(_activePick!.pickListNo,
              style: const TextStyle(color: Colors.white70, fontSize: 16)),
          const SizedBox(height: 24),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              setState(() {
                _activePick    = null;
                _lines         = [];
                _localProgress = {};
                _binMap        = {};
                _isOffline     = false;
                _lastSynced    = null;
                _setActiveLine(null);
              });
              _loadPickLists();
            },
            style: ElevatedButton.styleFrom(
                backgroundColor: Colors.white, foregroundColor: kSuccess),
            child: const Text('DONE',
                style: TextStyle(fontWeight: FontWeight.w800)),
          ),
        ]),
      ),
    );
    _vibrate();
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
            title: Text(_activePick?.pickListNo ?? 'PICK OUT'),
            leading: _activePick != null
                ? IconButton(
                    icon: const Icon(Icons.arrow_back_rounded),
                    onPressed: () => setState(() {
                      if (_activeLine != null) {
                        _setActiveLine(null);
                      } else {
                        _activePick    = null;
                        _lines         = [];
                        _localProgress = {};
                        _binMap        = {};
                        _isOffline     = false;
                        _lastSynced    = null;
                      }
                    }),
                  )
                : null,
            actions: [
              if (_activePick != null && _activeLine == null)
                IconButton(
                  icon: const Icon(Icons.refresh_rounded),
                  onPressed: () async {
                    setState(() => _loading = true);
                    try {
                      await DbService.downloadAndCachePickList(_activePick!.id);
                      _loadPickFromCache();
                    } catch (_) {}
                    setState(() => _loading = false);
                  },
                ),
            ],
            bottom: _activePick != null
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
              ? const Center(child: CircularProgressIndicator(color: kYellow))
              : _activePick == null
                  ? _buildPickListSelector()
                  : _activeLine == null
                      ? _buildLinesScreen()
                      : _buildScanScreen(),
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
        if (_showOverflow)  _buildOverflowAlert(),
        if (_showWrongBin)  _buildWrongBinAlert(),
        if (_showDuplicate) _buildDuplicateAlert(),
        if (_showWrongPart) _buildWrongPartAlert(),
      ]),
    );
  }

  // ── Pick list selector ────────────────────────────────────
  Widget _buildPickListSelector() {
    if (_pickLists.isEmpty) {
      return const Center(child: Text('No open pick lists',
          style: TextStyle(fontSize: 16, color: Colors.black45)));
    }
    return RefreshIndicator(
      color: kYellow,
      onRefresh: _loadPickLists,
      child: ListView.separated(
        padding: const EdgeInsets.all(16),
        itemCount: _pickLists.length,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (_, i) => _PickListCard(
          _pickLists[i], onTap: () => _claimAndOpen(_pickLists[i])),
      ),
    );
  }

  // ── Lines screen ─────────────────────────────────────────
  Widget _buildLinesScreen() {
    final effective = _effectiveLines;
    final pending   = effective.where((l) => l.isPending).length;
    final complete  = effective.where((l) => l.isComplete).length;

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

      LinearProgressIndicator(
        value: effective.isEmpty ? 0 : complete / effective.length,
        backgroundColor: Colors.black12, color: kYellow, minHeight: 6,
      ),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        color: kDark,
        child: Row(children: [
          Text('$complete/${effective.length} lines done',
              style: const TextStyle(color: Colors.white70, fontSize: 12)),
          const Spacer(),
          if (pending > 0)
            ElevatedButton(
              onPressed: _advanceToNextPending,
              style: ElevatedButton.styleFrom(
                  backgroundColor: kYellow, foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(
                      horizontal: 16, vertical: 6)),
              child: const Text('START PICKING',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
            ),
        ]),
      ),
      Expanded(
        child: ListView.separated(
          padding: const EdgeInsets.all(12),
          itemCount: effective.length,
          separatorBuilder: (_, __) => const SizedBox(height: 8),
          itemBuilder: (_, i) => _LineCard(effective[i],
            onTap: () => setState(() {
              _setActiveLine(effective[i]);
            }),
          ),
        ),
      ),
    ]);
  }

  // ── Scanning a line ───────────────────────────────────────
  Widget _buildScanScreen() {
    final line = _effectiveLines
        .where((l) => l.id == _activeLine!.id)
        .firstOrNull ?? _activeLine!;
    final picked  = (_localProgress[line.id] ?? line.pickedQty).toInt();
    final ordered = line.orderQty.toInt();

    return Column(children: [
      // BIN LOCATION
      Container(
        width: double.infinity,
        color: _binConfirmed ? kSuccess : kDark,
        padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 24),
        child: Column(children: [
          Text(_binConfirmed ? 'CONFIRMED ✓' : 'GO TO BIN',
              style: const TextStyle(color: Colors.white60,
                  fontSize: 12, letterSpacing: 1.5)),
          const SizedBox(height: 4),
          Text(line.binLocation ?? '—',
              style: const TextStyle(color: Colors.white, fontSize: 36,
                  fontWeight: FontWeight.w900, letterSpacing: 1)),
          if (!_binConfirmed)
            const Padding(padding: EdgeInsets.only(top: 8),
                child: Text('↑ Scan bin QR to confirm',
                    style: TextStyle(color: Colors.white54, fontSize: 13))),
        ]),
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

      // Part info + big counter
      Expanded(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(children: [
            _LineDetailCard(line),
            const SizedBox(height: 12),

            // Big counter
            Container(
              padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 24),
              decoration: BoxDecoration(
                color: picked >= ordered ? kSuccess.withValues(alpha: 0.1)
                    : Colors.black.withValues(alpha: 0.04),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: picked >= ordered
                      ? kSuccess.withValues(alpha: 0.4) : Colors.black12,
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text('$picked',
                      style: TextStyle(
                        fontSize: 72,
                        fontWeight: FontWeight.w900,
                        color: picked >= ordered ? kSuccess : kDark,
                        height: 1,
                      )),
                  const SizedBox(width: 8),
                  Text('/ $ordered',
                      style: const TextStyle(
                          fontSize: 28, color: Colors.black45,
                          fontWeight: FontWeight.w600)),
                ],
              ),
            ),
            const SizedBox(height: 8),

            // Progress bar
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(
                value: ordered > 0 ? (picked / ordered).clamp(0.0, 1.0) : 0,
                backgroundColor: Colors.black12,
                color: line.isExcess ? kError : kSuccess,
                minHeight: 10,
              ),
            ),
            const SizedBox(height: 16),

            // Action buttons
            Row(children: [
              Expanded(
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.warning_amber_rounded, size: 18),
                  label: const Text('MARK SHORT'),
                  onPressed: _showMarkShortDialog,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: kError,
                    side: BorderSide(color: kError.withValues(alpha: 0.5)),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.edit_rounded, size: 18),
                  label: const Text('ADD MANUALLY'),
                  onPressed: _showAddManuallyDialog,
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                ),
              ),
            ]),

            // Scan feed
            if (_scanFeed.isNotEmpty) ...[
              const SizedBox(height: 12),
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Recent scans',
                    style: TextStyle(fontSize: 11, color: Colors.black45,
                        letterSpacing: 0.5)),
                const SizedBox(height: 4),
                Wrap(spacing: 6, runSpacing: 4,
                  children: _scanFeed.map((s) => Chip(
                    label: Text(s,
                        style: const TextStyle(fontSize: 11,
                            fontFamily: 'monospace')),
                    backgroundColor: kSuccess.withValues(alpha: 0.1),
                    side: BorderSide(color: kSuccess.withValues(alpha: 0.3)),
                    padding: EdgeInsets.zero,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.compact,
                  )).toList(),
                ),
              ]),
            ],
          ]),
        ),
      ),
    ]);
  }

  // ── Overflow alert ────────────────────────────────────────
  Widget _buildOverflowAlert() {
    final el = _activeLine != null
        ? _effectiveLines.where((l) => l.id == _activeLine!.id).firstOrNull
        : null;
    return _FullScreenAlert(
      color: const Color(0xFF991B1B),
      icon: Icons.warning_rounded,
      title: '🚨  TOO MANY!',
      lines: [
        'Order is for ${el?.orderQty.toInt()} pieces only.',
        'You picked: ${((_localProgress[el?.id ?? ''] ?? el?.pickedQty ?? 0) + 1).toInt()}',
        if (el?.partName != null) 'Part: ${el!.partName}',
      ],
      leftLabel: 'REMOVE LAST',
      rightLabel: 'KEEP + NOTIFY',
      onLeft:  () => setState(() => _showOverflow = false),
      onRight: () => _commitPickScan(
          _activeLine!.partNo, null, keepExtra: true),
    );
  }

  // ── Wrong bin alert ───────────────────────────────────────
  Widget _buildWrongBinAlert() => _FullScreenAlert(
    color: const Color(0xFF92400E),
    icon: Icons.wrong_location_rounded,
    title: '⚠️  WRONG SHELF?',
    lines: [
      'This part goes to: ${_activeLine?.binLocation ?? "?"}',
      'You scanned: $_scannedBin',
    ],
    leftLabel: 'SCAN AGAIN',
    rightLabel: 'PLACE HERE ANYWAY',
    onLeft:  () => setState(() => _showWrongBin = false),
    onRight: () => setState(() { _showWrongBin = false; _binConfirmed = true; }),
  );

  // ── Duplicate alert ───────────────────────────────────────
  Widget _buildDuplicateAlert() => _FullScreenAlert(
    color: const Color(0xFF92400E),
    icon: Icons.content_copy_rounded,
    title: '⚠️  ALREADY SCANNED',
    lines: const ['This exact box was already picked.'],
    leftLabel: 'CANCEL',
    rightLabel: 'FORCE ADD',
    onLeft:  () => setState(() => _showDuplicate = false),
    onRight: () => _commitPickScan(_activeLine!.partNo, null),
  );

  // ── Wrong part alert ──────────────────────────────────────
  Widget _buildWrongPartAlert() => _FullScreenAlert(
    color: const Color(0xFF1E3A5F),
    icon: Icons.qr_code_2_rounded,
    title: '🚫  WRONG PART!',
    lines: [
      'Expected: ${_activeLine?.partNo ?? "?"}',
      'You scanned: $_wrongPartNo',
    ],
    leftLabel: 'DISMISS',
    rightLabel: 'FORCE ADD',
    onLeft:  () => setState(() => _showWrongPart = false),
    onRight: () {
      setState(() => _showWrongPart = false);
      _commitPickScan(_wrongPartNo, null, wasManual: true);
    },
  );
}

// ── Shared full-screen alert ──────────────────────────────────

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

class _PickListCard extends StatelessWidget {
  final PickList     pl;
  final VoidCallback onTap;
  const _PickListCard(this.pl, {required this.onTap});

  @override
  Widget build(BuildContext context) {
    final statusColor = pl.isInProgress ? Colors.amber
        : pl.isDone ? Colors.green : Colors.grey;
    return Container(
      decoration: BoxDecoration(color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: statusColor.withValues(alpha: 0.4))),
      child: InkWell(borderRadius: BorderRadius.circular(12), onTap: onTap,
          child: Padding(padding: const EdgeInsets.all(14), child: Column(
              crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text(pl.pickListNo, style: const TextStyle(
                  fontSize: 16, fontWeight: FontWeight.w800))),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: statusColor.withValues(alpha: 0.4))),
                child: Text(pl.status, style: TextStyle(
                    fontSize: 10, fontWeight: FontWeight.w700,
                    color: statusColor)),
              ),
            ]),
            if (pl.partyName != null) ...[
              const SizedBox(height: 4),
              Text(pl.partyName!, style: const TextStyle(
                  fontSize: 13, color: Colors.black54)),
            ],
            if (pl.isInProgress)
              const Padding(padding: EdgeInsets.only(top: 6),
                  child: Text('Someone is working this',
                      style: TextStyle(fontSize: 11,
                          color: Colors.amber, fontWeight: FontWeight.w600))),
          ]))),
    );
  }
}

class _LineCard extends StatelessWidget {
  final PickListLine line;
  final VoidCallback onTap;
  const _LineCard(this.line, {required this.onTap});

  Color get _statusColor => line.isComplete ? Colors.green
      : line.isExcess ? kError
      : line.status == 'PARTIAL' ? Colors.amber
      : Colors.grey;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _statusColor.withValues(alpha: 0.3))),
    child: InkWell(borderRadius: BorderRadius.circular(10), onTap: onTap,
        child: Padding(padding: const EdgeInsets.all(12), child: Row(children: [
      Container(width: 4, height: 48,
          decoration: BoxDecoration(color: _statusColor,
              borderRadius: BorderRadius.circular(2))),
      const SizedBox(width: 10),
      Expanded(child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(line.binLocation ?? '—',
            style: const TextStyle(fontSize: 22,
                fontWeight: FontWeight.w900, color: kDark)),
        Text(line.partName ?? line.partNo,
            style: const TextStyle(fontSize: 13)),
        Text(line.partNo, style: const TextStyle(
            fontSize: 11, color: Colors.black38, fontFamily: 'monospace')),
      ])),
      Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Text('${line.pickedQty.toInt()}/${line.orderQty.toInt()}',
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        SizedBox(width: 80, child: LinearProgressIndicator(
          value: line.progress, minHeight: 6,
          backgroundColor: Colors.black12, color: _statusColor,
        )),
      ]),
    ]))),
  );
}

class _LineDetailCard extends StatelessWidget {
  final PickListLine line;
  const _LineDetailCard(this.line);

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.black12)),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (line.partName != null)
        Text(line.partName!, style: const TextStyle(
            fontSize: 18, fontWeight: FontWeight.w700)),
      const SizedBox(height: 4),
      Text(line.partNo, style: const TextStyle(
          fontSize: 13, fontFamily: 'monospace', color: Colors.black54)),
      if (line.binLocation != null) ...[
        const SizedBox(height: 4),
        Text('Bin: ${line.binLocation}',
            style: const TextStyle(fontSize: 12, color: Colors.black45)),
      ],
    ]),
  );
}
