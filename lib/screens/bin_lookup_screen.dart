// lib/screens/bin_lookup_screen.dart
// Scan a warehouse bin QR sticker OR a Hero box barcode →
// shows all parts assigned to that bin with Marg stock qty and last audit count.

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import '../main.dart';
import '../models/models.dart';
import '../services/barcode_parser.dart';
import '../services/db_service.dart';
import '../services/local_cache_service.dart';

class BinLookupScreen extends StatefulWidget {
  const BinLookupScreen({super.key});
  @override
  State<BinLookupScreen> createState() => _BinLookupScreenState();
}

class _BinLookupScreenState extends State<BinLookupScreen> {
  // ── Camera ────────────────────────────────────────────────
  late final MobileScannerController _camera;

  // ── HID keyboard wedge ────────────────────────────────────
  final FocusNode    _wedgeFocus = FocusNode();
  final StringBuffer _wedgeBuf  = StringBuffer();
  Timer?             _wedgeTimer;

  // ── Bin result state ──────────────────────────────────────
  BinInfo?         _bin;
  List<_BinPart>   _parts       = [];
  _AuditRef?       _auditRef;
  Map<String, int> _auditCounts = {};

  // ── Part-lookup "no bin" state ────────────────────────────
  bool    _noBinForPart  = false;
  String  _noBinPartNo   = '';
  String  _noBinPartName = '';

  // ── Context: which part triggered this lookup ─────────────
  String? _forPartNo;

  bool    _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _camera = MobileScannerController(
      detectionSpeed: DetectionSpeed.noDuplicates,
      returnImage: false,
      formats: [BarcodeFormat.qrCode, BarcodeFormat.code128],
    );
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _wedgeFocus.requestFocus());
  }

  @override
  void dispose() {
    _camera.dispose();
    _wedgeFocus.dispose();
    _wedgeTimer?.cancel();
    super.dispose();
  }

  // ── HID input ─────────────────────────────────────────────
  void _onKey(KeyEvent event) {
    final isTrigger =
        event.logicalKey.keyId == 0x100070068 ||
        event.logicalKey.keyId == 293 ||
        event.logicalKey.keyId == 294 ||
        event.physicalKey.usbHidUsage == 0x70068;
    if (isTrigger && event is KeyDownEvent) {
      _camera.start();
      return;
    }
    if (event is! KeyDownEvent) return;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      _flush();
      return;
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
    if (raw.length > 2) _onScan(raw);
  }

  // ── Scan router ───────────────────────────────────────────
  void _onScan(String raw) {
    final parsed = BarcodeParser.parseAuto(raw);
    if (parsed is ParsedPartBarcode && parsed.isValid) {
      _lookupByPartNo(parsed.partNo);
    } else if (parsed is ParsedBinBarcode) {
      _lookupBin(parsed.binCode);
    }
  }

  // ── Part-barcode path: look up which bin holds the part ───
  Future<void> _lookupByPartNo(String partNo) async {
    if (_loading) return;
    _resetState(forPartNo: partNo);

    try {
      final bins = await DbService.fetchBinsForPart(partNo);
      if (!mounted) return;

      if (bins.isEmpty) {
        final name = await DbService.fetchPartName(partNo) ??
            LocalCacheService.getPartName(partNo) ?? '';
        if (!mounted) return;
        setState(() {
          _noBinForPart  = true;
          _noBinPartNo   = partNo;
          _noBinPartName = name;
          _loading       = false;
        });
        return;
      }

      // Use the primary bin (first result)
      await _loadBinDetail(bins.first);
    } catch (e) {
      if (mounted) setState(() { _error = e.toString(); _loading = false; });
    }
  }

  // ── Bin-QR path: look up bin by QR code ───────────────────
  Future<void> _lookupBin(String qrCode) async {
    if (_loading) return;
    _resetState();

    try {
      final bin = await DbService.fetchBinByQr(qrCode);
      if (!mounted) return;

      if (bin == null) {
        setState(() { _error = 'Bin not found: $qrCode'; _loading = false; });
        return;
      }

      await _loadBinDetail(bin);
    } catch (e) {
      if (mounted) setState(() { _error = e.toString(); _loading = false; });
    }
  }

  // ── Shared: load parts + audit data for a known bin ───────
  Future<void> _loadBinDetail(BinInfo bin) async {
    final partNos = <String>{
      if (bin.primaryPartNo != null) bin.primaryPartNo!,
      ...bin.assignedPartNos,
    }.toList();

    List<_BinPart> parts = [];
    if (partNos.isNotEmpty) {
      final rows = await DbService.fetchPartsWithStock(partNos);
      final rowMap = <String, Map<String, dynamic>>{
        for (final r in rows) r['part_no'] as String: r,
      };
      for (final pn in partNos) {
        final row = rowMap[pn];
        String name = '';
        if (row != null) {
          for (final col in ['b_parts_name', 'manual_desc',
                             'market_name',  'official_desc']) {
            final v = row[col] as String?;
            if (v != null && v.isNotEmpty) { name = v; break; }
          }
        }
        name = name.isNotEmpty ? name
            : LocalCacheService.getPartName(pn) ?? '';
        final stockQty = row?['stock_qty'] as int?;
        parts.add(_BinPart(partNo: pn, partName: name, stockQty: stockQty));
      }
      parts.sort((a, b) {
        final aP = a.partNo == bin.primaryPartNo ? 0 : 1;
        final bP = b.partNo == bin.primaryPartNo ? 0 : 1;
        return aP.compareTo(bP);
      });
    }

    _AuditRef? auditRef;
    Map<String, int> auditCounts = {};
    if (partNos.isNotEmpty) {
      try {
        final sessionRow = await DbService.fetchLatestClosedAuditSession();
        if (sessionRow != null) {
          auditRef = _AuditRef(
            id:       sessionRow['id']        as String,
            name:     sessionRow['name']      as String,
            closedAt: sessionRow['closed_at'] as String? ?? '',
          );
          auditCounts = await DbService.fetchAuditCountsForParts(
              auditRef.id, partNos);
        }
      } catch (_) {
        // Offline — Marg stock only
      }
    }

    if (!mounted) return;
    setState(() {
      _bin         = bin;
      _parts       = parts;
      _auditRef    = auditRef;
      _auditCounts = auditCounts;
      _loading     = false;
    });
  }

  void _resetState({String? forPartNo}) {
    setState(() {
      _loading      = true;
      _error        = null;
      _bin          = null;
      _parts        = [];
      _auditRef     = null;
      _auditCounts  = {};
      _noBinForPart = false;
      _noBinPartNo  = '';
      _noBinPartName = '';
      _forPartNo    = forPartNo;
    });
  }

  void _reset() => setState(() {
    _loading      = false;
    _error        = null;
    _bin          = null;
    _parts        = [];
    _auditRef     = null;
    _auditCounts  = {};
    _noBinForPart = false;
    _noBinPartNo  = '';
    _noBinPartName = '';
    _forPartNo    = null;
  });

  // ── Build ─────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return KeyboardListener(
      focusNode: _wedgeFocus,
      onKeyEvent: _onKey,
      child: Scaffold(
        backgroundColor: kBg,
        appBar: AppBar(
          title: Text(_forPartNo != null
              ? 'Bins for $_forPartNo'
              : 'BIN LOOKUP'),
          actions: [
            if (_bin != null || _error != null || _noBinForPart)
              IconButton(
                icon: const Icon(Icons.qr_code_scanner_rounded),
                tooltip: 'Scan another',
                onPressed: _reset,
              ),
          ],
        ),
        body: Column(children: [
          SizedBox(
            height: 150,
            child: MobileScanner(
              controller: _camera,
              onDetect: (capture) {
                final raw = capture.barcodes.firstOrNull?.rawValue;
                if (raw != null) _onScan(raw);
              },
            ),
          ),
          Expanded(child: _buildBody()),
        ]),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(color: kYellow));
    }

    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.search_off_rounded,
                size: 48, color: Colors.black26),
            const SizedBox(height: 12),
            Text(_error!,
                style: const TextStyle(color: Colors.black54, fontSize: 14),
                textAlign: TextAlign.center),
            const SizedBox(height: 16),
            OutlinedButton(onPressed: _reset, child: const Text('Try again')),
          ]),
        ),
      );
    }

    // Part scanned but no bin assigned
    if (_noBinForPart) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                  color: Colors.red.shade50,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.red.shade200)),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.location_off_rounded,
                    size: 48, color: Colors.red.shade400),
                const SizedBox(height: 12),
                Text(_noBinPartNo,
                    style: const TextStyle(
                        fontSize: 16, fontFamily: 'monospace',
                        fontWeight: FontWeight.w700)),
                if (_noBinPartName.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(_noBinPartName,
                      style: TextStyle(
                          fontSize: 13, color: Colors.grey.shade600),
                      textAlign: TextAlign.center),
                ],
                const SizedBox(height: 12),
                Text('No bin assigned',
                    style: TextStyle(
                        fontSize: 15, fontWeight: FontWeight.w700,
                        color: Colors.red.shade700)),
                const SizedBox(height: 4),
                Text('Contact biller to assign a bin location',
                    style: TextStyle(
                        fontSize: 12, color: Colors.red.shade400),
                    textAlign: TextAlign.center),
              ]),
            ),
            const SizedBox(height: 20),
            OutlinedButton(onPressed: _reset, child: const Text('Scan again')),
          ]),
        ),
      );
    }

    if (_bin == null) {
      return const Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.qr_code_scanner_rounded,
              size: 56, color: Colors.black26),
          SizedBox(height: 12),
          Text('Scan a bin QR sticker or Hero box barcode',
              style: TextStyle(fontSize: 15, color: Colors.black45,
                  fontWeight: FontWeight.w500),
              textAlign: TextAlign.center),
          SizedBox(height: 4),
          Text('Camera above · Honeywell scanner supported',
              style: TextStyle(fontSize: 12, color: Colors.black38)),
        ]),
      );
    }

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _buildBinHeader(),
        const SizedBox(height: 12),
        if (_parts.isEmpty)
          _buildEmptyBinCard()
        else
          ..._parts.map(_buildPartCard),
        const SizedBox(height: 80),
      ],
    );
  }

  Widget _buildBinHeader() {
    final bin = _bin!;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
          color: kDark, borderRadius: BorderRadius.circular(14)),
      child: Row(children: [
        Expanded(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(bin.displayLabel,
              style: const TextStyle(fontSize: 28,
                  fontWeight: FontWeight.w900, color: Colors.white)),
          if (bin.rack != null)
            Text(
              'Rack ${bin.rack}'
              '${bin.shelf != null ? " · Shelf ${bin.shelf}" : ""}',
              style: const TextStyle(fontSize: 13, color: Colors.white54),
            ),
          if (_forPartNo != null)
            Text('Primary bin for $_forPartNo',
                style: const TextStyle(fontSize: 11, color: Colors.white38)),
        ])),
        Text(
          '${_parts.length} part${_parts.length == 1 ? "" : "s"}',
          style: const TextStyle(fontSize: 13, color: Colors.white38),
        ),
      ]),
    );
  }

  Widget _buildEmptyBinCard() => Container(
    padding: const EdgeInsets.all(20),
    decoration: BoxDecoration(
        color: Colors.amber.shade50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.amber.shade300)),
    child: Column(children: [
      Icon(Icons.inventory_2_outlined,
          size: 40, color: Colors.amber.shade700),
      const SizedBox(height: 10),
      const Text('Empty bin',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
      const SizedBox(height: 6),
      Text(_bin!.displayLabel,
          style: const TextStyle(
              fontSize: 28, fontWeight: FontWeight.w900, color: kDark)),
      const SizedBox(height: 4),
      const Text('No parts assigned to this location',
          style: TextStyle(fontSize: 13, color: Colors.black54),
          textAlign: TextAlign.center),
      const SizedBox(height: 6),
      Text('Contact biller to assign parts',
          style: TextStyle(fontSize: 12, color: Colors.amber.shade700),
          textAlign: TextAlign.center),
    ]),
  );

  Widget _buildPartCard(_BinPart part) {
    final auditCount = _auditCounts[part.partNo];
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.black12)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(part.partNo,
            style: const TextStyle(
                fontSize: 11, fontFamily: 'monospace',
                fontWeight: FontWeight.w700, color: Colors.black45,
                letterSpacing: 0.5)),
        if (part.partName.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(part.partName,
              style: const TextStyle(
                  fontSize: 15, fontWeight: FontWeight.w600)),
        ],
        const SizedBox(height: 10),
        Row(children: [
          if (part.stockQty != null)
            _StockBadge(
              label: 'Marg stock',
              count: part.stockQty!,
              color: Colors.grey.shade600,
            ),
          if (part.stockQty != null && auditCount != null)
            const SizedBox(width: 20),
          if (auditCount != null)
            _StockBadge(
              label: 'Last audit',
              count: auditCount,
              color: const Color(0xFF1D4ED8),
            ),
        ]),
        if (auditCount != null && _auditRef != null) ...[
          const SizedBox(height: 6),
          Text(
            'from ${_auditRef!.name} · ${_auditRef!.shortDate}',
            style: const TextStyle(fontSize: 11, color: Colors.black38),
          ),
        ],
      ]),
    );
  }
}

// ── Data classes ───────────────────────────────────────────────

class _BinPart {
  final String partNo;
  final String partName;
  final int?   stockQty;
  const _BinPart({
    required this.partNo,
    required this.partName,
    this.stockQty,
  });
}

class _AuditRef {
  final String id;
  final String name;
  final String closedAt;
  const _AuditRef({
    required this.id,
    required this.name,
    required this.closedAt,
  });

  String get shortDate {
    try {
      final dt = DateTime.parse(closedAt).toLocal();
      return '${dt.day} ${_kMonths[dt.month - 1]}';
    } catch (_) {
      return closedAt.length >= 10 ? closedAt.substring(0, 10) : closedAt;
    }
  }

  static const _kMonths = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
}

// ── Small widget ───────────────────────────────────────────────

class _StockBadge extends StatelessWidget {
  final String label;
  final int    count;
  final Color  color;
  const _StockBadge({
    required this.label,
    required this.count,
    required this.color,
  });

  @override
  Widget build(BuildContext context) => Column(
      crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text(label.toUpperCase(),
        style: TextStyle(
            fontSize: 9, fontWeight: FontWeight.w700,
            letterSpacing: 0.8,
            color: color.withValues(alpha: 0.7))),
    Text('$count pcs',
        style: TextStyle(
            fontSize: 18, fontWeight: FontWeight.w800, color: color)),
  ]);
}
