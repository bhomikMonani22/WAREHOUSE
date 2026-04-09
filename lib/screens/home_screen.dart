// lib/screens/home_screen.dart
// 4 big tiles: GRN IN | PICK OUT | AUDIT | LOOKUP
// Dark theme, mode lock, offline banner, device rename.

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import '../theme/app_theme.dart';
import '../services/mode_service.dart';
import '../services/device_service.dart';
import '../services/local_cache_service.dart';
import '../services/sync_manager.dart';
import '../services/db_service.dart';
import 'grn/grn_picker_screen.dart';
import 'pick/pick_list_screen.dart';
import 'audit/audit_screen.dart';
import 'bin_lookup_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen>
    with WidgetsBindingObserver {
  bool _online     = true;
  int  _pending    = 0;
  int  _failed     = 0;
  int  _openGrns   = 0;
  int  _activePicks = 0;
  Timer? _refreshTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
    _refreshTimer = Timer.periodic(
      const Duration(seconds: 30), (_) => _refresh());
  }

  Future<void> _init() async {
    await DeviceService.init();
    await ModeService.restore();
    await DbService.releaseStalePickClaims();
    _refresh();
  }

  Future<void> _refresh() async {
    final conn = await Connectivity().checkConnectivity();
    if (mounted) {
      setState(() {
        _online  = conn.any((r) => r != ConnectivityResult.none);
        _pending = LocalCacheService.pendingCount;
        _failed  = LocalCacheService.failedCount;
      });
    }
    try {
      final db = Supabase.instance.client;
      final grns  = await db.from('grn_headers')
          .select('id').eq('status', 'OPEN');
      final picks = await db.from('pick_lists')
          .select('id')
          .inFilter('status', ['OPEN', 'IN_PROGRESS']);
      if (mounted) {
        setState(() {
          _openGrns    = (grns as List).length;
          _activePicks = (picks as List).length;
        });
      }
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      ModeService.restore();
      _refresh();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _refreshTimer?.cancel();
    super.dispose();
  }

  void _goTo(WorkerMode mode, Widget Function() builder) {
    if (!ModeService.canEnter(mode)) {
      _showLockWarning(); return;
    }
    Navigator.push(context,
        MaterialPageRoute(builder: (_) => builder()))
        .then((_) => _refresh());
  }

  void _showLockWarning() {
    showDialog(context: context, builder: (_) => Dialog(
      backgroundColor: kCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: kWarning, width: 2)),
      child: Padding(padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('⚠️', style: TextStyle(fontSize: 48)),
          const SizedBox(height: 12),
          Text(
            'IN ${ModeService.current.name.toUpperCase()} MODE',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 20,
              fontWeight: FontWeight.w800, color: kWarning)),
          const SizedBox(height: 12),
          const Text('Finish your current task first.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 16, color: Colors.white70)),
          const SizedBox(height: 24),
          PrimaryBtn(
            label: 'GO BACK TO TASK',
            onTap: () => Navigator.pop(context)),
          const SizedBox(height: 8),
          GhostBtn(
            label: 'EMERGENCY EXIT',
            borderColor: kError,
            onTap: () => _confirmEmergencyExit()),
        ])),
    ));
  }

  Future<void> _confirmEmergencyExit() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: kCard,
        title: const Text('Emergency Exit?',
          style: TextStyle(color: Colors.white)),
        content: const Text(
          'Uncompleted scans are saved locally and will sync later.',
          style: TextStyle(color: Colors.white70)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false),
            child: const Text('CANCEL')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: kError),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('EXIT',
              style: TextStyle(color: Colors.white))),
        ],
      ),
    );
    if (confirm != true) return;
    final lineId = ModeService.activeLineId;
    if (lineId != null && ModeService.current == WorkerMode.pick) {
      try {
        final label = await DeviceService.getDeviceLabel();
        await Supabase.instance.client
            .from('pick_list_lines')
            .update({'claimed_by_device': null, 'claimed_at': null})
            .eq('id', lineId)
            .eq('claimed_by_device', label);
      } catch (_) {}
    }
    await ModeService.exit();
    if (mounted) {
      Navigator.pop(context);
      setState(() {});
    }
  }

  Future<void> _renameDevice() async {
    final current = await DeviceService.getDeviceLabel();
    if (!mounted) return;
    final ctrl = TextEditingController(text: current);
    final result = await showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: kCard,
        title: const Text('Device Name',
          style: TextStyle(color: Colors.white)),
        content: TextField(
          controller: ctrl,
          style: const TextStyle(
            color: Colors.white, fontFamily: 'monospace', fontSize: 18),
          textCapitalization: TextCapitalization.characters,
          decoration: const InputDecoration(
            hintText: 'e.g. EDA52-1',
            hintStyle: TextStyle(color: kMuted))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context),
            child: const Text('CANCEL')),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, ctrl.text.trim()),
            child: const Text('SAVE')),
        ],
      ),
    );
    if (result == null || result.isEmpty) return;
    try {
      final uid = Supabase.instance.client
          .auth.currentUser?.id ?? '';
      final existing = await Supabase.instance.client
          .from('device_sessions')
          .select('user_id')
          .eq('device_label', result)
          .neq('user_id', uid)
          .maybeSingle();
      if (existing != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('$result already used by another device'),
          backgroundColor: kError));
        return;
      }
    } catch (_) {}
    await DeviceService.setDeviceLabel(result);
    if (mounted) setState(() {});
  }

  Future<void> _retryFailedScans() async {
    final failed = LocalCacheService.getFailedScans();
    int moved = 0;
    for (final entry in failed.entries) {
      final item = Map.from(entry.value)..remove('failed_at');
      item['attempts'] = 0;
      await LocalCacheService.queueScan(
        item['type'] as String,
        Map<String, dynamic>.from(item['data'] as Map));
      await LocalCacheService.removeFailedScan(entry.key);
      moved++;
    }
    await SyncManager.forceSyncNow();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('$moved scans back in queue'),
        backgroundColor: kSuccess));
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final deviceLabel = DeviceService.label ?? 'EDA52';
    return Scaffold(
      backgroundColor: kBg,
      body: SafeArea(child: Column(children: [

        // ── Top bar ──────────────────────────────────────────
        Container(
          color: kSurface,
          padding: const EdgeInsets.symmetric(
            horizontal: 16, vertical: 12),
          child: Row(children: [
            GestureDetector(
              onTap: _renameDevice,
              child: Row(children: [
                Text(deviceLabel,
                  style: const TextStyle(
                    fontSize: 16, fontWeight: FontWeight.w800,
                    color: kYellow, fontFamily: 'monospace')),
                const SizedBox(width: 4),
                const Icon(Icons.edit, size: 14, color: kMuted),
              ])),
            const Spacer(),
            if (_pending > 0) GestureDetector(
              onTap: () => SyncManager.forceSyncNow()
                  .then((_) => _refresh()),
              child: Container(
                margin: const EdgeInsets.only(right: 8),
                padding: const EdgeInsets.symmetric(
                  horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: kYellow.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(12)),
                child: Text('⟳ $_pending',
                  style: const TextStyle(
                    fontSize: 12, color: kYellow,
                    fontWeight: FontWeight.w700)))),
            Container(
              width: 10, height: 10,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: _online ? kSuccess : kError)),
          ])),

        // ── Mode lock banner ─────────────────────────────────
        if (ModeService.isLocked)
          GestureDetector(
            onTap: _showLockWarning,
            child: Container(
              color: kYellow,
              padding: const EdgeInsets.symmetric(
                horizontal: 16, vertical: 10),
              child: Row(children: [
                const Icon(Icons.lock, color: Colors.black, size: 16),
                const SizedBox(width: 8),
                Text(
                  'ACTIVE: ${ModeService.current.name.toUpperCase()}',
                  style: const TextStyle(
                    color: Colors.black,
                    fontWeight: FontWeight.w800, fontSize: 14)),
                const Spacer(),
                const Text('TAP TO MANAGE',
                  style: TextStyle(
                    color: Colors.black54, fontSize: 12)),
              ])),
          ),

        // ── Failed scans banner ──────────────────────────────
        if (_failed > 0) Container(
          color: kError,
          padding: const EdgeInsets.symmetric(
            horizontal: 16, vertical: 8),
          child: Row(children: [
            const Icon(Icons.error_outline,
              color: Colors.white, size: 16),
            const SizedBox(width: 8),
            Expanded(child: Text(
              '$_failed scans failed permanently',
              style: const TextStyle(
                color: Colors.white, fontSize: 13,
                fontWeight: FontWeight.w700))),
            GestureDetector(
              onTap: _retryFailedScans,
              child: const Text('RETRY',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w900,
                  decoration: TextDecoration.underline))),
          ])),

        // ── 4 Big tiles ──────────────────────────────────────
        Expanded(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: GridView.count(
              crossAxisCount: 2,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              childAspectRatio: 1.0,
              children: [
                _Tile(
                  emoji: '📥',
                  label: 'GRN IN',
                  subtitle: '$_openGrns open deliveries',
                  color: kSuccess,
                  badge: _openGrns,
                  onTap: () => _goTo(WorkerMode.grn,
                    () => const GrnPickerScreen())),
                _Tile(
                  emoji: '📤',
                  label: 'PICK OUT',
                  subtitle: '$_activePicks active lists',
                  color: kYellow,
                  badge: _activePicks,
                  onTap: () => _goTo(WorkerMode.pick,
                    () => const PickListScreen())),
                _Tile(
                  emoji: '📊',
                  label: 'AUDIT',
                  subtitle: 'Scan shelf + count parts',
                  color: kWarning,
                  onTap: () => _goTo(WorkerMode.audit,
                    () => const AuditScreen())),
                _Tile(
                  emoji: '🔍',
                  label: 'LOOKUP',
                  subtitle: 'Find any part or bin',
                  color: const Color(0xFF3B82F6),
                  onTap: () => Navigator.push(context,
                    MaterialPageRoute(
                      builder: (_) => const BinLookupScreen()))),
              ],
            ),
          ),
        ),

      ])),
    );
  }
}

class _Tile extends StatelessWidget {
  final String emoji, label, subtitle;
  final Color color;
  final VoidCallback onTap;
  final int badge;
  const _Tile({required this.emoji, required this.label,
    required this.subtitle, required this.color,
    required this.onTap, this.badge = 0});

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: kCard,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: color.withValues(alpha: 0.3), width: 1.5)),
      child: Stack(children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(emoji, style: const TextStyle(fontSize: 40)),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: const TextStyle(
                  fontSize: 22, fontWeight: FontWeight.w800,
                  color: Colors.white)),
                const SizedBox(height: 4),
                Text(subtitle,
                  style: TextStyle(fontSize: 12, color: color)),
              ]),
          ]),
        if (badge > 0) Positioned(top: 0, right: 0,
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(20)),
            child: Text('$badge', style: const TextStyle(
              fontSize: 14, fontWeight: FontWeight.w900,
              color: Colors.black)))),
      ])),
  );
}
