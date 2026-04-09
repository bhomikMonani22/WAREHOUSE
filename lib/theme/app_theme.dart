import 'package:flutter/material.dart';

const kYellow  = Color(0xFFF5C800);
const kBg      = Color(0xFF0D0D0D);
const kSurface = Color(0xFF161616);
const kCard    = Color(0xFF1E1E1E);
const kBorder  = Color(0xFF2A2A2A);
const kSuccess = Color(0xFF22C55E);
const kError   = Color(0xFFEF4444);
const kWarning = Color(0xFFF97316);
const kMuted   = Color(0xFF888880);

const kFontBin    = 48.0;
const kFontCount  = 56.0;
const kFontPart   = 22.0;
const kFontName   = 18.0;
const kFontLabel  = 14.0;
const kBtnHeight  = 64.0;
const kBtnHeightSm = 48.0;
const kBtnRadius  = 12.0;

class AppTheme {
  static ThemeData get dark => ThemeData(
    brightness: Brightness.dark,
    scaffoldBackgroundColor: kBg,
    colorScheme: const ColorScheme.dark(
      primary: kYellow, secondary: kYellow,
      surface: kCard, error: kError),
    appBarTheme: const AppBarTheme(
      backgroundColor: kSurface,
      foregroundColor: Colors.white,
      elevation: 0,
      titleTextStyle: TextStyle(
        fontSize: 15, fontWeight: FontWeight.w700,
        color: Colors.white, letterSpacing: 0.5)),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: kYellow,
        foregroundColor: Colors.black,
        minimumSize: const Size(double.infinity, kBtnHeight),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(kBtnRadius)),
        textStyle: const TextStyle(
          fontSize: 18, fontWeight: FontWeight.w800,
          letterSpacing: 0.5))),
  );
}

class BigBinCard extends StatelessWidget {
  final String binCode;
  final String? subLabel;
  final bool confirmed;
  final bool warning;
  const BigBinCard({super.key, required this.binCode,
    this.subLabel, this.confirmed = false, this.warning = false});

  @override
  Widget build(BuildContext context) {
    final color = warning ? kWarning : confirmed ? kSuccess : kYellow;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 24),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color, width: 2)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(
          warning ? '⚠️ WRONG SHELF' :
          confirmed ? '✓ CONFIRMED' : '📦 PUT IN BIN',
          style: TextStyle(fontSize: kFontLabel,
            fontWeight: FontWeight.w700,
            color: color, letterSpacing: 1.5)),
        const SizedBox(height: 6),
        Text(binCode,
          style: TextStyle(fontSize: kFontBin,
            fontWeight: FontWeight.w900, color: color,
            letterSpacing: 1, fontFamily: 'monospace')),
        if (subLabel != null) ...[
          const SizedBox(height: 4),
          Text(subLabel!, style: const TextStyle(
            fontSize: kFontLabel, color: kMuted))],
      ]),
    );
  }
}

class PrimaryBtn extends StatelessWidget {
  final String label;
  final VoidCallback? onTap;
  final Color color;
  const PrimaryBtn({super.key, required this.label,
    this.onTap, this.color = kYellow});
  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: Container(
      width: double.infinity, height: kBtnHeight,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: onTap == null
          ? kMuted.withValues(alpha: 0.3) : color,
        borderRadius: BorderRadius.circular(kBtnRadius)),
      child: Text(label, style: TextStyle(
        fontSize: 18, fontWeight: FontWeight.w800,
        color: onTap == null ? kMuted : Colors.black,
        letterSpacing: 0.5))),
  );
}

class GhostBtn extends StatelessWidget {
  final String label;
  final VoidCallback? onTap;
  final Color borderColor;
  const GhostBtn({super.key, required this.label,
    this.onTap, this.borderColor = kMuted});
  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: Container(
      width: double.infinity, height: kBtnHeightSm,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        border: Border.all(
          color: borderColor.withValues(alpha: 0.5)),
        borderRadius: BorderRadius.circular(kBtnRadius)),
      child: Text(label, style: TextStyle(
        fontSize: 15, fontWeight: FontWeight.w600,
        color: borderColor))),
  );
}
