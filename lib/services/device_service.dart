// lib/services/device_service.dart
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter/foundation.dart';

class DeviceService {
  static String _label = 'EDA52';
  static int _scansToday = 0;

  static String? get label => _label;

  static Future<void> init() async {
    final p = await SharedPreferences.getInstance();
    _label = p.getString('device_label') ?? 'EDA52';
  }

  static Future<String> getDeviceLabel() async {
    final p = await SharedPreferences.getInstance();
    _label = p.getString('device_label') ?? 'EDA52';
    return _label;
  }

  static Future<void> setDeviceLabel(String label) async {
    _label = label;
    final p = await SharedPreferences.getInstance();
    await p.setString('device_label', label);
  }

  static void incrementScanCount() => _scansToday++;

  static Future<void> heartbeat(String mode, String task) async {
    _scansToday++;
    try {
      final uid = Supabase.instance.client.auth.currentUser?.id;
      if (uid == null) return;
      await Supabase.instance.client
        .from('device_sessions')
        .upsert({
          'user_id':       uid,
          'device_label':  _label,
          'current_mode':  mode,
          'current_task':  task,
          'last_seen_at':  DateTime.now().toIso8601String(),
          'scans_today':   _scansToday,
        }, onConflict: 'user_id');
    } catch (e) {
      debugPrint('[Device] Heartbeat failed: $e');
    }
  }
}
