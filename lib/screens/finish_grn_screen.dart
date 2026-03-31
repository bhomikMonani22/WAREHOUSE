// lib/screens/finish_grn_screen.dart
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../main.dart';
import '../models/models.dart';
import '../providers/providers.dart';
import '../services/db_service.dart';
import '../services/local_cache_service.dart';

class FinishGrnScreen extends ConsumerStatefulWidget {
  final String grnId;
  const FinishGrnScreen({super.key, required this.grnId});

  @override
  ConsumerState<FinishGrnScreen> createState() => _FinishGrnScreenState();
}

class _FinishGrnScreenState extends ConsumerState<FinishGrnScreen> {
  bool _closing = false;

  // ── Close GRN ─────────────────────────────────────────────
  Future<void> _closeGrn() async {
    setState(() => _closing = true);
    try {
      await DbService.closeGrn(widget.grnId);
      await LocalCacheService.removeGrn(widget.grnId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('GRN closed — biller notified'),
            backgroundColor: Color(0xFF166534),
          ),
        );
        Navigator.popUntil(context, (r) => r.isFirst);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _closing = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  // ── Confirmation dialog ────────────────────────────────────
  void _showConfirmDialog({
    required String grnNumber,
    required int completeCount,
    required int shortCount,
    required int excessCount,
    required int pendingCount,
  }) {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Close GRN?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('GRN: $grnNumber'),
            const SizedBox(height: 12),
            _SummaryRow('Complete', completeCount, Colors.green),
            _SummaryRow('Short',    shortCount,    Colors.orange),
            _SummaryRow('Excess',   excessCount,   Colors.red),
            _SummaryRow('Pending',  pendingCount,  Colors.grey),
            const SizedBox(height: 12),
            const Text(
              'Biller will be able to see the discrepancy report on the dashboard.',
              style: TextStyle(fontSize: 12, color: Colors.black54),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('NOT YET',
                style: TextStyle(color: Colors.red)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF166534)),
            onPressed: () async {
              Navigator.pop(context);
              await _closeGrn();
            },
            child: const Text('CLOSE GRN',
                style: TextStyle(
                    color: Colors.white, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
  }

  // ── Build ──────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final detail  = ref.watch(grnDetailProvider(widget.grnId));
    final lines   = detail.lines;
    final complete = lines.where((l) => l.isComplete).toList();
    final short    = lines.where((l) => l.isShort).toList();
    final excess   = lines.where((l) => l.isExcess).toList();
    final pending  = lines.where((l) => l.isPending).toList();

    return Scaffold(
      appBar: AppBar(
          title: Text(detail.header?.grnNumber ?? 'Finish GRN')),
      body: Column(children: [
        // Summary
        Container(
          color: Colors.white,
          padding: const EdgeInsets.all(16),
          child: Column(children: [
            Row(children: [
              _SumTile('${complete.length}', 'Matched',
                  Colors.green, Icons.check_circle_rounded),
              _SumTile('${short.length}', 'Short',
                  Colors.orange, Icons.arrow_downward_rounded),
              _SumTile('${excess.length}', 'Excess',
                  Colors.blue, Icons.arrow_upward_rounded),
              _SumTile('${pending.length}', 'Not placed',
                  Colors.grey, Icons.pending_rounded),
            ]),
            if (pending.isNotEmpty) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.orange.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                      color: Colors.orange.shade200, width: 0.5)),
                child: Row(children: [
                  Icon(Icons.warning_amber_rounded,
                      color: Colors.orange.shade700, size: 15),
                  const SizedBox(width: 8),
                  Expanded(child: Text(
                    '${pending.length} parts not yet placed. '
                    'Sure you want to close?',
                    style: TextStyle(fontSize: 12,
                        color: Colors.orange.shade800, height: 1.4))),
                ]),
              ),
            ],
          ]),
        ),

        // Discrepancy lines
        Expanded(child: ListView(
          padding: const EdgeInsets.all(12),
          children: [
            if (short.isNotEmpty) ...[
              _secLabel('SHORT', Colors.orange),
              ...short.map((l) => _LineRow(l)),
              const SizedBox(height: 10),
            ],
            if (excess.isNotEmpty) ...[
              _secLabel('EXCESS', Colors.blue),
              ...excess.map((l) => _LineRow(l)),
              const SizedBox(height: 10),
            ],
            if (pending.isNotEmpty) ...[
              _secLabel('NOT PLACED', Colors.grey),
              ...pending.map((l) => _LineRow(l)),
              const SizedBox(height: 10),
            ],
            _secLabel('MATCHED (${complete.length})', Colors.green),
            ...complete.map((l) => _LineRow(l)),
            const SizedBox(height: 100),
          ],
        )),
      ]),

      bottomSheet: Container(
        color: Colors.white,
        padding: EdgeInsets.fromLTRB(16, 12, 16,
            MediaQuery.of(context).padding.bottom + 12),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          // Discrepancy summary text
          if (short.isNotEmpty || excess.isNotEmpty || pending.isNotEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              margin: const EdgeInsets.only(bottom: 10),
              decoration: BoxDecoration(
                color: kError.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                    color: kError.withValues(alpha: 0.2), width: 0.5)),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                const Text('DISCREPANCY',
                    style: TextStyle(fontSize: 10,
                        fontWeight: FontWeight.w700, letterSpacing: 1,
                        color: kError)),
                const SizedBox(height: 4),
                ...short.map((l) => Text(
                  '${l.partNo}  inv ${l.invoicedQty.toInt()}'
                  '  rcv ${l.receivedQty.toInt()}'
                  '  SHORT by ${l.remainingQty.toInt()}',
                  style: const TextStyle(fontSize: 11,
                      color: Colors.deepOrange, height: 1.4))),
                ...excess.map((l) => Text(
                  '${l.partNo}  inv ${l.invoicedQty.toInt()}'
                  '  rcv ${l.receivedQty.toInt()}'
                  '  EXCESS by ${l.diffQty.toInt()}',
                  style: const TextStyle(fontSize: 11,
                      color: Colors.blue, height: 1.4))),
              ]),
            ),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: (detail.isLoading || _closing) ? null
                  : () => _showConfirmDialog(
                        grnNumber:     detail.header?.grnNumber ?? '',
                        completeCount: complete.length,
                        shortCount:    short.length,
                        excessCount:   excess.length,
                        pendingCount:  pending.length,
                      ),
              icon: _closing
                  ? const SizedBox(
                      width: 16, height: 16,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.black54))
                  : const Icon(Icons.lock_rounded, size: 18),
              label: const Text('Close GRN',
                  style: TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w700)),
              style: ElevatedButton.styleFrom(
                backgroundColor: kYellow,
                foregroundColor: Colors.black,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
                elevation: 0),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _secLabel(String t, Color c) => Padding(
    padding: const EdgeInsets.fromLTRB(2, 8, 2, 6),
    child: Text(t, style: TextStyle(fontSize: 11,
        fontWeight: FontWeight.w700, letterSpacing: 1, color: c)),
  );
}

// ── Summary row in dialog ──────────────────────────────────────

class _SummaryRow extends StatelessWidget {
  final String label;
  final int    count;
  final Color  color;
  const _SummaryRow(this.label, this.count, this.color);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(children: [
      Container(width: 8, height: 8,
          decoration: BoxDecoration(
              color: color, shape: BoxShape.circle)),
      const SizedBox(width: 8),
      Text(label, style: const TextStyle(fontSize: 13)),
      const Spacer(),
      Text('$count',
          style: TextStyle(
              fontSize: 13, fontWeight: FontWeight.w700, color: color)),
    ]),
  );
}

// ── Line row ───────────────────────────────────────────────────

class _LineRow extends StatelessWidget {
  final GrnLine line;
  const _LineRow(this.line);

  Color get _color => switch (line.status) {
    'COMPLETE' => Colors.green,
    'SHORT'    => Colors.orange,
    'EXCESS'   => Colors.blue,
    _          => Colors.grey,
  };

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 5),
    padding: const EdgeInsets.all(11),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: _color.withValues(alpha: 0.2), width: 0.5)),
    child: Row(children: [
      Container(width: 3, height: 38,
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
        if (!line.isComplete)
          Text(line.isShort
              ? '−${line.remainingQty.toInt()}'
              : line.isExcess
                  ? '+${line.diffQty.toInt()}'
                  : 'not placed',
              style: TextStyle(fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: _color)),
      ]),
    ]),
  );
}

// ── Summary tile ───────────────────────────────────────────────

class _SumTile extends StatelessWidget {
  final String count, label; final Color color; final IconData icon;
  const _SumTile(this.count, this.label, this.color, this.icon);
  @override
  Widget build(BuildContext context) => Expanded(
    child: Column(children: [
      Icon(icon, color: color, size: 20),
      const SizedBox(height: 3),
      Text(count, style: TextStyle(fontSize: 20,
          fontWeight: FontWeight.w800, color: color)),
      Text(label, style: TextStyle(fontSize: 9,
          color: color.withValues(alpha: 0.7),
          fontWeight: FontWeight.w500)),
    ]),
  );
}
