import 'package:flutter/services.dart';
import 'package:vibration/vibration.dart';

class FeedbackService {
  static bool _busy = false;
  static const _ch = MethodChannel('yantrayug/tone');

  static Future<void> success() async {
    if (_busy) return;
    _busy = true;
    try {
      HapticFeedback.lightImpact();
      _vib([0, 60], [0, 120]);
      _tone('success');
    } finally {
      await Future.delayed(const Duration(milliseconds: 300));
      _busy = false;
    }
  }

  static Future<void> error() async {
    if (_busy) return;
    _busy = true;
    try {
      HapticFeedback.heavyImpact();
      _vib([0, 250, 100, 250], [0, 255, 0, 255]);
      _tone('error');
    } finally {
      await Future.delayed(const Duration(milliseconds: 600));
      _busy = false;
    }
  }

  static Future<void> warning() async {
    if (_busy) return;
    _busy = true;
    try {
      HapticFeedback.mediumImpact();
      _vib([0, 150], [0, 180]);
      _tone('warning');
    } finally {
      await Future.delayed(const Duration(milliseconds: 400));
      _busy = false;
    }
  }

  static Future<void> duplicate() async {
    if (_busy) return;
    _busy = true;
    try {
      _vib([0, 80, 80, 80], [0, 150, 0, 150]);
      _tone('duplicate');
    } finally {
      await Future.delayed(const Duration(milliseconds: 350));
      _busy = false;
    }
  }

  static Future<void> celebrate() async {
    for (int i = 0; i < 3; i++) {
      if (_busy) { await Future.delayed(const Duration(milliseconds: 250)); continue; }
      _busy = true;
      HapticFeedback.lightImpact();
      _vib([0, 80], [0, 200]);
      _tone('success');
      await Future.delayed(const Duration(milliseconds: 220));
      _busy = false;
    }
  }

  static void _vib(List<int> pattern, List<int> intensities) async {
    try {
      if (await Vibration.hasVibrator()) {
        Vibration.vibrate(pattern: pattern, intensities: intensities);
      }
    } catch (_) {}
  }

  static void _tone(String type) async {
    try { await _ch.invokeMethod('tone', type); } catch (_) {}
  }
}
