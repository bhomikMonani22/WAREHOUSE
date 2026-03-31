// lib/screens/admin/device_monitor_screen.dart
// Read-only view of all active Honeywell devices.
// Auto-refreshes every 10 seconds.

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../main.dart';
import '../../models/models.dart';
import '../../services/db_service.dart';

class DeviceMonitorScreen extends StatefulWidget {
  const DeviceMonitorScreen({super.key});
  @override
  State<DeviceMonitorScreen> createState() => _DeviceMonitorState();
}

class _DeviceMonitorState extends State<DeviceMonitorScreen> {
  List<DeviceSession> _devices = [];
  bool  _loading = true;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(const Duration(seconds: 10), (_) => _load());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final d = await DbService.fetchDeviceSessions();
      if (mounted) setState(() { _devices = d; _loading = false; });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: kBg,
    appBar: AppBar(
      title: const Text('Live Devices'),
      actions: [
        IconButton(
            icon: const Icon(Icons.refresh_rounded), onPressed: _load),
      ],
    ),
    body: _loading
        ? const Center(child: CircularProgressIndicator(color: kYellow))
        : _devices.isEmpty
            ? const Center(child: Text('No active devices in past 12 hours',
                style: TextStyle(color: Colors.black45)))
            : RefreshIndicator(
                color: kYellow,
                onRefresh: _load,
                child: ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: _devices.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (_, i) => _DeviceCard(_devices[i]),
                ),
              ),
  );
}

class _DeviceCard extends StatelessWidget {
  final DeviceSession d;
  const _DeviceCard(this.d);

  Color get _statusColor =>
      d.isActive ? Colors.green
      : d.isIdle  ? Colors.amber
      : Colors.grey;

  String get _statusLabel =>
      d.isActive ? 'ACTIVE'
      : d.isIdle  ? 'IDLE'
      : 'OFFLINE';

  @override
  Widget build(BuildContext context) {
    final lastSeen = _formatRelative(d.lastSeenAt);
    return Container(
      decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
              color: _statusColor.withValues(alpha: 0.3))),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(children: [
          // Status dot
          Container(width: 12, height: 12,
              decoration: BoxDecoration(
                  color: _statusColor, shape: BoxShape.circle)),
          const SizedBox(width: 12),
          Expanded(child: Column(
              crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Text(d.deviceLabel, style: const TextStyle(
                  fontSize: 16, fontWeight: FontWeight.w800)),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                    color: _statusColor.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(20)),
                child: Text(_statusLabel, style: TextStyle(
                    fontSize: 10, fontWeight: FontWeight.w700,
                    color: _statusColor)),
              ),
            ]),
            const SizedBox(height: 4),
            if (d.currentMode != null)
              Text('${d.currentMode} · ${d.currentTask ?? "—"}',
                  style: const TextStyle(
                      fontSize: 13, color: Colors.black54)),
            Text('Last seen: $lastSeen',
                style: const TextStyle(
                    fontSize: 11, color: Colors.black38)),
          ])),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text('${d.scansToday}',
                style: const TextStyle(fontSize: 22,
                    fontWeight: FontWeight.w800, color: kDark)),
            const Text('scans today',
                style: TextStyle(fontSize: 10, color: Colors.black38)),
          ]),
        ]),
      ),
    );
  }

  String _formatRelative(String isoStr) {
    try {
      final dt   = DateTime.parse(isoStr).toLocal();
      final diff = DateTime.now().difference(dt);
      if (diff.inSeconds < 60)  return '${diff.inSeconds}s ago';
      if (diff.inMinutes < 60)  return '${diff.inMinutes}m ago';
      if (diff.inHours   < 24)  return '${diff.inHours}h ago';
      return DateFormat('dd MMM HH:mm').format(dt);
    } catch (_) {
      return isoStr;
    }
  }
}
