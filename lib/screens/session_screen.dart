// lib/screens/session_screen.dart
// Shows all scanned bins in a session.
// Allows edit/delete of individual counts.
// Exports to Excel for Marg import.

import 'dart:io';
import 'package:excel/excel.dart' hide Border;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import '../models/models.dart';
import '../providers/providers.dart';
import '../services/db_service.dart';
import '../main.dart';
import 'scanner_screen.dart';

class SessionScreen extends ConsumerWidget {
  final StockSession session;
  const SessionScreen({super.key, required this.session});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final counts = ref.watch(countsProvider(session.id));

    return Scaffold(
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start,
            children: [
          Text(session.name,
              style: const TextStyle(fontSize: 14,
                  fontWeight: FontWeight.w600)),
          Text(session.isOpen ? 'OPEN' : 'CLOSED',
              style: TextStyle(fontSize: 10,
                  color: session.isOpen
                      ? const Color(0xFF4CAF50)
                      : Colors.white38)),
        ]),
        actions: [
          if (session.isOpen)
            TextButton.icon(
              onPressed: () => Navigator.pushReplacement(context,
                  MaterialPageRoute(builder: (_) =>
                      ScannerScreen(session: session))),
              icon: const Icon(Icons.qr_code_scanner_rounded,
                  color: kYellow, size: 18),
              label: const Text('Scan',
                  style: TextStyle(color: kYellow,
                      fontWeight: FontWeight.w600)),
            ),
          IconButton(
            icon: const Icon(Icons.download_rounded),
            tooltip: 'Export Excel',
            onPressed: counts.hasValue && counts.value!.isNotEmpty
                ? () => _export(context, counts.value!)
                : null,
          ),
          if (session.isOpen)
            IconButton(
              icon: const Icon(Icons.lock_outline_rounded),
              tooltip: 'Close session',
              onPressed: () => _closeSession(context, ref),
            ),
        ],
      ),
      body: counts.when(
        loading: () => const Center(
            child: CircularProgressIndicator(color: kYellow)),
        error: (e, _) => Center(child: Text('Error: $e')),
        data: (list) {
          if (list.isEmpty) {
            return Center(child: Column(
                mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.inventory_2_outlined,
                  size: 52, color: Colors.black26),
              const SizedBox(height: 14),
              const Text('No counts yet',
                  style: TextStyle(fontSize: 15,
                      color: Colors.black45,
                      fontWeight: FontWeight.w500)),
              if (session.isOpen) ...[
                const SizedBox(height: 8),
                ElevatedButton.icon(
                  onPressed: () => Navigator.pushReplacement(
                      context, MaterialPageRoute(builder: (_) =>
                          ScannerScreen(session: session))),
                  icon: const Icon(Icons.qr_code_scanner_rounded,
                      size: 16),
                  label: const Text('Start Scanning'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: kYellow,
                    foregroundColor: Colors.black,
                    elevation: 0,
                  ),
                ),
              ],
            ]));
          }

          return Column(children: [
            // Summary bar
            Container(
              color: Colors.white,
              padding: const EdgeInsets.symmetric(
                  horizontal: 16, vertical: 10),
              child: Row(children: [
                _StatChip('${list.length}', 'Bins',
                    Colors.blue),
                const SizedBox(width: 12),
                _StatChip(
                  '${list.fold(0, (s, c) => s + c.physicalQty)}',
                  'Total Pcs', Colors.green),
                const Spacer(),
                Text(_fmt(list.first.scannedAt),
                    style: TextStyle(fontSize: 11,
                        color: Colors.grey.shade500)),
              ]),
            ),

            // Count rows
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.all(12),
                itemCount: list.length,
                itemBuilder: (_, i) => _CountTile(
                  count:     list[i],
                  sessionId: session.id,
                  canEdit:   session.isOpen,
                ),
              ),
            ),
          ]);
        },
      ),
    );
  }

  Future<void> _closeSession(BuildContext ctx, WidgetRef ref) async {
    final confirm = await showDialog<bool>(
      context: ctx,
      builder: (_) => AlertDialog(
        title: const Text('Close Session?'),
        content: const Text(
            'Closed sessions cannot have new scans added.\n'
            'You can still export the data.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
                backgroundColor: kYellow,
                foregroundColor: Colors.black,
                elevation: 0),
            child: const Text('Close Session',
                style: TextStyle(fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
    if (confirm == true) {
      await DbService.closeSession(session.id);
      if (ctx.mounted) {
        ref.read(sessionsProvider.notifier).refresh();
        Navigator.pop(ctx);
      }
    }
  }

  Future<void> _export(
      BuildContext ctx, List<StockCount> counts) async {
    try {
      final excel = Excel.createExcel();
      final sheet = excel['Stock Count'];
      excel.delete('Sheet1');

      // Headers
      final headers = [
        'Bin', 'Part Number', 'Part Name',
        'Physical Qty', 'Scanned At', 'Notes',
      ];
      for (var i = 0; i < headers.length; i++) {
        final cell = sheet.cell(
            CellIndex.indexByColumnRow(columnIndex: i, rowIndex: 0));
        cell.value = TextCellValue(headers[i]);
        cell.cellStyle = CellStyle(bold: true);
      }

      // Sorted by bin
      final sorted = [...counts]
        ..sort((a, b) => a.binQrCode.compareTo(b.binQrCode));

      for (var r = 0; r < sorted.length; r++) {
        final c = sorted[r];
        final row = r + 1;
        sheet.cell(CellIndex.indexByColumnRow(
            columnIndex: 0, rowIndex: row))
            .value = TextCellValue(c.binQrCode);
        sheet.cell(CellIndex.indexByColumnRow(
            columnIndex: 1, rowIndex: row))
            .value = TextCellValue(c.partNo);
        sheet.cell(CellIndex.indexByColumnRow(
            columnIndex: 2, rowIndex: row))
            .value = TextCellValue(c.partName);
        sheet.cell(CellIndex.indexByColumnRow(
            columnIndex: 3, rowIndex: row))
            .value = IntCellValue(c.physicalQty);
        sheet.cell(CellIndex.indexByColumnRow(
            columnIndex: 4, rowIndex: row))
            .value = TextCellValue(_fmt(c.scannedAt));
        sheet.cell(CellIndex.indexByColumnRow(
            columnIndex: 5, rowIndex: row))
            .value = TextCellValue(c.notes ?? '');
      }

      // Set column widths
      sheet.setColumnWidth(0, 18);
      sheet.setColumnWidth(1, 20);
      sheet.setColumnWidth(2, 36);
      sheet.setColumnWidth(3, 14);
      sheet.setColumnWidth(4, 20);
      sheet.setColumnWidth(5, 24);

      final bytes = excel.encode()!;
      final dateStr = DateFormat('yyyyMMdd').format(DateTime.now());
      final fileName =
          'StockCount_${session.name.replaceAll(' ', '_')}_$dateStr.xlsx';

      if (kIsWeb || defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS) {
        // On mobile: save to downloads/documents
        final dir = await getApplicationDocumentsDirectory();
        final file = File('${dir.path}/$fileName');
        await file.writeAsBytes(bytes);
        if (ctx.mounted) {
          ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(
            content: Text('Saved to ${file.path}'),
            backgroundColor: const Color(0xFF166534),
            duration: const Duration(seconds: 4),
          ));
        }
      } else {
        // On Windows: save to desktop
        final home = Platform.environment['USERPROFILE'] ??
                     Platform.environment['HOME'] ?? '';
        final desktop = '$home\\Desktop\\$fileName';
        await File(desktop).writeAsBytes(bytes);
        if (ctx.mounted) {
          ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(
            content: Text('Saved to Desktop: $fileName'),
            backgroundColor: const Color(0xFF166634),
            duration: const Duration(seconds: 4),
          ));
        }
      }
    } catch (e) {
      if (ctx.mounted) {
        ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(
          content: Text('Export failed: $e'),
          backgroundColor: Colors.red,
        ));
      }
    }
  }

  String _fmt(String iso) {
    try {
      return DateFormat('dd MMM HH:mm').format(
          DateTime.parse(iso).toLocal());
    } catch (_) { return iso; }
  }
}

class _CountTile extends ConsumerWidget {
  final StockCount count;
  final String     sessionId;
  final bool       canEdit;
  const _CountTile({required this.count,
      required this.sessionId, required this.canEdit});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(
          horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
            color: const Color(0xFFE8E8E4), width: 0.5),
      ),
      child: Row(children: [
        // Bin chip
        Container(
          padding: const EdgeInsets.symmetric(
              horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: kYellow.withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(count.binQrCode,
              style: const TextStyle(fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF856400))),
        ),
        const SizedBox(width: 10),
        // Part info
        Expanded(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
          Text(count.partNo, style: const TextStyle(
              fontSize: 12, fontWeight: FontWeight.w600,
              color: Color(0xFF1C1C1E))),
          if (count.partName.isNotEmpty)
            Text(count.partName, style: const TextStyle(
                fontSize: 11, color: Colors.black45),
                maxLines: 1, overflow: TextOverflow.ellipsis),
        ])),
        // Qty badge
        Container(
          padding: const EdgeInsets.symmetric(
              horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: const Color(0xFFE8F5E9),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Text('${count.physicalQty}',
              style: const TextStyle(fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF166534))),
        ),
        // Delete button (only if session open)
        if (canEdit) ...[
          const SizedBox(width: 8),
          GestureDetector(
            onTap: () => _confirmDelete(context, ref),
            child: const Icon(Icons.close_rounded,
                size: 18, color: Colors.black26),
          ),
        ],
      ]),
    );
  }

  Future<void> _confirmDelete(BuildContext ctx, WidgetRef ref) async {
    final ok = await showDialog<bool>(context: ctx,
      builder: (_) => AlertDialog(
        title: const Text('Delete this count?',
            style: TextStyle(fontSize: 15)),
        content: Text('${count.binQrCode} — ${count.physicalQty} pcs'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete',
                style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (ok == true) {
      await ref.read(countsProvider(sessionId).notifier)
          .delete(count.id);
    }
  }
}

class _StatChip extends StatelessWidget {
  final String count, label;
  final Color  color;
  const _StatChip(this.count, this.label, this.color);
  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min, children: [
    Text(count, style: TextStyle(fontSize: 18,
        fontWeight: FontWeight.w800, color: color)),
    const SizedBox(width: 4),
    Text(label, style: TextStyle(fontSize: 11,
        color: color.withValues(alpha: 0.7))),
  ]);
}
