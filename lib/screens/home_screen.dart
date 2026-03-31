// lib/screens/home_screen.dart
// 4 tabs: AUDIT | GRN IN | PICK OUT | LOOKUP
// Top bar shows device label (editable) + connection dot.
// Yellow banner shows pending offline scans with tap-to-sync.

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../main.dart';
import '../models/models.dart';
import '../providers/providers.dart';
import '../services/db_service.dart';
import '../services/device_service.dart';
import '../services/local_cache_service.dart';
import '../services/sync_manager.dart';
import 'audit/audit_screen.dart';
import 'grn/grn_picker_screen.dart';
import 'pick/pick_list_screen.dart';
import 'scanner_screen.dart';
import 'session_screen.dart';
import 'admin/device_monitor_screen.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});
  @override
  ConsumerState<HomeScreen> createState() => _HomeState();
}

class _HomeState extends ConsumerState<HomeScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tab;

  String _deviceLabel   = 'Loading…';
  int    _openGrns      = 0;
  int    _openPickLists = 0;
  int    _pendingScans  = 0;
  bool   _isSyncing     = false;
  Timer? _badgeTimer;

  @override
  void initState() {
    super.initState();
    _tab = TabController(length: 4, vsync: this);
    _loadMeta();
    _badgeTimer = Timer.periodic(
        const Duration(seconds: 30), (_) => _loadBadges());
    SyncManager.setOnSyncComplete(_onSyncComplete);
  }

  @override
  void dispose() {
    _tab.dispose();
    _badgeTimer?.cancel();
    super.dispose();
  }

  void _onSyncComplete() {
    if (mounted) _loadBadges();
  }

  Future<void> _loadMeta() async {
    final label = await DeviceService.getDeviceLabel();
    if (mounted) setState(() => _deviceLabel = label);
    _loadBadges();
  }

  Future<void> _loadBadges() async {
    final pending = LocalCacheService.pendingCount;
    if (mounted) setState(() => _pendingScans = pending);
    try {
      final grns  = await DbService.countOpenGrns();
      final picks = await DbService.countOpenPickLists();
      if (mounted) {
        setState(() {
          _openGrns      = grns;
          _openPickLists = picks;
        });
      }
    } catch (_) {}
  }

  Future<void> _forcSync() async {
    if (_isSyncing) return;
    setState(() => _isSyncing = true);
    try {
      final result = await SyncManager.forceSyncNow();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              result.failed == 0
                  ? 'Synced ${result.synced} scan${result.synced == 1 ? '' : 's'} successfully'
                  : 'Synced ${result.synced}, failed ${result.failed}'),
          backgroundColor: result.failed == 0 ? kSuccess : kError,
          behavior: SnackBarBehavior.floating,
        ));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Sync failed: $e'),
          backgroundColor: kError,
          behavior: SnackBarBehavior.floating,
        ));
      }
    } finally {
      if (mounted) {
        setState(() => _isSyncing = false);
        _loadBadges();
      }
    }
  }

  void _editDeviceLabel() {
    final ctrl = TextEditingController(text: _deviceLabel);
    showDialog(context: context, builder: (_) => AlertDialog(
      title: const Text('Device Name'),
      content: TextField(controller: ctrl, autofocus: true,
          decoration: const InputDecoration(border: OutlineInputBorder())),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context),
            child: const Text('Cancel')),
        ElevatedButton(
          onPressed: () async {
            final label = ctrl.text.trim();
            if (label.isEmpty) return;
            await DeviceService.setDeviceLabel(label);
            setState(() => _deviceLabel = label);
            if (mounted) Navigator.pop(context);
          },
          style: ElevatedButton.styleFrom(
              backgroundColor: kYellow, foregroundColor: Colors.black),
          child: const Text('SAVE'),
        ),
      ],
    ));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: GestureDetector(
          onTap: _editDeviceLabel,
          child: Row(children: [
            const Icon(Icons.warehouse_rounded, size: 18),
            const SizedBox(width: 8),
            Text(_deviceLabel,
                style: const TextStyle(fontSize: 15,
                    fontWeight: FontWeight.w600)),
            const SizedBox(width: 4),
            const Icon(Icons.edit_rounded, size: 12,
                color: Colors.white54),
          ]),
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: Center(
              child: Container(width: 8, height: 8,
                  decoration: const BoxDecoration(
                      color: Colors.green, shape: BoxShape.circle)),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.monitor_rounded, size: 20),
            tooltip: 'Live Devices',
            onPressed: () => Navigator.push(context, MaterialPageRoute(
                builder: (_) => const DeviceMonitorScreen())),
          ),
          IconButton(
            icon: const Icon(Icons.logout_rounded),
            onPressed: () async => DbService.signOut(),
          ),
        ],
        bottom: TabBar(
          controller: _tab,
          indicatorColor: kYellow,
          labelColor: kYellow,
          unselectedLabelColor: Colors.white60,
          labelStyle: const TextStyle(
              fontWeight: FontWeight.w700, fontSize: 11),
          tabs: [
            const Tab(
              icon: Icon(Icons.checklist_rounded, size: 18),
              text: 'AUDIT',
            ),
            Tab(
              icon: Badge(
                isLabelVisible: _openGrns > 0,
                label: Text('$_openGrns'),
                child: const Icon(Icons.arrow_downward_rounded, size: 18),
              ),
              text: 'GRN IN',
            ),
            Tab(
              icon: Badge(
                isLabelVisible: _openPickLists > 0,
                label: Text('$_openPickLists'),
                child: const Icon(Icons.arrow_upward_rounded, size: 18),
              ),
              text: 'PICK OUT',
            ),
            const Tab(
              icon: Icon(Icons.search_rounded, size: 18),
              text: 'LOOKUP',
            ),
          ],
        ),
      ),
      body: Column(
        children: [
          if (_pendingScans > 0) _PendingSyncBanner(
            pendingCount: _pendingScans,
            isSyncing: _isSyncing,
            onSync: _forcSync,
          ),
          Expanded(
            child: TabBarView(
              controller: _tab,
              children: const [
                AuditScreen(),
                GrnPickerScreen(),
                PickListScreen(),
                _LookupTab(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ── Pending sync banner ───────────────────────────────────────
class _PendingSyncBanner extends StatelessWidget {
  final int pendingCount;
  final bool isSyncing;
  final VoidCallback onSync;

  const _PendingSyncBanner({
    required this.pendingCount,
    required this.isSyncing,
    required this.onSync,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: isSyncing ? null : onSync,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        color: kYellow,
        child: Row(children: [
          if (isSyncing)
            const SizedBox(
              width: 14, height: 14,
              child: CircularProgressIndicator(
                  strokeWidth: 2, color: Colors.black54),
            )
          else
            const Icon(Icons.cloud_upload_outlined,
                size: 16, color: Colors.black87),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              isSyncing
                  ? 'Syncing $pendingCount offline scan${pendingCount == 1 ? '' : 's'}…'
                  : '$pendingCount offline scan${pendingCount == 1 ? '' : 's'} pending — tap to sync',
              style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Colors.black87),
            ),
          ),
          if (!isSyncing)
            const Icon(Icons.chevron_right_rounded,
                size: 16, color: Colors.black54),
        ]),
      ),
    );
  }
}

// ── Lookup tab — stock count sessions ────────────────────────
class _LookupTab extends ConsumerWidget {
  const _LookupTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sessions = ref.watch(sessionsProvider);
    return Scaffold(
      backgroundColor: kBg,
      body: sessions.when(
        loading: () => const Center(
            child: CircularProgressIndicator(color: kYellow)),
        error: (e, _) => Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('Error: $e', style: const TextStyle(color: kError)),
          const SizedBox(height: 12),
          ElevatedButton(
            onPressed: () =>
                ref.read(sessionsProvider.notifier).refresh(),
            style: ElevatedButton.styleFrom(
                backgroundColor: kYellow, foregroundColor: Colors.black,
                elevation: 0),
            child: const Text('Retry'),
          ),
        ])),
        data: (list) {
          if (list.isEmpty) return _emptyState(context, ref);
          final open   = list.where((s) => s.isOpen).toList();
          final closed = list.where((s) => s.isClosed).toList();
          return RefreshIndicator(
            color: kYellow,
            onRefresh: () =>
                ref.read(sessionsProvider.notifier).refresh(),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (open.isNotEmpty) ...[
                  _sectionLabel('ACTIVE', Colors.green),
                  ...open.map((s) => _SessionCard(s)),
                  const SizedBox(height: 12),
                ],
                if (closed.isNotEmpty) ...[
                  _sectionLabel('CLOSED', Colors.grey),
                  ...closed.map((s) => _SessionCard(s)),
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
        label: const Text('New Session',
            style: TextStyle(fontWeight: FontWeight.w700)),
        onPressed: () => _showNewSession(context, ref),
      ),
    );
  }

  Widget _emptyState(BuildContext ctx, WidgetRef ref) =>
      Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Icon(Icons.inventory_2_outlined,
            size: 56, color: Colors.black26),
        const SizedBox(height: 14),
        const Text('No stock count sessions yet',
            style: TextStyle(fontSize: 15, color: Colors.black45)),
        const SizedBox(height: 20),
        ElevatedButton.icon(
          onPressed: () => _showNewSession(ctx, ref),
          icon: const Icon(Icons.add_rounded, size: 16),
          label: const Text('New Session'),
          style: ElevatedButton.styleFrom(
              backgroundColor: kYellow, foregroundColor: Colors.black,
              elevation: 0),
        ),
      ]));

  Widget _sectionLabel(String t, Color c) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(t, style: TextStyle(fontSize: 11,
        fontWeight: FontWeight.w700, letterSpacing: 1.2, color: c)),
  );

  void _showNewSession(BuildContext ctx, WidgetRef ref) {
    final ctrl = TextEditingController(
        text: 'Count ${DateFormat('MMM yyyy').format(DateTime.now())}');
    showDialog(context: ctx, builder: (_) => AlertDialog(
      title: const Text('New Stock Count',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
      content: TextField(
        controller: ctrl, autofocus: true,
        decoration: const InputDecoration(
            hintText: 'Session name', border: OutlineInputBorder()),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel')),
        ElevatedButton(
          onPressed: () async {
            Navigator.pop(ctx);
            final s = await ref.read(sessionsProvider.notifier)
                .create(ctrl.text.trim());
            if (s != null && ctx.mounted) {
              Navigator.push(ctx, MaterialPageRoute(
                  builder: (_) => ScannerScreen(session: s)));
            }
          },
          style: ElevatedButton.styleFrom(
              backgroundColor: kYellow, foregroundColor: Colors.black,
              elevation: 0),
          child: const Text('Create & Start',
              style: TextStyle(fontWeight: FontWeight.w700)),
        ),
      ],
    ));
  }
}

// ── Session card ──────────────────────────────────────────────
class _SessionCard extends ConsumerWidget {
  final StockSession s;
  const _SessionCard(this.s);

  @override
  Widget build(BuildContext context, WidgetRef ref) => Container(
    margin: const EdgeInsets.only(bottom: 10),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(
          color: s.isOpen
              ? Colors.green.withValues(alpha: 0.3)
              : const Color(0xFFE8E8E4),
          width: 0.7),
      boxShadow: [BoxShadow(
          color: Colors.black.withValues(alpha: 0.04),
          blurRadius: 8, offset: const Offset(0, 2))],
    ),
    child: InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => Navigator.push(context, MaterialPageRoute(
        builder: (_) => s.isOpen
            ? ScannerScreen(session: s)
            : SessionScreen(session: s),
      )),
      child: Padding(padding: const EdgeInsets.all(14),
          child: Row(children: [
        Container(width: 4, height: 52,
            decoration: BoxDecoration(
                color: s.isOpen ? Colors.green : Colors.grey.shade300,
                borderRadius: BorderRadius.circular(2))),
        const SizedBox(width: 12),
        Expanded(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(s.name, style: const TextStyle(
              fontSize: 15, fontWeight: FontWeight.w700)),
          const SizedBox(height: 2),
          Text('${s.binsCounted} bins · ${s.totalQty} pcs',
              style: TextStyle(fontSize: 12,
                  color: Colors.grey.shade600)),
          Text(_fmt(s.createdAt),
              style: TextStyle(fontSize: 11,
                  color: Colors.grey.shade400)),
        ])),
        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
                color: (s.isOpen ? Colors.green : Colors.grey)
                    .withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(20)),
            child: Text(s.status, style: TextStyle(
                fontSize: 10, fontWeight: FontWeight.w600,
                color: s.isOpen ? Colors.green : Colors.grey)),
          ),
          const SizedBox(height: 6),
          Icon(s.isOpen
              ? Icons.qr_code_scanner_rounded
              : Icons.chevron_right_rounded,
              color: s.isOpen ? kYellow : Colors.grey.shade400,
              size: 20),
        ]),
      ])),
    ),
  );

  String _fmt(String iso) {
    try {
      return DateFormat('dd MMM yyyy')
          .format(DateTime.parse(iso).toLocal());
    } catch (_) { return iso; }
  }
}
