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
  final int moq;             // minimum order qty — extracted via regex

  const ParsedPartBarcode({
    required this.raw,
    required this.partNo,
    required this.uniqueSerial,
    required this.mrp,
    required this.isHero,
    this.moq = 1,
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
  // moq extracted via regex: /0*N/\d{7,} — more reliable than index
  static ParsedPartBarcode? parsePartQr(String raw) {
    if (!raw.startsWith('D/') && !raw.startsWith('d/')) return null;
    final s = raw.trim();
    final parts = s.split('/');
    if (parts.length < 6) return null;
    final partNo = parts[3].trim().toUpperCase();
    final serial = parts[1].trim();
    final mrpStr = parts[5].trim();
    if (partNo.isEmpty || serial.isEmpty) return null;

    // Extract MOQ via regex — more reliable than positional index
    int moq = 1;
    final moqMatch = RegExp(r'/0*(\d+)/\d{7,}').firstMatch(s);
    if (moqMatch != null) {
      moq = int.tryParse(moqMatch.group(1)!) ?? 1;
      if (moq <= 0) moq = 1;
    }

    return ParsedPartBarcode(
      raw: s,
      partNo: partNo,
      uniqueSerial: serial,
      mrp: double.tryParse(mrpStr) ?? 0,
      isHero: true,
      moq: moq,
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
