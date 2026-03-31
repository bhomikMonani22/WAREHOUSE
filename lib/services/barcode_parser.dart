// lib/services/barcode_parser.dart
// Handles Hero MotoCorp part barcodes AND bin QR stickers.
//
// Hero box QR (Honeywell scanner):
//   D/GBDG0000972775/BCGCQJ5W8Z2R/13011AAT000S      /000001/0000304.00/AAD/1/G/000/00
//   index[1] = unique_serial (unique per physical piece)
//   index[2] = upiSerial (legacy, kept for stock count compat)
//   index[3] = part_no (trimmed, uppercase)
//   index[5] = mrp
//
// Bin QR sticker:
//   wa45-1m3|22105kpl900s  →  binCode | partNo
//   WA45-1M3               →  binCode only

// ─────────────────────────────────────────────────────────────
// NEW — Part barcode (for audit, pick, GRN picker)
// ─────────────────────────────────────────────────────────────
class ParsedPartBarcode {
  final String raw;
  final String partNo;       // index[3] trimmed uppercase
  final String uniqueSerial; // index[1] — unique per physical piece
  final double mrp;          // index[5]
  final bool isHero;

  const ParsedPartBarcode({
    required this.raw,
    required this.partNo,
    required this.uniqueSerial,
    required this.mrp,
    required this.isHero,
  });

  bool get isValid => partNo.isNotEmpty;
}

// ─────────────────────────────────────────────────────────────
// NEW — Bin QR sticker
// ─────────────────────────────────────────────────────────────
class ParsedBinBarcode {
  final String raw;
  final String binCode;
  final String? partNo;
  const ParsedBinBarcode({required this.raw, required this.binCode, this.partNo});
}

// ─────────────────────────────────────────────────────────────
// LEGACY — kept for backward compat with scanner_screen & providers
// ─────────────────────────────────────────────────────────────
class ParsedBarcode {
  final String raw;
  final String partNo;      // always uppercase trimmed
  final String upiSerial;   // unique box serial (index[2])
  final bool isHeroFormat;

  const ParsedBarcode({
    required this.raw,
    required this.partNo,
    required this.upiSerial,
    required this.isHeroFormat,
  });

  bool get isValid => partNo.isNotEmpty;
}

// ─────────────────────────────────────────────────────────────
// Parser — all methods in one class
// ─────────────────────────────────────────────────────────────
class BarcodeParser {

  // ── NEW: parse Hero box QR → ParsedPartBarcode ───────────────
  // unique_serial = index[1], part_no = index[3], mrp = index[5]
  static ParsedPartBarcode? parsePartQr(String raw) {
    final s = raw.trim();
    if (!s.contains('/')) return null;
    final parts = s.split('/');
    if (parts.length < 6) return null;
    final partNo = parts[3].trim().toUpperCase();
    final serial = parts[1].trim();
    final mrpStr = parts[5].trim();
    if (partNo.isEmpty || serial.isEmpty) return null;
    return ParsedPartBarcode(
      raw: s,
      partNo: partNo,
      uniqueSerial: serial,
      mrp: double.tryParse(mrpStr) ?? 0,
      isHero: s.startsWith('D/') || s.startsWith('d/'),
    );
  }

  // ── NEW: parse bin QR sticker → ParsedBinBarcode ─────────────
  static ParsedBinBarcode parseBinQr(String raw) {
    final s = raw.trim();
    if (s.contains('|')) {
      final parts = s.split('|');
      return ParsedBinBarcode(
        raw: s,
        binCode: parts[0].trim().toUpperCase(),
        partNo: parts.length > 1 ? parts[1].trim().toUpperCase() : null,
      );
    }
    return ParsedBinBarcode(raw: s, binCode: s.toUpperCase());
  }

  // ── NEW: auto-detect scan type ────────────────────────────────
  // Returns ParsedPartBarcode if it looks like a Hero box QR,
  // otherwise returns ParsedBinBarcode.
  static dynamic parseAuto(String raw) {
    final part = parsePartQr(raw);
    if (part != null && part.isValid) return part;
    return parseBinQr(raw);
  }

  // ── LEGACY: returns ParsedBarcode (for stock count scanner) ──
  static ParsedBarcode parse(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return _empty(s);

    // Hero standard: slash-delimited, 11 segments
    if (s.contains('/')) {
      final parts = s.split('/');
      if (parts.length >= 6) {
        final partNo = parts[3].trim().toUpperCase();
        final upi    = parts[2].trim().toLowerCase(); // legacy: index[2]
        if (partNo.isNotEmpty) {
          return ParsedBarcode(
            raw: s, partNo: partNo,
            upiSerial: upi, isHeroFormat: true,
          );
        }
      }
    }

    // Bare part number (e.g. typed manually or older label)
    if (RegExp(r'^[A-Z0-9\-]{6,20}$').hasMatch(s.toUpperCase())) {
      return ParsedBarcode(
        raw: s, partNo: s.toUpperCase(),
        upiSerial: '', isHeroFormat: false,
      );
    }

    return _empty(s);
  }

  static ParsedBarcode _empty(String raw) => ParsedBarcode(
    raw: raw, partNo: '', upiSerial: '', isHeroFormat: false,
  );
}
