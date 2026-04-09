import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

enum WorkerMode { free, grn, pick, audit }

class ModeService {
  static WorkerMode _mode    = WorkerMode.free;
  static String?    _taskId;
  static String?    _activeLineId;

  static WorkerMode get current      => _mode;
  static String?    get taskId       => _taskId;
  static String?    get activeLineId => _activeLineId;
  static bool       get isLocked     => _mode != WorkerMode.free;

  static Future<void> enter(WorkerMode mode, String taskId) async {
    _mode   = mode;
    _taskId = taskId;
    final p = await SharedPreferences.getInstance();
    await p.setString('mode', mode.name);
    await p.setString('task', taskId);
    await p.setString('mode_saved_at',
      DateTime.now().toIso8601String());
  }

  static Future<void> exit() async {
    _mode         = WorkerMode.free;
    _taskId       = null;
    _activeLineId = null;
    final p = await SharedPreferences.getInstance();
    await p.remove('mode');
    await p.remove('task');
    await p.remove('mode_saved_at');
  }

  static void setActiveLine(String? lineId) {
    _activeLineId = lineId;
  }

  static Future<void> restore() async {
    final p = await SharedPreferences.getInstance();
    final mName   = p.getString('mode');
    final tId     = p.getString('task');
    final savedAt = p.getString('mode_saved_at');
    if (mName == null || tId == null) return;

    final mode = WorkerMode.values.firstWhere(
      (m) => m.name == mName,
      orElse: () => WorkerMode.free);
    if (mode == WorkerMode.free) return;

    // Check age — 4 hour timeout
    if (savedAt != null) {
      final age = DateTime.now()
        .difference(DateTime.parse(savedAt));
      if (age.inHours >= 4) { await exit(); return; }
    }

    // Online: validate task still active
    try {
      bool valid = false;
      final db = Supabase.instance.client;
      if (mode == WorkerMode.grn) {
        final r = await db.from('grn_headers')
          .select('status').eq('id', tId).maybeSingle();
        valid = r?['status'] == 'OPEN';
      } else if (mode == WorkerMode.pick) {
        final r = await db.from('pick_lists')
          .select('status').eq('id', tId).maybeSingle();
        valid = r != null &&
          (r['status'] == 'OPEN' || r['status'] == 'IN_PROGRESS');
      } else if (mode == WorkerMode.audit) {
        final r = await db.from('audit_sessions')
          .select('status').eq('id', tId).maybeSingle();
        valid = r?['status'] == 'OPEN';
      }
      if (valid) { _mode = mode; _taskId = tId; }
      else { await exit(); }
    } catch (_) {
      // Offline — trust cache (already age-checked above)
      _mode = mode; _taskId = tId;
    }
  }

  static bool canEnter(WorkerMode requested) {
    if (_mode == WorkerMode.free) return true;
    return _mode == requested;
  }
}
