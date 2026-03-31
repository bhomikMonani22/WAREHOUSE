// lib/providers/providers.dart
// State management for both Stock Count and GRN

import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/models.dart';
import '../services/db_service.dart';
import '../services/barcode_parser.dart';

// ── Auth ─────────────────────────────────────────────────────
final authProvider = StreamProvider<AuthState>(
    (ref) => Supabase.instance.client.auth.onAuthStateChange);

// ════════════════════════════════════════════════════════════
// STOCK COUNT
// ════════════════════════════════════════════════════════════

final sessionsProvider =
    AsyncNotifierProvider<SessionsNotifier, List<StockSession>>(
  SessionsNotifier.new);

class SessionsNotifier extends AsyncNotifier<List<StockSession>> {
  @override
  Future<List<StockSession>> build() => DbService.fetchSessions();

  Future<void> refresh() async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(DbService.fetchSessions);
  }

  Future<StockSession?> create(String name) async {
    try {
      final s = await DbService.createSession(name);
      await refresh();
      return s;
    } catch (e) { debugPrint('[Session] $e'); return null; }
  }
}

final countsProvider = AsyncNotifierProvider.family
    .autoDispose<CountsNotifier, List<StockCount>, String>(
  CountsNotifier.new);

class CountsNotifier
    extends AutoDisposeFamilyAsyncNotifier<List<StockCount>, String> {
  bool _disposed = false;

  @override
  Future<List<StockCount>> build(String sessionId) async {
    _disposed = false;
    final counts = await DbService.fetchCounts(sessionId);
    final ch = DbService.subscribeToSession(sessionId, () async {
      if (_disposed) return;
      state = AsyncData(await DbService.fetchCounts(sessionId));
    });
    ref.onDispose(() { _disposed = true; ch.unsubscribe(); });
    return counts;
  }

  Future<void> refresh() async {
    state = AsyncData(await DbService.fetchCounts(arg));
  }

  Future<void> delete(String id) async {
    await DbService.deleteCount(id);
    await refresh();
  }
}

// Stock count scanner state machine
enum ScanStep { scanBox, confirmBin, enterQty, saved, error }

class ScannerState {
  final String         sessionId;
  final ScanStep       step;
  final ParsedBarcode? barcode;
  final String?        partName;
  final List<BinInfo>  bins;
  final BinInfo?       selectedBin;
  final int            qty;
  final bool           isProcessing;
  final String?        errorMessage;
  final StockCount?    lastSaved;

  const ScannerState({
    required this.sessionId,
    this.step         = ScanStep.scanBox,
    this.barcode,
    this.partName,
    this.bins         = const [],
    this.selectedBin,
    this.qty          = 0,
    this.isProcessing = false,
    this.errorMessage,
    this.lastSaved,
  });

  ScannerState copyWith({
    ScanStep? step, ParsedBarcode? barcode, String? partName,
    List<BinInfo>? bins, BinInfo? selectedBin, int? qty,
    bool? isProcessing, String? errorMessage, StockCount? lastSaved,
    bool clearError = false, bool clearLastSaved = false,
  }) => ScannerState(
    sessionId:    sessionId,
    step:         step         ?? this.step,
    barcode:      barcode      ?? this.barcode,
    partName:     partName     ?? this.partName,
    bins:         bins         ?? this.bins,
    selectedBin:  selectedBin  ?? this.selectedBin,
    qty:          qty          ?? this.qty,
    isProcessing: isProcessing ?? this.isProcessing,
    errorMessage: clearError   ? null : errorMessage ?? this.errorMessage,
    lastSaved:    clearLastSaved ? null : lastSaved  ?? this.lastSaved,
  );
}

final scannerProvider = StateNotifierProvider.autoDispose
    .family<ScannerNotifier, ScannerState, String>(
  (ref, id) => ScannerNotifier(id, ref));

class ScannerNotifier extends StateNotifier<ScannerState> {
  final Ref _ref;
  Timer? _timer;

  ScannerNotifier(String id, this._ref)
      : super(ScannerState(sessionId: id));

  Future<void> onBoxScan(String raw) async {
    if (state.isProcessing) return;
    state = state.copyWith(isProcessing: true, clearError: true);
    final bc = BarcodeParser.parse(raw);
    if (!bc.isValid) {
      state = state.copyWith(isProcessing: false,
          step: ScanStep.error,
          errorMessage: 'Cannot read part number.\nTry again.');
      return;
    }
    final results = await Future.wait([
      DbService.fetchPartName(bc.partNo),
      DbService.fetchBinsForPart(bc.partNo),
    ]);
    final bins = results[1] as List<BinInfo>;
    if (bins.isEmpty) {
      state = state.copyWith(isProcessing: false,
          step: ScanStep.error,
          errorMessage: '${bc.partNo}\nNo bin assigned. '
              'Contact supervisor.');
      return;
    }
    state = state.copyWith(
      isProcessing: false, step: ScanStep.confirmBin,
      barcode: bc, partName: results[0] as String? ?? bc.partNo,
      bins: bins, selectedBin: bins.first, qty: 0,
    );
  }

  void selectBin(BinInfo b) => state = state.copyWith(selectedBin: b);

  void confirmBin() => state = state.copyWith(step: ScanStep.enterQty);

  Future<void> onBinScan(String raw) async {
    if (state.step != ScanStep.confirmBin &&
        state.step != ScanStep.enterQty) { return; }
    final bin = await DbService.fetchBinByQr(raw);
    if (bin == null) {
      state = state.copyWith(
          errorMessage: 'Unknown QR — scan the shelf sticker.');
      return;
    }
    final expected = state.bins.any((b) => b.qrCode == bin.qrCode);
    state = state.copyWith(
      selectedBin: bin, step: ScanStep.enterQty, clearError: true,
      errorMessage: expected ? null
          : 'Note: ${bin.qrCode} is not a primary bin for this part.',
    );
  }

  void setQty(int qty) => state = state.copyWith(qty: qty);

  Future<void> save() async {
    final bin = state.selectedBin;
    final bc  = state.barcode;
    if (bin == null || bc == null || state.isProcessing) return;
    state = state.copyWith(isProcessing: true);
    try {
      final saved = await DbService.upsertCount(
        sessionId:   state.sessionId,
        binQrCode:   bin.qrCode,
        binLabel:    bin.displayLabel,
        partNo:      bc.partNo,
        partName:    state.partName ?? '',
        physicalQty: state.qty,
        upiSerial:   bc.upiSerial.isEmpty ? null : bc.upiSerial,
      );
      _ref.read(countsProvider(state.sessionId).notifier).refresh();
      _timer?.cancel();
      state = state.copyWith(isProcessing: false,
          step: ScanStep.saved, lastSaved: saved);
      _timer = Timer(const Duration(milliseconds: 1800),
          () { if (mounted) resetToScan(); });
    } catch (e) {
      state = state.copyWith(isProcessing: false,
          step: ScanStep.error, errorMessage: 'Save failed: $e');
    }
  }

  void resetToScan() {
    _timer?.cancel();
    state = ScannerState(sessionId: state.sessionId);
  }

  void clearError() =>
      state = state.copyWith(step: ScanStep.scanBox, clearError: true);

  @override
  void dispose() { _timer?.cancel(); super.dispose(); }
}

// ════════════════════════════════════════════════════════════
// GRN
// ════════════════════════════════════════════════════════════

final grnListProvider =
    AsyncNotifierProvider<GrnListNotifier, List<GrnHeader>>(
  GrnListNotifier.new);

class GrnListNotifier extends AsyncNotifier<List<GrnHeader>> {
  @override
  Future<List<GrnHeader>> build() => DbService.fetchGrns();

  Future<void> refresh() async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(DbService.fetchGrns);
  }

  Future<GrnHeader?> create({
    required String invoiceNumber,
    String? invoiceDate,
    String? notes,
  }) async {
    try {
      final g = await DbService.createGrn(
          invoiceNumber: invoiceNumber,
          invoiceDate: invoiceDate,
          notes: notes);
      await refresh();
      return g;
    } catch (e) { debugPrint('[GRN] $e'); return null; }
  }
}

// GRN detail — lines with realtime
class GrnDetailState {
  final GrnHeader?    header;
  final List<GrnLine> lines;
  final bool          isLoading;
  final String?       error;

  const GrnDetailState({
    this.header, this.lines = const [],
    this.isLoading = false, this.error,
  });

  int    get totalLines     => lines.length;
  int    get completedLines => lines.where((l) => l.isComplete).length;
  int    get shortLines     => lines.where((l) => l.isShort).length;
  int    get excessLines    => lines.where((l) => l.isExcess).length;
  int    get pendingLines   => lines.where((l) => l.isPending).length;
  double get progressPct    =>
      totalLines == 0 ? 0 : completedLines / totalLines;

  GrnDetailState copyWith({
    GrnHeader? header, List<GrnLine>? lines,
    bool? isLoading, String? error,
  }) => GrnDetailState(
    header:    header    ?? this.header,
    lines:     lines     ?? this.lines,
    isLoading: isLoading ?? this.isLoading,
    error:     error,
  );
}

final grnDetailProvider = StateNotifierProvider.family
    .autoDispose<GrnDetailNotifier, GrnDetailState, String>(
  (ref, id) => GrnDetailNotifier(id));

class GrnDetailNotifier
    extends StateNotifier<GrnDetailState> {
  final String grnId;
  RealtimeChannel? _ch;

  GrnDetailNotifier(this.grnId) : super(const GrnDetailState()) {
    _load();
  }

  Future<void> _load() async {
    state = state.copyWith(isLoading: true);
    try {
      final grns  = await DbService.fetchGrns();
      final hdr   = grns.firstWhere((g) => g.id == grnId);
      final lines = await DbService.fetchLines(grnId);
      state = state.copyWith(header: hdr, lines: lines, isLoading: false);
      _ch = DbService.subscribeToGrnLines(grnId, (lines) {
        if (mounted) state = state.copyWith(lines: lines);
      });
    } catch (e) {
      state = state.copyWith(isLoading: false, error: e.toString());
    }
  }

  Future<void> addLine({
    required String partNo, String? partName,
    required double invoicedQty,
  }) async {
    await DbService.addLine(grnId: grnId, partNo: partNo,
        partName: partName, invoicedQty: invoicedQty);
  }

  Future<void> addLines(List<Map<String, dynamic>> lines) async =>
      DbService.addLines(grnId, lines);

  Future<void> deleteLine(String lineId) async {
    await DbService.deleteLine(lineId);
    final lines = await DbService.fetchLines(grnId);
    state = state.copyWith(lines: lines);
  }

  Future<void> closeGrn() async {
    await DbService.closeGrn(grnId);
    await _load();
  }

  Future<void> refresh() => _load();

  @override
  void dispose() { _ch?.unsubscribe(); super.dispose(); }
}

// GRN picker state machine
enum GrnStep { scanPart, confirmBin, scanShelf, confirmed, error }

class GrnPickerState {
  final String         grnId;
  final GrnStep        step;
  final ParsedBarcode? barcode;
  final GrnLine?       matchedLine;
  final List<BinInfo>  bins;
  final BinInfo?       selectedBin;
  final double         qty;
  final bool           isProcessing;
  final String?        errorMessage;
  final String?        successMessage;

  const GrnPickerState({
    required this.grnId,
    this.step          = GrnStep.scanPart,
    this.barcode,
    this.matchedLine,
    this.bins          = const [],
    this.selectedBin,
    this.qty           = 1,
    this.isProcessing  = false,
    this.errorMessage,
    this.successMessage,
  });

  GrnPickerState copyWith({
    GrnStep? step, ParsedBarcode? barcode, GrnLine? matchedLine,
    List<BinInfo>? bins, BinInfo? selectedBin, double? qty,
    bool? isProcessing, String? errorMessage, String? successMessage,
    bool clearError = false, bool clearSuccess = false,
  }) => GrnPickerState(
    grnId:          grnId,
    step:           step          ?? this.step,
    barcode:        barcode       ?? this.barcode,
    matchedLine:    matchedLine   ?? this.matchedLine,
    bins:           bins          ?? this.bins,
    selectedBin:    selectedBin   ?? this.selectedBin,
    qty:            qty           ?? this.qty,
    isProcessing:   isProcessing  ?? this.isProcessing,
    errorMessage:   clearError    ? null : errorMessage  ?? this.errorMessage,
    successMessage: clearSuccess  ? null : successMessage ?? this.successMessage,
  );
}

final grnPickerProvider = StateNotifierProvider.autoDispose
    .family<GrnPickerNotifier, GrnPickerState, String>(
  (ref, id) => GrnPickerNotifier(id, ref));

class GrnPickerNotifier extends StateNotifier<GrnPickerState> {
  final Ref _ref;
  Timer? _timer;

  GrnPickerNotifier(String id, this._ref)
      : super(GrnPickerState(grnId: id));

  Future<void> onPartScan(String raw) async {
    if (state.isProcessing) return;
    state = state.copyWith(isProcessing: true, clearError: true);

    final bc = BarcodeParser.parse(raw);
    if (!bc.isValid) {
      state = state.copyWith(isProcessing: false,
          step: GrnStep.error,
          errorMessage: 'Cannot read part number from barcode.');
      return;
    }

    // Find matching GRN line
    final detail = _ref.read(grnDetailProvider(state.grnId));
    GrnLine? line;
    try {
      line = detail.lines.firstWhere((l) => l.partNo == bc.partNo);
    } catch (_) {
      state = state.copyWith(isProcessing: false,
          step: GrnStep.error,
          errorMessage: '${bc.partNo} is not on this invoice.\n'
              'Check you are working on the right delivery.');
      return;
    }

    final bins = await DbService.fetchBinsForPart(bc.partNo);
    if (bins.isEmpty) {
      state = state.copyWith(isProcessing: false,
          step: GrnStep.error,
          errorMessage: 'No bin assigned for ${bc.partNo}.');
      return;
    }

    // Pre-fill qty: remaining qty or 1
    final rem = line.remainingQty;

    state = state.copyWith(
      isProcessing: false, step: GrnStep.confirmBin,
      barcode: bc, matchedLine: line,
      bins: bins, selectedBin: bins.first,
      qty: rem > 0 ? rem : 1,
    );
  }

  void selectBin(BinInfo b) => state = state.copyWith(selectedBin: b);
  void setQty(double qty)   => state = state.copyWith(qty: qty);
  void proceedToShelf()     => state = state.copyWith(step: GrnStep.scanShelf);

  Future<void> onShelfScan(String raw) async {
    if (state.step != GrnStep.scanShelf) return;
    final bin = await DbService.fetchBinByQr(raw);
    if (bin == null) {
      state = state.copyWith(
          errorMessage: 'Unknown bin QR. Scan the shelf sticker.');
      return;
    }
    if (state.selectedBin?.qrCode != bin.qrCode) {
      final ok = state.bins.any((b) => b.qrCode == bin.qrCode);
      if (!ok) {
        state = state.copyWith(
            errorMessage: 'Wrong bin! Expected '
                '${state.selectedBin?.qrCode}. Got ${bin.qrCode}.');
        return;
      }
      state = state.copyWith(selectedBin: bin);
    }
    await _recordPlacement(bypassed: false);
  }

  Future<void> bypassShelfScan(String reason) async =>
      _recordPlacement(bypassed: true, bypassReason: reason);

  Future<void> _recordPlacement({
    required bool bypassed, String? bypassReason,
  }) async {
    final line = state.matchedLine!;
    final bin  = state.selectedBin!;
    final bc   = state.barcode!;
    state = state.copyWith(isProcessing: true);
    try {
      await DbService.recordMovement(
        grnId:        state.grnId,
        grnLineId:    line.id,
        partNo:       line.partNo,
        qtyPlaced:    state.qty,
        binQrCode:    bin.qrCode,
        binLabel:     bin.displayLabel,
        upiSerial:    bc.upiSerial.isEmpty ? null : bc.upiSerial,
        wasBypassed:  bypassed,
        bypassReason: bypassReason,
      );
      _ref.read(grnDetailProvider(state.grnId).notifier).refresh();
      final qStr = state.qty == state.qty.roundToDouble()
          ? state.qty.toInt().toString()
          : state.qty.toStringAsFixed(1);
      _timer?.cancel();
      state = state.copyWith(
        isProcessing: false, step: GrnStep.confirmed,
        successMessage: '+$qStr pcs → ${bin.qrCode}',
      );
      _timer = Timer(const Duration(milliseconds: 1600),
          () { if (mounted) resetToScan(); });
    } catch (e) {
      state = state.copyWith(isProcessing: false,
          errorMessage: 'Save failed: $e');
    }
  }

  void resetToScan() {
    _timer?.cancel();
    state = GrnPickerState(grnId: state.grnId);
  }

  void clearError() =>
      state = state.copyWith(step: GrnStep.scanPart, clearError: true);

  @override
  void dispose() { _timer?.cancel(); super.dispose(); }
}
