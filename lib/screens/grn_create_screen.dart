// lib/screens/grn_create_screen.dart
// Biller creates a GRN — scans box barcodes to add invoice lines
// Works with TVS BT scanner on Windows + Android
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../main.dart';
import '../providers/providers.dart';
import '../services/barcode_parser.dart';
import '../services/db_service.dart';
import 'grn_detail_screen.dart';

class GrnCreateScreen extends ConsumerStatefulWidget {
  const GrnCreateScreen({super.key});
  @override ConsumerState<GrnCreateScreen> createState() => _State();
}

class _State extends ConsumerState<GrnCreateScreen> {
  final _invoiceCtrl = TextEditingController();
  final _wedgeFocus  = FocusNode();
  final _wedgeBuf    = StringBuffer();
  Timer? _wedgeTimer;

  final List<Map<String, dynamic>> _lines = [];
  bool   _saving = false;

  // Manual entry fields
  final _pnCtrl  = TextEditingController();
  final _qtyCtrl = TextEditingController();
  String? _partName;
  bool    _lookingUp = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _wedgeFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _invoiceCtrl.dispose(); _wedgeFocus.dispose();
    _wedgeTimer?.cancel(); _pnCtrl.dispose(); _qtyCtrl.dispose();
    super.dispose();
  }

  void _onKey(KeyEvent e) {
    if (e is! KeyDownEvent) return;
    final key = e.logicalKey;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      _flush(); return;
    }
    final c = e.character;
    if (c != null && c.isNotEmpty) {
      _wedgeBuf.write(c);
      _wedgeTimer?.cancel();
      _wedgeTimer = Timer(
          const Duration(milliseconds: 220), _flush);
    }
  }

  void _flush() {
    final raw = _wedgeBuf.toString().trim();
    _wedgeBuf.clear(); _wedgeTimer?.cancel();
    if (raw.length > 3) _onBarcode(raw);
  }

  Future<void> _onBarcode(String raw) async {
    final bc = BarcodeParser.parse(raw);
    if (!bc.isValid) { _toast('Cannot read part number'); return; }
    // Check duplicate
    if (_lines.any((l) => l['part_no'] == bc.partNo)) {
      _toast('${bc.partNo} already in list'); return;
    }
    setState(() { _pnCtrl.text = bc.partNo; _lookingUp = true; });
    final name = await DbService.fetchPartName(bc.partNo);
    if (mounted) { setState(() {
      _partName = name; _lookingUp = false;
    }); }
  }

  Future<void> _addLine() async {
    final pn  = _pnCtrl.text.trim().toUpperCase();
    final qty = double.tryParse(_qtyCtrl.text.trim());
    if (pn.isEmpty)  { _toast('Enter part number'); return; }
    if (qty == null || qty <= 0) { _toast('Enter valid qty'); return; }
    if (_lines.any((l) => l['part_no'] == pn)) {
      _toast('$pn already in list'); return; }
    String? name = _partName;
    if (name == null || name.isEmpty) {
      name = await DbService.fetchPartName(pn) ?? '';
    }
    setState(() {
      _lines.add({'part_no': pn, 'part_name': name,
          'invoiced_qty': qty});
      _pnCtrl.clear(); _qtyCtrl.clear(); _partName = null;
    });
  }

  Future<void> _save() async {
    if (_invoiceCtrl.text.trim().isEmpty) {
      _toast('Enter invoice number'); return; }
    if (_lines.isEmpty) { _toast('Add at least one part'); return; }
    setState(() => _saving = true);
    try {
      final grn = await ref.read(grnListProvider.notifier).create(
        invoiceNumber: _invoiceCtrl.text.trim(),
      );
      if (grn == null) throw Exception('Failed to create GRN');
      await DbService.addLines(grn.id, _lines);
      if (mounted) {
        Navigator.pushReplacement(context, MaterialPageRoute(
            builder: (_) => GrnDetailScreen(grnId: grn.id)));
      }
    } catch (e) {
      setState(() => _saving = false);
      _toast('Error: $e');
    }
  }

  void _toast(String msg) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(msg),
          duration: const Duration(seconds: 2)));

  @override
  Widget build(BuildContext context) => KeyboardListener(
    focusNode: _wedgeFocus,
    onKeyEvent: _onKey,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('New GRN'),
        actions: [
          if (_lines.isNotEmpty)
            TextButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(width: 18, height: 18,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: kYellow))
                  : const Text('Save GRN',
                      style: TextStyle(color: kYellow,
                          fontWeight: FontWeight.w700)),
            ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start,
            children: [
          // Invoice number
          _label('Invoice Number *'),
          const SizedBox(height: 6),
          TextField(
            controller: _invoiceCtrl,
            textCapitalization: TextCapitalization.characters,
            decoration: _dec('e.g. INV-2024-001'),
          ),
          const SizedBox(height: 20),

          // Scan to add parts
          _label('ADD PARTS FROM INVOICE'),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.blue.shade50,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.blue.shade100)),
            child: Row(children: [
              Icon(Icons.info_outline_rounded,
                  size: 14, color: Colors.blue.shade600),
              const SizedBox(width: 8),
              Expanded(child: Text(
                'Scan a box barcode with TVS scanner or type manually',
                style: TextStyle(fontSize: 12,
                    color: Colors.blue.shade700, height: 1.4))),
            ]),
          ),
          const SizedBox(height: 12),

          Row(crossAxisAlignment: CrossAxisAlignment.end,
              children: [
            Expanded(child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
              _label('Part Number'),
              const SizedBox(height: 5),
              TextField(
                controller: _pnCtrl,
                textCapitalization: TextCapitalization.characters,
                decoration: _dec('Scan or type…').copyWith(
                  suffixIcon: _lookingUp
                      ? const SizedBox(width: 18, height: 18,
                          child: Padding(padding: EdgeInsets.all(12),
                            child: CircularProgressIndicator(
                                strokeWidth: 1.5)))
                      : null,
                ),
                onChanged: (v) async {
                  if (v.length >= 8) {
                    setState(() => _lookingUp = true);
                    final n = await DbService.fetchPartName(
                        v.toUpperCase());
                    if (mounted) { setState(() {
                      _partName = n; _lookingUp = false;
                    }); }
                  }
                },
              ),
              if (_partName != null && _partName!.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Text(_partName!,
                      style: const TextStyle(
                          fontSize: 11, color: Colors.green,
                          fontWeight: FontWeight.w500)),
                ),
            ])),
            const SizedBox(width: 8),
            SizedBox(width: 80, child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
              _label('Inv. Qty'),
              const SizedBox(height: 5),
              TextField(
                controller: _qtyCtrl,
                keyboardType: const TextInputType
                    .numberWithOptions(decimal: true),
                textAlign: TextAlign.right,
                decoration: _dec('0'),
              ),
            ])),
            const SizedBox(width: 8),
            Padding(
              padding: const EdgeInsets.only(bottom: 1),
              child: ElevatedButton(
                onPressed: _addLine,
                style: ElevatedButton.styleFrom(
                  backgroundColor: kYellow,
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(
                      horizontal: 14, vertical: 14),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8)),
                  elevation: 0),
                child: const Icon(Icons.add_rounded, size: 20),
              ),
            ),
          ]),
          const SizedBox(height: 20),

          // Lines list
          if (_lines.isNotEmpty) ...[
            Row(children: [
              Text('INVOICE LINES', style: TextStyle(
                  fontSize: 11, fontWeight: FontWeight.w700,
                  letterSpacing: 1.2, color: Colors.grey.shade700)),
              const Spacer(),
              Text('${_lines.length} parts',
                  style: TextStyle(fontSize: 12,
                      color: Colors.grey.shade500)),
            ]),
            const SizedBox(height: 8),
            ..._lines.asMap().entries.map((e) => Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(
                  horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                    color: const Color(0xFFE8E8E4), width: 0.5)),
              child: Row(children: [
                Expanded(child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(e.value['part_no'] as String,
                      style: const TextStyle(fontSize: 13,
                          fontWeight: FontWeight.w600)),
                  if ((e.value['part_name'] as String).isNotEmpty)
                    Text(e.value['part_name'] as String,
                        style: TextStyle(fontSize: 11,
                            color: Colors.grey.shade500)),
                ])),
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: kYellow.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(20)),
                  child: Text(
                    '${e.value['invoiced_qty']}',
                    style: const TextStyle(fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF856400))),
                ),
                const SizedBox(width: 8),
                GestureDetector(
                  onTap: () => setState(() =>
                      _lines.removeAt(e.key)),
                  child: Icon(Icons.close_rounded,
                      size: 17, color: Colors.grey.shade400)),
              ]),
            )),
            const SizedBox(height: 16),
            SizedBox(width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: _saving ? null : _save,
                icon: const Icon(Icons.save_rounded, size: 18),
                label: Text('Create GRN — ${_lines.length} parts',
                    style: const TextStyle(fontSize: 15,
                        fontWeight: FontWeight.w700)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: kYellow,
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                  elevation: 0),
              ),
            ),
          ],
          const SizedBox(height: 40),
        ]),
      ),
    ),
  );

  Widget _label(String t) => Text(t, style: const TextStyle(
      fontSize: 11, color: Colors.black54,
      fontWeight: FontWeight.w500, letterSpacing: 0.5));

  InputDecoration _dec(String hint) => InputDecoration(
    hintText: hint,
    filled: true, fillColor: const Color(0xFFF1F0E8),
    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: Color(0xFFE8E8E4), width: 0.5)),
    enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: Color(0xFFE8E8E4), width: 0.5)),
    focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: kYellow, width: 1.5)),
    contentPadding: const EdgeInsets.symmetric(
        horizontal: 12, vertical: 12),
  );
}
