// lib/screens/grn_list_screen.dart
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../main.dart';
import '../models/models.dart';
import '../providers/providers.dart';
import 'grn_create_screen.dart';
import 'grn_detail_screen.dart';

class GrnListScreen extends ConsumerWidget {
  const GrnListScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final grns = ref.watch(grnListProvider);

    return Scaffold(
      backgroundColor: kBg,
      body: grns.when(
        loading: () => const Center(
            child: CircularProgressIndicator(color: kYellow)),
        error: (e, _) => Center(child: Text('Error: $e')),
        data: (list) {
          if (list.isEmpty) {
            return Center(child: Column(
                mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.local_shipping_outlined,
                  size: 56, color: Colors.black26),
              const SizedBox(height: 14),
              const Text('No deliveries yet',
                  style: TextStyle(fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: Colors.black45)),
              const SizedBox(height: 20),
              ElevatedButton.icon(
                onPressed: () => _newGrn(context, ref),
                icon: const Icon(Icons.add_rounded, size: 16),
                label: const Text('New GRN'),
                style: ElevatedButton.styleFrom(
                    backgroundColor: kYellow,
                    foregroundColor: Colors.black,
                    elevation: 0),
              ),
            ]));
          }

          final open   = list.where((g) => g.isOpen).toList();
          final closed = list.where((g) => !g.isOpen).toList();

          return RefreshIndicator(
            color: kYellow,
            onRefresh: () =>
                ref.read(grnListProvider.notifier).refresh(),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (open.isNotEmpty) ...[
                  _sec('ACTIVE DELIVERIES', Colors.green),
                  ...open.map((g) => _GrnCard(g)),
                  const SizedBox(height: 12),
                ],
                if (closed.isNotEmpty) ...[
                  _sec('CLOSED', Colors.grey),
                  ...closed.map((g) => _GrnCard(g)),
                ],
                const SizedBox(height: 80),
              ],
            ),
          );
        },
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: kYellow,
        foregroundColor: Colors.black,
        icon: const Icon(Icons.add_rounded),
        label: const Text('New GRN',
            style: TextStyle(fontWeight: FontWeight.w700)),
        onPressed: () => _newGrn(context, ref),
      ),
    );
  }

  Widget _sec(String t, Color c) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(t, style: TextStyle(fontSize: 11,
        fontWeight: FontWeight.w700, letterSpacing: 1.2, color: c)),
  );

  void _newGrn(BuildContext ctx, WidgetRef ref) {
    Navigator.push(ctx, MaterialPageRoute(
        builder: (_) => const GrnCreateScreen())).then((_) =>
        ref.read(grnListProvider.notifier).refresh());
  }
}

class _GrnCard extends StatelessWidget {
  final GrnHeader g;
  const _GrnCard(this.g);

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 10),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(
        color: g.isOpen
            ? Colors.green.withValues(alpha: 0.3)
            : const Color(0xFFE8E8E4),
        width: g.isOpen ? 1 : 0.5),
      boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.04),
          blurRadius: 8, offset: const Offset(0, 2))],
    ),
    child: InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => Navigator.push(context, MaterialPageRoute(
          builder: (_) => GrnDetailScreen(grnId: g.id))),
      child: Padding(padding: const EdgeInsets.all(14),
        child: Row(children: [
          Container(width: 4, height: 52,
              decoration: BoxDecoration(
                color: g.isOpen ? Colors.green : Colors.grey.shade300,
                borderRadius: BorderRadius.circular(2))),
          const SizedBox(width: 12),
          Expanded(child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
            Row(children: [
              Text(g.grnNumber, style: const TextStyle(
                  fontSize: 14, fontWeight: FontWeight.w700)),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: (g.isOpen ? Colors.green : Colors.grey)
                      .withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(4)),
                child: Text(g.status, style: TextStyle(
                    fontSize: 9, fontWeight: FontWeight.w700,
                    color: g.isOpen ? Colors.green : Colors.grey)),
              ),
            ]),
            const SizedBox(height: 2),
            Text('Invoice: ${g.invoiceNumber}',
                style: TextStyle(fontSize: 12,
                    color: Colors.grey.shade600)),
            Text(_fmt(g.createdAt),
                style: TextStyle(fontSize: 11,
                    color: Colors.grey.shade400)),
          ])),
          Icon(g.isOpen
              ? Icons.qr_code_scanner_rounded
              : Icons.chevron_right_rounded,
              color: g.isOpen ? kYellow : Colors.grey.shade400,
              size: 20),
        ]),
      ),
    ),
  );

  String _fmt(String iso) {
    try { return DateFormat('dd MMM yyyy').format(
        DateTime.parse(iso).toLocal()); }
    catch (_) { return iso; }
  }
}
