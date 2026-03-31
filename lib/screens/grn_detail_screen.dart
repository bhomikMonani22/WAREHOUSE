// lib/screens/grn_detail_screen.dart
// Live GRN progress + picker scanner + finish/close
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import '../main.dart';
import '../models/models.dart';
import '../providers/providers.dart';
import 'finish_grn_screen.dart';

bool get _isDesktop =>
    defaultTargetPlatform == TargetPlatform.windows ||
    defaultTargetPlatform == TargetPlatform.linux   ||
    defaultTargetPlatform == TargetPlatform.macOS;

class GrnDetailScreen extends ConsumerStatefulWidget {
  final String grnId;
  const GrnDetailScreen({super.key, required this.grnId});
  @override ConsumerState<GrnDetailScreen> createState() =>
      _GrnDetailState();
}

class _GrnDetailState extends ConsumerState<GrnDetailScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tab;
  MobileScannerController? _camera;
  final FocusNode    _wedgeFocus = FocusNode();
  final StringBuffer _wedgeBuf  = StringBuffer();
  Timer?             _wedgeTimer;
  final TextEditingController _qtyCtrl = TextEditingController();
  late final AnimationController _flashAnim;
  late final Animation<double>   _flashOpacity;

  @override
  void initState() {
    super.initState();
    _tab = TabController(length: 2, vsync: this);
    if (!_isDesktop) {
      _camera = MobileScannerController(
          detectionSpeed: DetectionSpeed.noDuplicates,
          returnImage: false);
    }
    _flashAnim = AnimationController(vsync: this,
        duration: const Duration(milliseconds: 130));
    _flashOpacity = Tween<double>(begin: 0, end: 0.45)
        .animate(CurvedAnimation(parent: _flashAnim,
            curve: Curves.easeOut));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _wedgeFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _tab.dispose(); _camera?.dispose();
    _wedgeFocus.dispose(); _wedgeTimer?.cancel();
    _flashAnim.dispose(); _qtyCtrl.dispose();
    super.dispose();
  }

  void _onKey(KeyEvent e) {
    if (e is! KeyDownEvent) return;
    final key = e.logicalKey;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      _flush(); return; }
    final c = e.character;
    if (c != null && c.isNotEmpty) {
      _wedgeBuf.write(c);
      _wedgeTimer?.cancel();
      _wedgeTimer = Timer(const Duration(milliseconds: 220), _flush);
    }
  }

  void _flush() {
    final raw = _wedgeBuf.toString().trim();
    _wedgeBuf.clear(); _wedgeTimer?.cancel();
    if (raw.length > 3) _onScan(raw);
  }

  void _onScan(String raw) {
    final s = ref.read(grnPickerProvider(widget.grnId));
    _flashAnim.forward().then((_) => _flashAnim.reverse());
    HapticFeedback.mediumImpact();
    switch (s.step) {
      case GrnStep.scanPart:
        ref.read(grnPickerProvider(widget.grnId).notifier)
            .onPartScan(raw);
      case GrnStep.scanShelf:
        ref.read(grnPickerProvider(widget.grnId).notifier)
            .onShelfScan(raw);
      default: break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final detail = ref.watch(grnDetailProvider(widget.grnId));
    final picker = ref.watch(grnPickerProvider(widget.grnId));

    // Auto-focus qty when needed
    ref.listen(grnPickerProvider(widget.grnId)
        .select((s) => s.step), (_, step) {
      if (step == GrnStep.confirmBin) {
        _qtyCtrl.text = picker.qty == picker.qty.roundToDouble()
            ? picker.qty.toInt().toString()
            : picker.qty.toStringAsFixed(1);
      }
      if (step == GrnStep.scanPart) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _wedgeFocus.requestFocus();
        });
      }
    });

    return KeyboardListener(
      focusNode: _wedgeFocus,
      onKeyEvent: _onKey,
      child: Scaffold(
        appBar: AppBar(
          title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
            Text(detail.header?.grnNumber ?? '',
                style: const TextStyle(fontSize: 14,
                    fontWeight: FontWeight.w600)),
            Text('Invoice: ${detail.header?.invoiceNumber ?? ''}',
                style: TextStyle(fontSize: 11,
                    color: Colors.white.withValues(alpha: 0.5))),
          ]),
          actions: [
            if (detail.header?.isOpen == true)
              TextButton(
                onPressed: () => Navigator.push(context,
                    MaterialPageRoute(builder: (_) =>
                        FinishGrnScreen(grnId: widget.grnId))),
                child: const Text('Finish',
                    style: TextStyle(color: kYellow,
                        fontWeight: FontWeight.w700)),
              ),
          ],
          bottom: TabBar(
            controller: _tab,
            indicatorColor: kYellow,
            labelColor: kYellow,
            unselectedLabelColor: Colors.white60,
            labelStyle: const TextStyle(
                fontWeight: FontWeight.w600, fontSize: 12),
            tabs: const [
              Tab(text: 'Scanner'),
              Tab(text: 'Lines'),
            ],
          ),
        ),
        body: TabBarView(
          controller: _tab,
          children: [
            // Tab 1 — Scanner
            Stack(children: [
              // Camera or desktop bg
              if (!_isDesktop && picker.step == GrnStep.scanPart ||
                  !_isDesktop && picker.step == GrnStep.scanShelf)
                Positioned.fill(child: MobileScanner(
                  controller: _camera!,
                  onDetect: (c) {
                    final raw = c.barcodes.firstOrNull?.rawValue;
                    if (raw != null) _onScan(raw);
                  },
                ))
              else
                Positioned.fill(child: Container(
                  color: const Color(0xFF111111),
                  child: Center(child: Icon(
                    Icons.qr_code_scanner_rounded,
                    color: kYellow.withValues(alpha: 0.12), size: 120)),
                )),
              // Flash
              Positioned.fill(child: IgnorePointer(
                child: AnimatedBuilder(
                  animation: _flashOpacity,
                  builder: (_, __) => Container(
                    color: kSuccess.withValues(alpha: _flashOpacity.value)),
                ),
              )),
              // Progress bar
              Positioned(top: 0, left: 0, right: 0,
                child: LinearProgressIndicator(
                  value: detail.progressPct,
                  backgroundColor: Colors.white12,
                  valueColor: const AlwaysStoppedAnimation(kYellow),
                  minHeight: 3)),
              // Bottom card
              Positioned(left: 0, right: 0, bottom: 0,
                child: SafeArea(child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: _buildPickerCard(picker, detail),
                ))),
            ]),
            // Tab 2 — Lines list
            _LinesTab(grnId: widget.grnId),
          ],
        ),
      ),
    );
  }

  Widget _buildPickerCard(GrnPickerState picker, GrnDetailState detail) {
    return switch (picker.step) {
      GrnStep.scanPart   => _ScanPartCard(
          completedLines: detail.completedLines,
          totalLines:     detail.totalLines,
          isDesktop:      _isDesktop),
      GrnStep.confirmBin => _ConfirmBinCard(
          picker:      picker,
          qtyCtrl:     _qtyCtrl,
          onBinSelect: (b) => ref
              .read(grnPickerProvider(widget.grnId).notifier)
              .selectBin(b),
          onProceed: () => ref
              .read(grnPickerProvider(widget.grnId).notifier)
              .proceedToShelf(),
      ),
      GrnStep.scanShelf  => _ScanShelfCard(
          picker:   picker,
          onBypass: (reason) => ref
              .read(grnPickerProvider(widget.grnId).notifier)
              .bypassShelfScan(reason),
      ),
      GrnStep.confirmed  => _ConfirmedCard(picker: picker),
      GrnStep.error      => _ErrCard(
          msg:     picker.errorMessage ?? 'Error',
          onRetry: () => ref
              .read(grnPickerProvider(widget.grnId).notifier)
              .clearError(),
      ),
    };
  }
}

// ── Picker cards ──────────────────────────────────────────────
class _ScanPartCard extends StatelessWidget {
  final int  completedLines, totalLines;
  final bool isDesktop;
  const _ScanPartCard({required this.completedLines,
      required this.totalLines, required this.isDesktop});
  @override
  Widget build(BuildContext context) => _BottomCard(children: [
    Row(children: [
      const Icon(Icons.qr_code_rounded, color: kYellow, size: 20),
      const SizedBox(width: 10),
      Expanded(child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Scan a box barcode',
            style: TextStyle(fontSize: 15,
                fontWeight: FontWeight.w600, color: kDark)),
        Text(isDesktop
            ? 'Use TVS BS-i201s BT scanner'
            : 'Camera active — or use BT scanner',
            style: const TextStyle(fontSize: 12,
                color: Colors.black45)),
      ])),
      Container(
        padding: const EdgeInsets.symmetric(
            horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: kYellow.withValues(alpha: 0.15),
          borderRadius: BorderRadius.circular(8)),
        child: Text('$completedLines / $totalLines',
            style: const TextStyle(fontSize: 13,
                fontWeight: FontWeight.w700,
                color: Color(0xFF856400))),
      ),
    ]),
  ]);
}

class _ConfirmBinCard extends StatelessWidget {
  final GrnPickerState picker;
  final TextEditingController qtyCtrl;
  final void Function(BinInfo) onBinSelect;
  final VoidCallback onProceed;
  const _ConfirmBinCard({required this.picker,
      required this.qtyCtrl, required this.onBinSelect,
      required this.onProceed});

  @override
  Widget build(BuildContext context) {
    final bc   = picker.barcode!;
    final line = picker.matchedLine!;
    return _BottomCard(children: [
      // Part + invoice status
      Row(children: [
        Container(width: 3, height: 44,
            decoration: BoxDecoration(color: kYellow,
                borderRadius: BorderRadius.circular(2))),
        const SizedBox(width: 10),
        Expanded(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(picker.matchedLine?.partName ?? bc.partNo,
              style: const TextStyle(fontSize: 14,
                  fontWeight: FontWeight.w700, color: kDark),
              maxLines: 2, overflow: TextOverflow.ellipsis),
          Text(bc.partNo, style: const TextStyle(
              fontSize: 10, color: Colors.black45,
              fontFamily: 'monospace')),
        ])),
        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          _stat('Inv', line.invoicedQty.toStringAsFixed(0)),
          _stat('Done', line.receivedQty.toStringAsFixed(0),
              color: Colors.green),
          _stat('Left', line.remainingQty.toStringAsFixed(0),
              color: line.remainingQty > 0
                  ? Colors.orange : Colors.green),
        ]),
      ]),
      const SizedBox(height: 10),

      // Qty
      Row(children: [
        const Text('Qty in hands:',
            style: TextStyle(fontSize: 13,
                fontWeight: FontWeight.w500, color: kDark)),
        const Spacer(),
        _QtyBtn(Icons.remove, () {
          final v = int.tryParse(qtyCtrl.text) ?? 0;
          if (v > 1) qtyCtrl.text = '${v - 1}';
        }),
        SizedBox(width: 70,
          child: TextField(
            controller: qtyCtrl,
            keyboardType: TextInputType.number,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 20,
                fontWeight: FontWeight.w700),
            decoration: InputDecoration(
              filled: true,
              fillColor: const Color(0xFFF1F0E8),
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide.none),
              contentPadding: EdgeInsets.zero),
          ),
        ),
        _QtyBtn(Icons.add, () {
          final v = int.tryParse(qtyCtrl.text) ?? 0;
          qtyCtrl.text = '${v + 1}';
        }),
      ]),
      const SizedBox(height: 10),

      // Bin selection
      if (picker.bins.length == 1)
        _BinTile(bin: picker.bins.first, selected: true, onTap: null)
      else
        ...picker.bins.map((b) => Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: _BinTile(
            bin: b,
            selected: picker.selectedBin?.qrCode == b.qrCode,
            onTap: () => onBinSelect(b)),
        )),
      const SizedBox(height: 10),

      SizedBox(width: double.infinity,
        child: ElevatedButton.icon(
          onPressed: () {
            final qty = double.tryParse(qtyCtrl.text) ?? 0;
            if (qty <= 0) return;
            onProceed();
          },
          icon: const Icon(Icons.qr_code_rounded, size: 18),
          label: const Text('Scan Shelf QR to Confirm',
              style: TextStyle(fontSize: 14,
                  fontWeight: FontWeight.w700)),
          style: ElevatedButton.styleFrom(
            backgroundColor: kYellow, foregroundColor: Colors.black,
            padding: const EdgeInsets.symmetric(vertical: 13),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10)),
            elevation: 0),
        ),
      ),
    ]);
  }

  Widget _stat(String label, String val, {Color? color}) =>
      RichText(text: TextSpan(
        style: const TextStyle(fontSize: 11),
        children: [
          TextSpan(text: '$label ', style: const TextStyle(
              color: Colors.black38)),
          TextSpan(text: val, style: TextStyle(
              fontWeight: FontWeight.w700,
              color: color ?? kDark)),
        ],
      ));
}

class _ScanShelfCard extends StatelessWidget {
  final GrnPickerState picker;
  final void Function(String) onBypass;
  const _ScanShelfCard({required this.picker, required this.onBypass});

  @override
  Widget build(BuildContext context) {
    final bin = picker.selectedBin!;
    return _BottomCard(children: [
      Row(children: [
        const Icon(Icons.inventory_2_rounded, color: kYellow, size: 22),
        const SizedBox(width: 10),
        Expanded(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('SCAN SHELF QR',
              style: TextStyle(fontSize: 10,
                  fontWeight: FontWeight.w700, letterSpacing: 1,
                  color: Colors.black45)),
          Text(bin.qrCode,
              style: const TextStyle(fontSize: 24,
                  fontWeight: FontWeight.w800, color: kDark,
                  letterSpacing: 0.3)),
        ])),
        Container(
          padding: const EdgeInsets.symmetric(
              horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: kYellow.withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(8)),
          child: Text(
            picker.qty == picker.qty.roundToDouble()
                ? '+${picker.qty.toInt()}'
                : '+${picker.qty.toStringAsFixed(1)}',
            style: const TextStyle(fontSize: 20,
                fontWeight: FontWeight.w800,
                color: Color(0xFF856400))),
        ),
      ]),
      if (picker.errorMessage != null) ...[
        const SizedBox(height: 8),
        Text(picker.errorMessage!,
            style: const TextStyle(
                fontSize: 12, color: Colors.orange, height: 1.4)),
      ],
      if (picker.isProcessing) ...[
        const SizedBox(height: 10),
        const Center(child: CircularProgressIndicator(
            color: kYellow, strokeWidth: 2)),
      ],
      const SizedBox(height: 12),
      GestureDetector(
        onTap: () => _bypassDialog(context),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(vertical: 11),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(8)),
          child: const Center(child: Text('Cannot scan shelf QR',
              style: TextStyle(fontSize: 13, color: Colors.black45,
                  fontWeight: FontWeight.w500))),
        ),
      ),
    ]);
  }

  void _bypassDialog(BuildContext ctx) {
    final ctrl = TextEditingController();
    showDialog(context: ctx, builder: (_) => AlertDialog(
      title: const Text("Why can't you scan?",
          style: TextStyle(fontSize: 15)),
      content: TextField(controller: ctrl, autofocus: true,
          decoration: const InputDecoration(
              hintText: 'e.g. Sticker missing')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel')),
        ElevatedButton(
          onPressed: () {
            Navigator.pop(ctx);
            onBypass(ctrl.text.trim());
          },
          style: ElevatedButton.styleFrom(
              backgroundColor: kYellow, foregroundColor: Colors.black,
              elevation: 0),
          child: const Text('Confirm Bypass',
              style: TextStyle(fontWeight: FontWeight.w600)),
        ),
      ],
    ));
  }
}

class _ConfirmedCard extends StatelessWidget {
  final GrnPickerState picker;
  const _ConfirmedCard({required this.picker});
  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(20),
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
          color: kSuccess, size: 30),
      const SizedBox(width: 14),
      Column(crossAxisAlignment: CrossAxisAlignment.start,
          children: [
        const Text('Placed!', style: TextStyle(fontSize: 18,
            fontWeight: FontWeight.w800, color: kSuccess)),
        if (picker.successMessage != null)
          Text(picker.successMessage!,
              style: const TextStyle(fontSize: 13,
                  color: Color(0xFF2E7D32))),
      ]),
    ]),
  );
}

class _ErrCard extends StatelessWidget {
  final String msg; final VoidCallback onRetry;
  const _ErrCard({required this.msg, required this.onRetry});
  @override
  Widget build(BuildContext context) => _BottomCard(children: [
    const Row(children: [
      Icon(Icons.error_outline_rounded, color: kError, size: 20),
      SizedBox(width: 8),
      Text('Error', style: TextStyle(fontSize: 14,
          fontWeight: FontWeight.w600, color: kError)),
    ]),
    const SizedBox(height: 6),
    Text(msg, style: const TextStyle(fontSize: 12,
        color: kError, height: 1.4)),
    const SizedBox(height: 12),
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

// ── Lines tab ─────────────────────────────────────────────────
class _LinesTab extends ConsumerWidget {
  final String grnId;
  const _LinesTab({required this.grnId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final detail = ref.watch(grnDetailProvider(grnId));
    final lines  = detail.lines;

    if (detail.isLoading) { return const Center(
        child: CircularProgressIndicator(color: kYellow)); }

    if (lines.isEmpty) { return const Center(
        child: Text('No lines yet',
            style: TextStyle(color: Colors.black38))); }

    // Summary chips
    return Column(children: [
      Container(
        color: Colors.white,
        padding: const EdgeInsets.symmetric(
            horizontal: 16, vertical: 10),
        child: Row(children: [
          _Chip('${detail.completedLines}', 'Done',
              Colors.green),
          const SizedBox(width: 8),
          _Chip('${detail.shortLines}', 'Short',
              Colors.orange),
          const SizedBox(width: 8),
          _Chip('${detail.excessLines}', 'Excess',
              Colors.blue),
          const SizedBox(width: 8),
          _Chip('${detail.pendingLines}', 'Pending',
              Colors.grey),
        ]),
      ),
      Expanded(
        child: ListView.builder(
          padding: const EdgeInsets.all(12),
          itemCount: lines.length,
          itemBuilder: (_, i) => _LineCard(line: lines[i]),
        ),
      ),
    ]);
  }
}

class _LineCard extends StatelessWidget {
  final GrnLine line;
  const _LineCard({required this.line});

  Color get _color => switch (line.status) {
    'COMPLETE' => Colors.green,
    'SHORT'    => Colors.orange,
    'EXCESS'   => Colors.blue,
    _          => Colors.grey,
  };

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 7),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: _color.withValues(alpha: 0.2), width: 0.5)),
    child: Row(children: [
      Container(width: 3, height: 40,
          decoration: BoxDecoration(color: _color,
              borderRadius: BorderRadius.circular(2))),
      const SizedBox(width: 10),
      Expanded(child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(line.partNo, style: const TextStyle(
            fontSize: 13, fontWeight: FontWeight.w600, color: kDark)),
        if (line.partName?.isNotEmpty == true)
          Text(line.partName!, style: TextStyle(
              fontSize: 11, color: Colors.grey.shade500),
              maxLines: 1, overflow: TextOverflow.ellipsis),
      ])),
      Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Text('${line.receivedQty.toInt()} / '
            '${line.invoicedQty.toInt()}',
            style: TextStyle(fontSize: 12,
                fontWeight: FontWeight.w700, color: _color)),
        ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: SizedBox(width: 60, height: 4,
            child: LinearProgressIndicator(
              value: line.progressPct,
              backgroundColor: Colors.grey.shade200,
              valueColor: AlwaysStoppedAnimation(_color),
            )),
        ),
      ]),
    ]),
  );
}

// ── Shared widgets ────────────────────────────────────────────
class _BottomCard extends StatelessWidget {
  final List<Widget> children;
  const _BottomCard({required this.children});
  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: kCard,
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
  final BinInfo bin; final bool selected; final VoidCallback? onTap;
  const _BinTile({required this.bin, required this.selected,
      required this.onTap});
  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(
          horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: selected ? kYellow : Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: selected ? kYellow : const Color(0xFFE8E8E4),
          width: selected ? 1.5 : 0.5)),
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
                    fontWeight: FontWeight.w600))),
      ]),
    ),
  );
}

class _QtyBtn extends StatelessWidget {
  final IconData icon; final VoidCallback onTap;
  const _QtyBtn(this.icon, this.onTap);
  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: Container(
      width: 40, height: 40,
      margin: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(8)),
      child: Icon(icon, size: 18, color: Colors.black54),
    ),
  );
}

class _Chip extends StatelessWidget {
  final String count, label; final Color color;
  const _Chip(this.count, this.label, this.color);
  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min, children: [
    Text(count, style: TextStyle(fontSize: 16,
        fontWeight: FontWeight.w800, color: color)),
    const SizedBox(width: 4),
    Text(label, style: TextStyle(fontSize: 11,
        color: color.withValues(alpha: 0.7))),
  ]);
}
