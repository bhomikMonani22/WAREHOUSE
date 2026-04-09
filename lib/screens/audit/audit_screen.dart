// lib/screens/audit/audit_screen.dart
// Shelf-first audit flow: select session → scan shelf QR → scan parts.
// Wrong-shelf detection: warns when a part's home bin is on a different shelf.

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../theme/app_theme.dart';
import '../../services/feedback_service.dart';
import '../../services/mode_service.dart';
import '../../services/device_service.dart';
import '../../services/local_cache_service.dart';
import '../../services/db_service.dart';
import '../../services/barcode_parser.dart';
import '../../widgets/scan_flash.dart';

enum _Phase { selectSession, scanShelf, scanParts }

class AuditScreen extends StatefulWidget {
  const AuditScreen({super.key});
  @override
  State<AuditScreen> createState() => _AuditScreenState();
}

class _AuditScreenState extends State<AuditScreen>
    with WidgetsBindingObserver {

  _Phase _phase = _Phase.selectSession;

  // Session
  String?           _sessionId;
  String?           _sessionName;
  List<Map<String,dynamic>> _sessions = [];
  bool              _loadingSessions  = false;

  // Shelf
  String?      _currentShelf;
  Set<String>  _shelfPartNos = {};   // parts that belong on this shelf

  // Counts
  final Map<String, int> _counts  = {};  // partNo → count this session
  final Set<String>      _serials = {};  // dedup
  final List<Map<String,dynamic>> _wrongShelf = [];

  // UI state
  bool   _isProcessing = false;
  bool   _manualMode   = false;
  bool   _showDup      = false;
  String _dupPartNo    = '';

  final _manualCtrl = TextEditingController();
  final GlobalKey<ScanFlashState> _flashKey = GlobalKey();
  final FocusNode _focusNode = FocusNode();
  final StringBuffer _wedgeBuf = StringBuffer();
  Timer? _wedgeTimer;
  String _deviceLabel = 'EDA52';

  static const _triggerKeys = {293, 294};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
  }

  Future<void> _init() async {
    _deviceLabel = await DeviceService.getDeviceLabel();
    await _loadSessions();
    WidgetsBinding.instance.addPostFrameCallback(
        (_) => _focusNode.requestFocus());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _focusNode.requestFocus();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _wedgeTimer?.cancel();
    _focusNode.dispose();
    _manualCtrl.dispose();
    super.dispose();
  }

  // ── Session management ────────────────────────────────────
  Future<void> _loadSessions() async {
    if (mounted) setState(() => _loadingSessions = true);
    try {
      final list = await DbService.fetchAuditSessions();
      if (mounted) {
        setState(() {
          _sessions = list
              .where((s) => s.isOpen)
              .map((s) => {
                    'id':           s.id,
                    'name':         s.name,
                    'parts_counted': s.partsCounted,
                    'total_pieces': s.totalPieces,
                  })
              .toList();
          _loadingSessions = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loadingSessions = false);
    }
  }

  Future<void> _selectSession(String id, String name) async {
    await ModeService.enter(WorkerMode.audit, id);
    if (mounted) {
      setState(() {
        _sessionId   = id;
        _sessionName = name;
        _phase       = _Phase.scanShelf;
      });
    }
    DeviceService.heartbeat('audit', id);
    WidgetsBinding.instance.addPostFrameCallback(
        (_) => _focusNode.requestFocus());
  }

  Future<void> _showCreateSession() async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: kCard,
        title: const Text('New Audit Session',
          style: TextStyle(color: Colors.white)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          style: const TextStyle(color: Colors.white, fontSize: 18),
          decoration: const InputDecoration(
            hintText: 'e.g. April 2026',
            hintStyle: TextStyle(color: kMuted))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context),
            child: const Text('CANCEL',
              style: TextStyle(color: kMuted))),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, ctrl.text.trim()),
            child: const Text('CREATE')),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    try {
      final s = await DbService.createAuditSession(name);
      await _selectSession(s.id, s.name);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Failed: $e'),
          backgroundColor: kError));
      }
    }
  }

  // ── HID keyboard wedge ────────────────────────────────────
  void _onKey(KeyEvent event) {
    if (event is! KeyDownEvent) return;
    final keyId = event.logicalKey.keyId;
    if (_triggerKeys.contains(keyId)) { _flush(); return; }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      _flush(); return;
    }
    final ch = event.character;
    if (ch != null && ch.isNotEmpty) {
      _wedgeBuf.write(ch);
      _wedgeTimer?.cancel();
      _wedgeTimer =
          Timer(const Duration(milliseconds: 200), _flush);
    }
  }

  void _flush() {
    final raw = _wedgeBuf.toString().trim();
    _wedgeBuf.clear();
    _wedgeTimer?.cancel();
    if (raw.length > 2) _handleScan(raw);
  }

  void _handleScan(String raw) {
    if (_isProcessing) return;
    if (_manualMode) return;
    switch (_phase) {
      case _Phase.selectSession: break;
      case _Phase.scanShelf:  _onShelfScanned(raw);  break;
      case _Phase.scanParts:  _onPartScanned(raw);   break;
    }
  }

  // ── Shelf scan ────────────────────────────────────────────
  Future<void> _onShelfScanned(String raw) async {
    if (_isProcessing) return;
    _isProcessing = true;
    final shelfId = raw.trim().toUpperCase();

    // Load parts that belong on this shelf (for wrong-shelf detection)
    Set<String> parts = {};
    try {
      final db = Supabase.instance.client;
      // Match by shelf column or exact bin qr_code
      final res = await db
          .from('warehouse_bins')
          .select('primary_part_no, assigned_part_nos')
          .or('shelf.eq.$shelfId,qr_code.eq.$raw')
          .eq('is_active', true);
      for (final row in res as List) {
        final pn = row['primary_part_no'] as String?;
        if (pn != null) parts.add(pn);
        for (final ap in (row['assigned_part_nos'] as List?) ?? []) {
          parts.add(ap as String);
        }
      }
    } catch (_) {
      // Offline — skip wrong-shelf detection
    }

    if (mounted) {
      setState(() {
        _currentShelf = shelfId;
        _shelfPartNos = parts;
        _phase        = _Phase.scanParts;
        _isProcessing = false;
        _showDup      = false;
      });
    } else {
      _isProcessing = false;
    }
    FeedbackService.success();
    _flashKey.currentState?.success();
    WidgetsBinding.instance.addPostFrameCallback(
        (_) => _focusNode.requestFocus());
  }

  // ── Part scan ─────────────────────────────────────────────
  Future<void> _onPartScanned(String raw) async {
    if (_isProcessing) return;
    _isProcessing = true;

    try {
      // If it looks like a shelf QR, switch shelf
      final partResult = BarcodeParser.parsePartQr(raw);
      if (partResult == null || !partResult.isValid) {
        // Treat as new shelf
        _isProcessing = false;
        await _onShelfScanned(raw);
        return;
      }

      final partNo = partResult.partNo;
      final serial = partResult.uniqueSerial;

      // Dedup
      if (_serials.contains(serial)) {
        FeedbackService.duplicate();
        _flashKey.currentState?.warning();
        if (mounted) setState(() { _showDup = true; _dupPartNo = partNo; });
        return;
      }

      // Wrong-shelf detection
      final wrongShelf = _shelfPartNos.isNotEmpty &&
          !_shelfPartNos.contains(partNo);

      if (wrongShelf) {
        FeedbackService.warning();
        _flashKey.currentState?.warning();
        if (mounted) {
          _wrongShelf.add({
            'part_no': partNo,
            'serial':  serial,
            'shelf':   _currentShelf,
          });
        }
      } else {
        FeedbackService.success();
        _flashKey.currentState?.success();
      }

      // Record locally first
      _serials.add(serial);
      if (mounted) {
        setState(() {
          _counts[partNo] = (_counts[partNo] ?? 0) + 1;
          _showDup = false;
        });
      }

      // Persist
      await _commitScan(partNo, serial, wrongShelf);

    } finally {
      await Future.delayed(const Duration(milliseconds: 200));
      if (mounted) {
        setState(() => _isProcessing = false);
      } else {
        _isProcessing = false;
      }
    }
  }

  Future<void> _commitScan(
      String partNo, String serial, bool wrongShelf) async {
    try {
      await DbService.insertAuditCount(
        sessionId:    _sessionId!,
        partNo:       partNo,
        uniqueSerial: serial,
        deviceLabel:  _deviceLabel,
        shelfQr:      _currentShelf,
        wrongShelf:   wrongShelf,
      );
    } catch (_) {
      await LocalCacheService.queueScan('audit_count', {
        'session_id':    _sessionId,
        'part_no':       partNo,
        'unique_serial': serial,
        'shelf_qr':      _currentShelf,
        'wrong_shelf':   wrongShelf,
        'device_label':  _deviceLabel,
      });
    }
  }

  Future<void> _submitManual() async {
    final text = _manualCtrl.text.trim().toUpperCase();
    if (text.isEmpty) return;
    _manualCtrl.clear();
    if (mounted) setState(() => _manualMode = false);
    await _onPartScanned(text);
  }

  Future<void> _endSession() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: kCard,
        title: const Text('End Session?',
          style: TextStyle(color: Colors.white)),
        content: Text(
          '${_counts.length} parts · '
          '${_serials.length} pieces scanned\n'
          '${_wrongShelf.length} wrong-shelf warnings.',
          style: const TextStyle(color: Colors.white70)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false),
            child: const Text('KEEP SCANNING',
              style: TextStyle(color: kMuted))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: kSuccess),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('END SESSION',
              style: TextStyle(color: Colors.black,
                fontWeight: FontWeight.w800))),
        ],
      ),
    );
    if (confirm != true) return;
    try {
      await DbService.closeAuditSession(_sessionId!);
    } catch (_) {}
    await ModeService.exit();
    if (mounted) Navigator.pop(context);
  }

  // ── Build ─────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return ScanFlash(
      key: _flashKey,
      child: KeyboardListener(
        focusNode: _focusNode,
        onKeyEvent: _onKey,
        child: Scaffold(
          backgroundColor: kBg,
          body: SafeArea(child: _buildBody()),
        ),
      ),
    );
  }

  Widget _buildBody() {
    switch (_phase) {
      case _Phase.selectSession: return _buildSelectSession();
      case _Phase.scanShelf:     return _buildScanShelf();
      case _Phase.scanParts:     return _buildScanParts();
    }
  }

  // ── Phase 1: select session ───────────────────────────────
  Widget _buildSelectSession() {
    return Column(children: [
      _appBar('AUDIT', onBack: () => Navigator.pop(context)),
      Expanded(child: _loadingSessions
        ? const Center(child: CircularProgressIndicator(color: kYellow))
        : ListView(padding: const EdgeInsets.all(16), children: [
            PrimaryBtn(
              label: '+ NEW SESSION',
              onTap: _showCreateSession),
            const SizedBox(height: 20),
            if (_sessions.isEmpty)
              const Center(child: Padding(
                padding: EdgeInsets.only(top: 40),
                child: Text('No open sessions',
                  style: TextStyle(color: kMuted, fontSize: 16))))
            else ...[
              const Text('OPEN SESSIONS',
                style: TextStyle(fontSize: 12, color: kMuted,
                  fontWeight: FontWeight.w700, letterSpacing: 1.5)),
              const SizedBox(height: 12),
              ..._sessions.map((s) => _SessionTile(
                name:   s['name'] as String,
                parts:  s['parts_counted'] as int,
                pieces: s['total_pieces'] as int,
                onTap:  () => _selectSession(
                    s['id'] as String, s['name'] as String),
              )),
            ],
          ])),
    ]);
  }

  // ── Phase 2: scan shelf ───────────────────────────────────
  Widget _buildScanShelf() {
    return Column(children: [
      _appBar('AUDIT · ${_sessionName ?? ''}',
        onBack: () => setState(() => _phase = _Phase.selectSession)),
      Expanded(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(32),
                decoration: BoxDecoration(
                  color: kCard,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: kYellow, width: 2)),
                child: const Column(children: [
                  Text('📦', style: TextStyle(fontSize: 64)),
                  SizedBox(height: 16),
                  Text('SCAN SHELF QR',
                    style: TextStyle(fontSize: 28,
                      fontWeight: FontWeight.w900,
                      color: kYellow, letterSpacing: 1)),
                  SizedBox(height: 8),
                  Text(
                    'Point scanner at the shelf label\n'
                    'to start counting this shelf',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 15, color: kMuted)),
                ])),
              const SizedBox(height: 32),
              GhostBtn(
                label: 'ENTER SHELF MANUALLY',
                borderColor: kMuted,
                onTap: () => _showManualShelf()),
            ],
          ),
        ),
      ),
    ]);
  }

  void _showManualShelf() async {
    final ctrl = TextEditingController();
    final val = await showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: kCard,
        title: const Text('Enter Shelf ID',
          style: TextStyle(color: Colors.white)),
        content: TextField(
          controller: ctrl, autofocus: true,
          textCapitalization: TextCapitalization.characters,
          style: const TextStyle(
            color: Colors.white, fontFamily: 'monospace', fontSize: 20),
          decoration: const InputDecoration(
            hintText: 'e.g. SHELF-A1',
            hintStyle: TextStyle(color: kMuted))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context),
            child: const Text('CANCEL',
              style: TextStyle(color: kMuted))),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, ctrl.text.trim()),
            child: const Text('OK')),
        ],
      ),
    );
    if (val != null && val.isNotEmpty) {
      await _onShelfScanned(val);
    }
  }

  // ── Phase 3: scan parts ───────────────────────────────────
  Widget _buildScanParts() {
    final totalPieces = _serials.length;
    final totalParts  = _counts.length;
    final wrongCount  = _wrongShelf.length;

    return Column(children: [
      _appBar('AUDIT · ${_sessionName ?? ''}',
        onBack: () => setState(() {
          _phase = _Phase.scanShelf;
          _showDup = false;
        })),

      // Shelf banner
      Container(
        color: kSurface,
        padding: const EdgeInsets.symmetric(
          horizontal: 16, vertical: 10),
        child: Row(children: [
          const Icon(Icons.shelves, color: kYellow, size: 18),
          const SizedBox(width: 8),
          Text('SHELF: $_currentShelf',
            style: const TextStyle(
              fontSize: 16, fontWeight: FontWeight.w800,
              color: kYellow, fontFamily: 'monospace')),
          const Spacer(),
          GestureDetector(
            onTap: () => setState(() {
              _phase   = _Phase.scanShelf;
              _showDup = false;
            }),
            child: const Text('CHANGE',
              style: TextStyle(
                fontSize: 13, color: kMuted,
                decoration: TextDecoration.underline))),
        ])),

      // Counts summary
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        child: Row(children: [
          _CountChip(label: 'PARTS',  value: totalParts,  color: kYellow),
          const SizedBox(width: 10),
          _CountChip(label: 'PIECES', value: totalPieces, color: kSuccess),
          if (wrongCount > 0) ...[
            const SizedBox(width: 10),
            _CountChip(label: 'WRONG SHELF',
              value: wrongCount, color: kError),
          ],
        ])),

      // Duplicate warning
      if (_showDup) Container(
        margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: kWarning.withValues(alpha: 0.15),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: kWarning)),
        child: Row(children: [
          const Icon(Icons.repeat, color: kWarning, size: 20),
          const SizedBox(width: 8),
          Expanded(child: Text(
            'ALREADY SCANNED: $_dupPartNo',
            style: const TextStyle(
              color: kWarning, fontWeight: FontWeight.w700,
              fontSize: 15))),
          GestureDetector(
            onTap: () => setState(() => _showDup = false),
            child: const Icon(Icons.close, color: kWarning, size: 18)),
        ])),

      // Manual entry
      if (_manualMode) Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        child: Row(children: [
          Expanded(child: TextField(
            controller: _manualCtrl,
            autofocus: true,
            textCapitalization: TextCapitalization.characters,
            style: const TextStyle(
              color: Colors.white, fontFamily: 'monospace', fontSize: 18),
            decoration: InputDecoration(
              hintText: 'Paste or type barcode',
              hintStyle: const TextStyle(color: kMuted),
              filled: true, fillColor: kCard,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(kBtnRadius),
                borderSide: BorderSide.none)),
            onSubmitted: (_) => _submitManual())),
          const SizedBox(width: 8),
          GestureDetector(
            onTap: _submitManual,
            child: Container(
              width: 56, height: 56,
              decoration: BoxDecoration(
                color: kYellow,
                borderRadius: BorderRadius.circular(kBtnRadius)),
              child: const Icon(Icons.check_rounded,
                color: Colors.black, size: 28))),
        ])),

      // Recent scans list
      Expanded(
        child: _counts.isEmpty
          ? const Center(child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('🔍', style: TextStyle(fontSize: 56)),
                SizedBox(height: 12),
                Text('Scan a part barcode',
                  style: TextStyle(
                    fontSize: 18, color: kMuted,
                    fontWeight: FontWeight.w600)),
                SizedBox(height: 4),
                Text('or enter it manually below',
                  style: TextStyle(fontSize: 14, color: kMuted)),
              ]))
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 120),
              children: [
                ..._counts.entries.map((e) {
                  final isWrong = _wrongShelf
                      .any((w) => w['part_no'] == e.key);
                  return _PartCountRow(
                    partNo: e.key,
                    count:  e.value,
                    wrong:  isWrong);
                }).toList().reversed,
              ])),

      // Bottom actions
      Container(
        color: kSurface,
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Row(children: [
          Expanded(child: GhostBtn(
            label: _manualMode ? 'CANCEL' : 'MANUAL ENTRY',
            borderColor: kMuted,
            onTap: () => setState(() {
              _manualMode = !_manualMode;
              if (_manualMode) {
                WidgetsBinding.instance.addPostFrameCallback(
                    (_) => _manualCtrl.clear());
              } else {
                _focusNode.requestFocus();
              }
            }))),
          const SizedBox(width: 12),
          Expanded(child: PrimaryBtn(
            label: 'END SESSION',
            color: kSuccess,
            onTap: _endSession)),
        ])),
    ]);
  }

  // ── Shared app bar ────────────────────────────────────────
  Widget _appBar(String title, {VoidCallback? onBack}) => Container(
    color: kSurface,
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    child: Row(children: [
      IconButton(
        icon: const Icon(Icons.arrow_back, color: Colors.white),
        onPressed: onBack ?? () => Navigator.pop(context)),
      Expanded(child: Text(title,
        style: const TextStyle(
          fontSize: 14, fontWeight: FontWeight.w700,
          color: Colors.white, letterSpacing: 0.5))),
      if (_phase == _Phase.scanParts)
        IconButton(
          icon: const Icon(Icons.warning_amber_rounded,
            color: kWarning),
          tooltip: '${_wrongShelf.length} wrong-shelf',
          onPressed: _wrongShelf.isEmpty
            ? null : _showWrongShelfList),
    ]));

  void _showWrongShelfList() {
    showModalBottomSheet(
      context: context,
      backgroundColor: kCard,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (_) => Column(children: [
        const Padding(
          padding: EdgeInsets.all(16),
          child: Text('WRONG SHELF PARTS',
            style: TextStyle(
              fontSize: 14, fontWeight: FontWeight.w800,
              color: kWarning, letterSpacing: 1.5))),
        Expanded(child: ListView(
          children: _wrongShelf.map((w) => ListTile(
            leading: const Icon(Icons.warning_amber_rounded,
              color: kWarning),
            title: Text(w['part_no'] as String,
              style: const TextStyle(
                color: Colors.white, fontFamily: 'monospace',
                fontWeight: FontWeight.w700)),
            subtitle: Text('Serial: ${w['serial']}',
              style: const TextStyle(color: kMuted, fontSize: 12)),
          )).toList())),
      ]));
  }
}

// ── Sub-widgets ───────────────────────────────────────────────

class _SessionTile extends StatelessWidget {
  final String name;
  final int parts, pieces;
  final VoidCallback onTap;
  const _SessionTile({required this.name, required this.parts,
    required this.pieces, required this.onTap});

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: kCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: kYellow.withValues(alpha: 0.3), width: 1.5)),
      child: Row(children: [
        const Icon(Icons.inventory_2_outlined,
          color: kYellow, size: 28),
        const SizedBox(width: 12),
        Expanded(child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(name, style: const TextStyle(
              fontSize: 16, fontWeight: FontWeight.w700,
              color: Colors.white)),
            const SizedBox(height: 2),
            Text('$parts parts · $pieces pieces',
              style: const TextStyle(
                fontSize: 12, color: kMuted)),
          ])),
        const Icon(Icons.chevron_right, color: kMuted),
      ])),
  );
}

class _CountChip extends StatelessWidget {
  final String label;
  final int value;
  final Color color;
  const _CountChip({required this.label,
    required this.value, required this.color});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: color.withValues(alpha: 0.4))),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      Text('$value',
        style: TextStyle(
          fontSize: 24, fontWeight: FontWeight.w900, color: color)),
      Text(label,
        style: const TextStyle(
          fontSize: 10, color: kMuted,
          fontWeight: FontWeight.w700, letterSpacing: 1)),
    ]));
}

class _PartCountRow extends StatelessWidget {
  final String partNo;
  final int count;
  final bool wrong;
  const _PartCountRow({required this.partNo,
    required this.count, required this.wrong});

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 8),
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
    decoration: BoxDecoration(
      color: wrong
        ? kError.withValues(alpha: 0.08)
        : kCard,
      borderRadius: BorderRadius.circular(10),
      border: Border.all(
        color: wrong
          ? kError.withValues(alpha: 0.4)
          : kBorder)),
    child: Row(children: [
      if (wrong)
        const Padding(
          padding: EdgeInsets.only(right: 8),
          child: Icon(Icons.warning_amber_rounded,
            color: kError, size: 16)),
      Expanded(child: Text(partNo,
        style: TextStyle(
          fontSize: 16, fontWeight: FontWeight.w700,
          color: wrong ? kError : Colors.white,
          fontFamily: 'monospace'))),
      Container(
        width: 40, height: 40,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: wrong
            ? kError.withValues(alpha: 0.15)
            : kYellow.withValues(alpha: 0.12),
          shape: BoxShape.circle),
        child: Text('$count',
          style: TextStyle(
            fontSize: 18, fontWeight: FontWeight.w900,
            color: wrong ? kError : kYellow))),
    ]));
}
