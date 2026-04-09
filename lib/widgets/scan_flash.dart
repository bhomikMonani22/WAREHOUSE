import 'package:flutter/material.dart';

class ScanFlash extends StatefulWidget {
  final Widget child;
  const ScanFlash({super.key, required this.child});

  @override
  State<ScanFlash> createState() => ScanFlashState();
}

class ScanFlashState extends State<ScanFlash>
    with SingleTickerProviderStateMixin {
  late AnimationController _ctrl;
  Color _color = Colors.transparent;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 350));
    _ctrl.addStatusListener((s) {
      if (s == AnimationStatus.completed) _ctrl.reverse();
    });
  }

  void success() => _flash(const Color(0xFF22C55E));
  void error()   => _flash(const Color(0xFFEF4444));
  void warning() => _flash(const Color(0xFFF97316));

  void _flash(Color color) {
    if (!mounted) return;
    setState(() => _color = color);
    _ctrl.forward(from: 0);
  }

  @override
  void dispose() { _ctrl.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _ctrl,
    builder: (_, child) => Stack(children: [
      child!,
      if (_ctrl.value > 0)
        Positioned.fill(child: IgnorePointer(
          child: Container(
            color: _color.withValues(
              alpha: 0.3 * (1 - _ctrl.value))))),
    ]),
    child: widget.child,
  );
}
