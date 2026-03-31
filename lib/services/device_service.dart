// lib/services/device_service.dart
import 'package:device_info_plus/device_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class DeviceService {
  static String? _deviceLabel;

  static Future<String> getDeviceLabel() async {
    if (_deviceLabel != null) return _deviceLabel!;
    final prefs = await SharedPreferences.getInstance();
    _deviceLabel = prefs.getString('device_label');
    if (_deviceLabel == null) {
      final info = DeviceInfoPlugin();
      try {
        final android = await info.androidInfo;
        _deviceLabel = android.model;
      } catch (_) {
        _deviceLabel = 'Device';
      }
      await prefs.setString('device_label', _deviceLabel!);
    }
    return _deviceLabel!;
  }

  static Future<void> setDeviceLabel(String label) async {
    _deviceLabel = label;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('device_label', label);
  }

  static Future<void> heartbeat(String mode, String task) async {
    final uid = Supabase.instance.client.auth.currentUser?.id;
    if (uid == null) return;
    final label = await getDeviceLabel();
    try {
      await Supabase.instance.client.from('device_sessions').upsert({
        'user_id': uid,
        'device_label': label,
        'last_seen_at': DateTime.now().toIso8601String(),
        'current_mode': mode,
        'current_task': task,
      }, onConflict: 'user_id');
    } catch (_) {}
  }
}
