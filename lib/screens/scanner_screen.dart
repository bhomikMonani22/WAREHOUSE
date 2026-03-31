// lib/screens/scanner_screen.dart
// Core stock count scanner.
// Works with:
//   - TVS BS-i201s BT scanner (HID keyboard mode) on Android + Windows
//   - Phone camera via mobile_scanner (Android)
// 
// Flow:
//   1. Scan box barcode → identifies part + shows bin location
//   2. Scan bin QR sticker (or tap to confirm) → confirms location
//   3. Type qty → Save → next bin

import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import '../models/models.dart';
import '../providers/providers.dart';
import '../main.dart';
import 'session_screen.dart';

bool get _isDesktop =>
    defaultTargetPlatform == TargetPlatform.windows ||
    defaultTargetPlatform == TargetPlatform.linux   ||
    defaultTargetPlatform == TargetPlatform.macOS;

class ScannerScreen extends ConsumerStatefulWidget {
  final StockSession session;
  const ScannerScreen({super.key, required this.session});
  @override
  ConsumerState<ScannerScreen> createState() => _ScannerScreenState();
}

class _ScannerScreenState extends ConsumerState<ScannerScreen>
    with SingleTickerProviderStateMixin {

  MobileScannerController? _camera;
  final FocusNode    _wedgeFocus = FocusNode();
  final StringBuffer _wedgeBuf  = StringBuffer();
  Timer?             _wedgeTimer;

  // Flash animation
  late final AnimationController _flashAnim;
  late final Animation<double>   _flashOpacity;

  // Qty text controller
  final TextEditingController _qtyCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    if (!_isDesktop) {
      _camera = MobileScannerController(
        detectionSpeed: DetectionSpeed.noDuplicates,
        returnImage:    false,
      );
    }
    _flashAnim = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 130));
    _flashOpacity = Tween<double>(begin: 0, end: 0.45)
        .animate(CurvedAnimation(parent: _flashAnim,
            curve: Curves.easeOut));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _wedgeFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _camera?.dispose();
    _wedgeFocus.dispose();
    _wedgeTimer?.cancel();
    _flashAnim.dispose();
    _qtyCtrl.dispose();
    super.dispose();
  }

  // ── Wedge scanner input ───────────────────────────────────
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
    final char = event.character;
    if (char != null && char.isNotEmpty) {
      _wedgeBuf.write(char);
      _wedgeTimer?.cancel();
      _wedgeTimer = Timer(
          const Duration(milliseconds: 220), _flush);
    }
  }

  void _flush() {
    final raw = _wedgeBuf.toString().trim();
    _wedgeBuf.clear();
    _wedgeTimer?.cancel();
    if (raw.length > 3) _onScan(raw);
  }

  void _onScan(String raw) {
    final state = ref.read(scannerProvider(widget.session.id));
    switch (state.step) {
      case ScanStep.scanBox:
        _flashGreen();
        HapticFeedback.mediumImpact();
        ref.read(scannerProvider(widget.session.id).notifier)
            .onBoxScan(raw);
      case ScanStep.confirmBin:
      case ScanStep.enterQty:
        _flashGreen();
        HapticFeedback.lightImpact();
        ref.read(scannerProvider(widget.session.id).notifier)
            .onBinScan(raw);
      default:
        break;
    }
  }

  void _flashGreen() {
    _flashAnim.forward().then((_) => _flashAnim.reverse());
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(scannerProvider(widget.session.id));

    // When step changes to enterQty, focus qty field
    ref.listen(
      scannerProvider(widget.session.id)
          .select((s) => s.step),
      (_, step) {
        if (step == ScanStep.enterQty) {
          _qtyCtrl.clear();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) { FocusScope.of(context)
                .requestFocus(FocusNode()); }
          });
        }
        if (step == ScanStep.scanBox) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _wedgeFocus.requestFocus();
          });
        }
      },
    );

    return KeyboardListener(
      focusNode:  _wedgeFocus,
      onKeyEvent: _onKey,
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: const Color(0xFF1A1A1A),
          title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
            Text(widget.session.name,
                style: const TextStyle(fontSize: 14,
                    fontWeight: FontWeight.w600)),
            Text(_stepLabel(s.step),
                style: TextStyle(fontSize: 11,
                    color: Colors.white.withValues(alpha: 0.5))),
          ]),
          actions: [
            TextButton(
              onPressed: () => Navigator.pushReplacement(
                context,
                MaterialPageRoute(builder: (_) =>
                    SessionScreen(session: widget.session)),
              ),
              child: const Text('Summary',
                  style: TextStyle(color: kYellow,
                      fontWeight: FontWeight.w600)),
            ),
          ],
        ),
        body: Stack(children: [
          // Camera (mobile only, step 1)
          if (!_isDesktop && s.step == ScanStep.scanBox)
            Positioned.fill(
              child: MobileScanner(
                controller: _camera!,
                onDetect: (c) {
                  final raw = c.barcodes.firstOrNull?.rawValue;
                  if (raw != null) _onScan(raw);
                },
              ),
            )
          else
            Positioned.fill(child: Container(
              color: const Color(0xFF111111),
              child: Center(child: Icon(
                Icons.qr_code_scanner_rounded,
                color: kYellow.withValues(alpha: 0.15),
                size: 120,
              )),
            )),

          // Green flash overlay
          Positioned.fill(child: IgnorePointer(
            child: AnimatedBuilder(
              animation: _flashOpacity,
              builder: (_, __) => Container(
                color: const Color(0xFF166534)
                    .withValues(alpha: _flashOpacity.value),
              ),
            ),
          )),

          // Bottom card
          Positioned(
            left: 0, right: 0, bottom: 0,
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: _buildCard(s),
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _buildCard(ScannerState s) {
    return switch (s.step) {
      ScanStep.scanBox   => _ScanBoxCard(isDesktop: _isDesktop),
      ScanStep.confirmBin => _ConfirmBinCard(
          s: s,
          onBinSelected: (bin) => ref
              .read(scannerProvider(widget.session.id).notifier)
              .selectBin(bin),
          onConfirm: () => ref
              .read(scannerProvider(widget.session.id).notifier)
              .confirmBin(),
      ),
      ScanStep.enterQty => _EnterQtyCard(
          s:       s,
          qtyCtrl: _qtyCtrl,
          onSave:  () {
            final qty = int.tryParse(_qtyCtrl.text.trim()) ?? 0;
            ref.read(scannerProvider(widget.session.id).notifier)
                .setQty(qty);
            ref.read(scannerProvider(widget.session.id).notifier)
                .save();
          },
          onBack: () => ref
              .read(scannerProvider(widget.session.id).notifier)
              .resetToScan(),
      ),
      ScanStep.saved => _SavedCard(s: s),
      ScanStep.error => _ErrorCard(
          message: s.errorMessage ?? 'Unknown error',
          onRetry: () => ref
              .read(scannerProvider(widget.session.id).notifier)
              .clearError(),
      ),
    };
  }

  String _stepLabel(ScanStep step) => switch (step) {
    ScanStep.scanBox    => 'Step 1 — Scan a box barcode',
    ScanStep.confirmBin => 'Step 2 — Confirm bin location',
    ScanStep.enterQty   => 'Step 3 — Enter physical qty',
    ScanStep.saved      => 'Saved ✓',
    ScanStep.error      => 'Error',
  };
}

// ─────────────────────────────────────────────────────────────
// STEP 1 — Scan box
// ─────────────────────────────────────────────────────────────
class _ScanBoxCard extends StatelessWidget {
  final bool isDesktop;
  const _ScanBoxCard({required this.isDesktop});
  @override
  Widget build(BuildContext context) => _Card(children: [
    Row(children: [
      const Icon(Icons.qr_code_rounded, color: kYellow, size: 22),
      const SizedBox(width: 10),
      Expanded(child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Scan box barcode',
            style: TextStyle(fontSize: 16,
                fontWeight: FontWeight.w600, color: Color(0xFF1C1C1E))),
        Text(isDesktop
            ? 'Point TVS scanner at Hero barcode on box'
            : 'Camera active — or use BT scanner',
            style: const TextStyle(fontSize: 12,
                color: Colors.black45)),
      ])),
    ]),
  ]);
}

// ─────────────────────────────────────────────────────────────
// STEP 2 — Confirm bin
// ─────────────────────────────────────────────────────────────
class _ConfirmBinCard extends StatelessWidget {
  final ScannerState s;
  final void Function(BinInfo) onBinSelected;
  final VoidCallback onConfirm;
  const _ConfirmBinCard({required this.s,
      required this.onBinSelected, required this.onConfirm});

  @override
  Widget build(BuildContext context) {
    final barcode = s.barcode!;
    final bins    = s.bins;
    final sel     = s.selectedBin;

    return _Card(children: [
      // Part info
      Row(children: [
        Container(width: 3, height: 44,
            decoration: BoxDecoration(color: kYellow,
                borderRadius: BorderRadius.circular(2))),
        const SizedBox(width: 12),
        Expanded(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(s.partName ?? barcode.partNo,
              style: const TextStyle(fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF1C1C1E)),
              maxLines: 2, overflow: TextOverflow.ellipsis),
          Text(barcode.partNo,
              style: const TextStyle(fontSize: 11,
                  color: Colors.black45,
                  fontFamily: 'monospace')),
        ])),
      ]),
      const SizedBox(height: 14),

      // Bin selection
      if (bins.length == 1)
        _BinTile(bin: bins.first, selected: true, onTap: null)
      else ...[
        const Text('SELECT BIN:', style: TextStyle(fontSize: 10,
            fontWeight: FontWeight.w700, letterSpacing: 1,
            color: Colors.black38)),
        const SizedBox(height: 6),
        ...bins.map((b) => Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: _BinTile(
            bin:      b,
            selected: sel?.qrCode == b.qrCode,
            onTap:    () => onBinSelected(b),
          ),
        )),
      ],

      if (s.errorMessage != null) ...[
        const SizedBox(height: 8),
        Text(s.errorMessage!,
            style: const TextStyle(fontSize: 11,
                color: Colors.orange)),
      ],

      const SizedBox(height: 14),
      const Text('Scan bin QR sticker on shelf — or tap below:',
          style: TextStyle(fontSize: 12, color: Colors.black45)),
      const SizedBox(height: 8),
      SizedBox(width: double.infinity,
        child: ElevatedButton.icon(
          onPressed: onConfirm,
          icon: const Icon(Icons.check_rounded, size: 18),
          label: Text(
            sel != null
                ? 'Confirm: ${sel.qrCode}'
                : 'Confirm Location',
            style: const TextStyle(
                fontSize: 14, fontWeight: FontWeight.w600),
          ),
          style: ElevatedButton.styleFrom(
            backgroundColor: kYellow, foregroundColor: Colors.black,
            padding: const EdgeInsets.symmetric(vertical: 13),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10)),
            elevation: 0,
          ),
        ),
      ),
    ]);
  }
}

// ─────────────────────────────────────────────────────────────
// STEP 3 — Enter qty
// ─────────────────────────────────────────────────────────────
class _EnterQtyCard extends StatelessWidget {
  final ScannerState s;
  final TextEditingController qtyCtrl;
  final VoidCallback onSave, onBack;
  const _EnterQtyCard({required this.s, required this.qtyCtrl,
      required this.onSave, required this.onBack});

  @override
  Widget build(BuildContext context) {
    final bin = s.selectedBin!;
    return _Card(children: [
      // Bin + part
      Row(children: [
        Container(
          padding: const EdgeInsets.symmetric(
              horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: kYellow,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(bin.qrCode,
              style: const TextStyle(fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: Colors.black)),
        ),
        const SizedBox(width: 12),
        Expanded(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
          Text(s.partName ?? s.barcode!.partNo,
              style: const TextStyle(fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF1C1C1E)),
              maxLines: 2, overflow: TextOverflow.ellipsis),
          Text(s.barcode!.partNo,
              style: const TextStyle(fontSize: 10,
                  color: Colors.black45,
                  fontFamily: 'monospace')),
        ])),
      ]),
      const SizedBox(height: 16),

      // Qty input — large, prominent
      const Text('How many pieces in this bin?',
          style: TextStyle(fontSize: 13,
              fontWeight: FontWeight.w500, color: Colors.black54)),
      const SizedBox(height: 8),
      Row(children: [
        // Minus
        _QtyBtn(Icons.remove, () {
          final v = int.tryParse(qtyCtrl.text) ?? 0;
          if (v > 0) qtyCtrl.text = '${v - 1}';
        }),
        const SizedBox(width: 10),
        // Number field
        Expanded(
          child: TextField(
            controller:   qtyCtrl,
            autofocus:    true,
            keyboardType: TextInputType.number,
            textAlign:    TextAlign.center,
            style: const TextStyle(fontSize: 32,
                fontWeight: FontWeight.w800,
                color: Color(0xFF1C1C1E)),
            decoration: InputDecoration(
              hintText: '0',
              hintStyle: TextStyle(fontSize: 32,
                  color: Colors.black.withValues(alpha: 0.15)),
              filled:     true,
              fillColor:  const Color(0xFFF1F0E8),
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide.none),
              focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: const BorderSide(
                      color: kYellow, width: 2)),
              contentPadding: const EdgeInsets.symmetric(
                  vertical: 12),
            ),
            onSubmitted: (_) => onSave(),
          ),
        ),
        const SizedBox(width: 10),
        // Plus
        _QtyBtn(Icons.add, () {
          final v = int.tryParse(qtyCtrl.text) ?? 0;
          qtyCtrl.text = '${v + 1}';
        }),
      ]),
      const SizedBox(height: 14),

      // Action buttons
      Row(children: [
        OutlinedButton(
          onPressed: onBack,
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(
                horizontal: 16, vertical: 12),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8)),
          ),
          child: const Text('Back'),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: s.isProcessing
              ? const Center(child: CircularProgressIndicator(
                  color: kYellow))
              : ElevatedButton.icon(
                  onPressed: onSave,
                  icon: const Icon(Icons.save_rounded, size: 18),
                  label: const Text('Save Count',
                      style: TextStyle(fontSize: 14,
                          fontWeight: FontWeight.w700)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: kYellow,
                    foregroundColor: Colors.black,
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                    elevation: 0,
                  ),
                ),
        ),
      ]),
    ]);
  }
}

// ─────────────────────────────────────────────────────────────
// SAVED flash
// ─────────────────────────────────────────────────────────────
class _SavedCard extends StatelessWidget {
  final ScannerState s;
  const _SavedCard({required this.s});
  @override
  Widget build(BuildContext context) {
    final saved = s.lastSaved;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: const Color(0xFFE8F5E9),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
            color: Colors.green.withValues(alpha: 0.3), width: 0.5),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.2),
            blurRadius: 20, offset: const Offset(0, -4))],
      ),
      child: Row(children: [
        const Icon(Icons.check_circle_rounded,
            color: Color(0xFF166534), size: 32),
        const SizedBox(width: 14),
        Column(crossAxisAlignment: CrossAxisAlignment.start,
            children: [
          const Text('Saved!', style: TextStyle(fontSize: 18,
              fontWeight: FontWeight.w800,
              color: Color(0xFF166534))),
          if (saved != null)
            Text('${saved.binQrCode}  ·  ${saved.physicalQty} pcs',
                style: const TextStyle(fontSize: 13,
                    color: Color(0xFF2E7D32))),
        ]),
      ]),
    );
  }
}

// ─────────────────────────────────────────────────────────────
// ERROR card
// ─────────────────────────────────────────────────────────────
class _ErrorCard extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  const _ErrorCard({required this.message, required this.onRetry});
  @override
  Widget build(BuildContext context) => _Card(children: [
    const Row(children: [
      Icon(Icons.error_outline_rounded,
          color: Color(0xFF991B1B), size: 22),
      SizedBox(width: 8),
      Text('Could not process scan',
          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600,
              color: Color(0xFF991B1B))),
    ]),
    const SizedBox(height: 8),
    Text(message, style: const TextStyle(
        fontSize: 13, color: Color(0xFF991B1B), height: 1.4)),
    const SizedBox(height: 14),
    SizedBox(width: double.infinity,
      child: ElevatedButton(
        onPressed: onRetry,
        style: ElevatedButton.styleFrom(
          backgroundColor: kYellow, foregroundColor: Colors.black,
          elevation: 0),
        child: const Text('Try Again',
            style: TextStyle(fontWeight: FontWeight.w600)),
      ),
    ),
  ]);
}

// ─────────────────────────────────────────────────────────────
// SHARED WIDGETS
// ─────────────────────────────────────────────────────────────
class _Card extends StatelessWidget {
  final List<Widget> children;
  const _Card({required this.children});
  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: const Color(0xFFFAFAF7),
      borderRadius: BorderRadius.circular(16),
      boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.25),
          blurRadius: 20, offset: const Offset(0, -4))],
    ),
    child: Column(mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children),
  );
}

class _BinTile extends StatelessWidget {
  final BinInfo  bin;
  final bool     selected;
  final VoidCallback? onTap;
  const _BinTile({required this.bin, required this.selected,
      required this.onTap});
  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: selected ? kYellow : Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: selected ? kYellow : const Color(0xFFE8E8E4),
          width: selected ? 1.5 : 0.5),
      ),
      child: Row(children: [
        const Icon(Icons.inventory_2_rounded, size: 16),
        const SizedBox(width: 8),
        Expanded(child: Text(bin.qrCode,
            style: const TextStyle(fontSize: 14,
                fontWeight: FontWeight.w700))),
        if (bin.primaryPartNo != null)
          Container(
            padding: const EdgeInsets.symmetric(
                horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(4)),
            child: const Text('Primary',
                style: TextStyle(fontSize: 9,
                    fontWeight: FontWeight.w600)),
          ),
      ]),
    ),
  );
}

class _QtyBtn extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  const _QtyBtn(this.icon, this.onTap);
  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: Container(
      width: 44, height: 44,
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(8)),
      child: Icon(icon, size: 20, color: Colors.black54),
    ),
  );
}
