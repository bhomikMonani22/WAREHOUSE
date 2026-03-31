// lib/models/models.dart

// ─────────────────────────────────────────────────────────────
// SHARED
// ─────────────────────────────────────────────────────────────
class BinInfo {
  final String       id;
  final String       qrCode;
  final String       label;
  final String?      rack;
  final String?      shelf;
  final String?      bin;
  final String?      primaryPartNo;
  final String?      primaryPartName;
  final List<String> assignedPartNos;

  const BinInfo({
    required this.id,
    required this.qrCode,
    required this.label,
    this.rack,
    this.shelf,
    this.bin,
    this.primaryPartNo,
    this.primaryPartName,
    this.assignedPartNos = const [],
  });

  String get displayLabel => label.isNotEmpty ? label : qrCode;

  factory BinInfo.fromMap(Map<String, dynamic> m) => BinInfo(
    id:              m['id']                as String,
    qrCode:          m['qr_code']           as String,
    label:           m['label']             as String? ?? m['qr_code'] as String,
    rack:            m['rack']              as String?,
    shelf:           m['shelf']?.toString(),
    bin:             m['bin']               as String?,
    primaryPartNo:   m['primary_part_no']   as String?,
    primaryPartName: m['primary_part_name'] as String?,
    assignedPartNos: (m['assigned_part_nos'] as List?)?.cast<String>() ?? [],
  );
}

// ─────────────────────────────────────────────────────────────
// STOCK COUNT
// ─────────────────────────────────────────────────────────────
class StockSession {
  final String  id;
  final String  name;
  final String  status;
  final int     binsCounted;
  final int     totalQty;
  final String  createdAt;
  final String? lastScanAt;

  const StockSession({
    required this.id,
    required this.name,
    required this.status,
    required this.binsCounted,
    required this.totalQty,
    required this.createdAt,
    this.lastScanAt,
  });

  bool get isOpen   => status == 'OPEN';
  bool get isClosed => status == 'CLOSED';

  factory StockSession.fromMap(Map<String, dynamic> m) => StockSession(
    id:          m['id']           as String,
    name:        m['name']         as String,
    status:      m['status']       as String,
    binsCounted: (m['bins_counted'] as num?)?.toInt() ?? 0,
    totalQty:    (m['total_qty']    as num?)?.toInt() ?? 0,
    createdAt:   m['created_at']   as String,
    lastScanAt:  m['last_scan_at'] as String?,
  );
}

class StockCount {
  final String  id;
  final String  sessionId;
  final String  binQrCode;
  final String  binLabel;
  final String  partNo;
  final String  partName;
  final int     physicalQty;
  final String  scannedAt;
  final String? notes;

  const StockCount({
    required this.id,
    required this.sessionId,
    required this.binQrCode,
    required this.binLabel,
    required this.partNo,
    required this.partName,
    required this.physicalQty,
    required this.scannedAt,
    this.notes,
  });

  factory StockCount.fromMap(Map<String, dynamic> m) => StockCount(
    id:          m['id']            as String,
    sessionId:   m['session_id']    as String,
    binQrCode:   m['bin_qr_code']   as String,
    binLabel:    m['bin_label']     as String? ?? m['bin_qr_code'] as String,
    partNo:      m['part_no']       as String,
    partName:    m['part_name']     as String? ?? '',
    physicalQty: (m['physical_qty'] as num).toInt(),
    scannedAt:   m['scanned_at']    as String,
    notes:       m['notes']         as String?,
  );
}

// ─────────────────────────────────────────────────────────────
// GRN
// ─────────────────────────────────────────────────────────────
class GrnHeader {
  final String  id;
  final String  grnNumber;
  final String  invoiceNumber;
  final String? invoiceDate;
  final String  status;   // OPEN / CLOSED / CANCELLED
  final String  createdAt;
  final String? notes;

  const GrnHeader({
    required this.id,
    required this.grnNumber,
    required this.invoiceNumber,
    this.invoiceDate,
    required this.status,
    required this.createdAt,
    this.notes,
  });

  bool get isOpen => status == 'OPEN';

  factory GrnHeader.fromMap(Map<String, dynamic> m) => GrnHeader(
    id:            m['id']             as String,
    grnNumber:     m['grn_number']     as String,
    invoiceNumber: m['invoice_number'] as String,
    invoiceDate:   m['invoice_date']   as String?,
    status:        m['status']         as String,
    createdAt:     m['created_at']     as String,
    notes:         m['notes']          as String?,
  );
}

class GrnLine {
  final String  id;
  final String  grnId;
  final String  partNo;
  final String? partName;
  final double  invoicedQty;
  final double  receivedQty;
  final String  status;   // PENDING / COMPLETE / SHORT / EXCESS

  const GrnLine({
    required this.id,
    required this.grnId,
    required this.partNo,
    this.partName,
    required this.invoicedQty,
    required this.receivedQty,
    required this.status,
  });

  double get remainingQty => (invoicedQty - receivedQty).clamp(0, double.infinity);
  double get diffQty      => receivedQty - invoicedQty;
  bool   get isComplete   => status == 'COMPLETE';
  bool   get isPending    => status == 'PENDING';
  bool   get isShort      => status == 'SHORT';
  bool   get isExcess     => status == 'EXCESS';
  double get progressPct  =>
      invoicedQty == 0 ? 0 : (receivedQty / invoicedQty).clamp(0.0, 1.0);

  factory GrnLine.fromMap(Map<String, dynamic> m) => GrnLine(
    id:           m['id']            as String,
    grnId:        m['grn_id']        as String,
    partNo:       m['part_no']       as String,
    partName:     m['part_name']     as String?,
    invoicedQty:  (m['invoiced_qty'] as num).toDouble(),
    receivedQty:  (m['received_qty'] as num).toDouble(),
    status:       m['status']        as String,
  );
}

class GrnMovement {
  final String  id;
  final String  grnId;
  final String  grnLineId;
  final String  partNo;
  final String? binQrCode;
  final String? binLabel;
  final double  qtyPlaced;
  final bool    wasBypassed;
  final String? bypassReason;
  final String  createdAt;

  const GrnMovement({
    required this.id,
    required this.grnId,
    required this.grnLineId,
    required this.partNo,
    this.binQrCode,
    this.binLabel,
    required this.qtyPlaced,
    this.wasBypassed = false,
    this.bypassReason,
    required this.createdAt,
  });

  factory GrnMovement.fromMap(Map<String, dynamic> m) => GrnMovement(
    id:           m['id']            as String,
    grnId:        m['grn_id']        as String,
    grnLineId:    m['grn_line_id']   as String,
    partNo:       m['part_no']       as String,
    binQrCode:    m['bin_qr_code']   as String?,
    binLabel:     m['bin_label']     as String?,
    qtyPlaced:    (m['qty_placed']   as num).toDouble(),
    wasBypassed:  m['was_bypassed']  as bool? ?? false,
    bypassReason: m['bypass_reason'] as String?,
    createdAt:    m['created_at']    as String,
  );
}

// ─────────────────────────────────────────────────────────────
// PICK LISTS
// ─────────────────────────────────────────────────────────────
class PickList {
  final String id, pickListNo, status;
  final String? orderNo, partyName, partyCode;
  final String createdAt;
  const PickList({required this.id, required this.pickListNo,
    required this.status, this.orderNo, this.partyName,
    this.partyCode, required this.createdAt});
  bool get isOpen       => status == 'OPEN';
  bool get isInProgress => status == 'IN_PROGRESS';
  bool get isDone       => status == 'DONE';
  factory PickList.fromMap(Map<String, dynamic> m) => PickList(
    id: m['id'] as String, pickListNo: m['pick_list_no'] as String,
    status: m['status'] as String, orderNo: m['order_no'] as String?,
    partyName: m['party_name'] as String?, partyCode: m['party_code'] as String?,
    createdAt: m['created_at'] as String,
  );
}

class PickListLine {
  final String id, pickListId, partNo, status;
  final String? partName, binLocation;
  final double orderQty, pickedQty;
  const PickListLine({required this.id, required this.pickListId,
    required this.partNo, required this.status,
    this.partName, this.binLocation,
    required this.orderQty, required this.pickedQty});
  double get progress   => orderQty == 0 ? 0 : (pickedQty / orderQty).clamp(0, 1);
  bool   get isComplete => status == 'COMPLETE';
  bool   get isExcess   => status == 'EXCESS';
  bool   get isPending  => status == 'PENDING';
  factory PickListLine.fromMap(Map<String, dynamic> m) => PickListLine(
    id: m['id'] as String, pickListId: m['pick_list_id'] as String,
    partNo: m['part_no'] as String, status: m['status'] as String,
    partName: m['part_name'] as String?, binLocation: m['bin_location'] as String?,
    orderQty: (m['order_qty'] as num).toDouble(),
    pickedQty: (m['picked_qty'] as num).toDouble(),
  );
}

// ─────────────────────────────────────────────────────────────
// AUDIT
// ─────────────────────────────────────────────────────────────
class AuditSession {
  final String id, name, status, createdAt;
  final int partsCounted, totalPieces;
  const AuditSession({required this.id, required this.name,
    required this.status, required this.createdAt,
    required this.partsCounted, required this.totalPieces});
  bool get isOpen => status == 'OPEN';
  factory AuditSession.fromMap(Map<String, dynamic> m) => AuditSession(
    id: m['id'] as String, name: m['name'] as String,
    status: m['status'] as String, createdAt: m['created_at'] as String,
    partsCounted: (m['parts_counted'] as num?)?.toInt() ?? 0,
    totalPieces:  (m['total_pieces']  as num?)?.toInt() ?? 0,
  );
}

class AuditCount {
  final String id, sessionId, partNo, scannedAt;
  final String? partName, uniqueSerial, deviceLabel;
  const AuditCount({required this.id, required this.sessionId,
    required this.partNo, required this.scannedAt,
    this.partName, this.uniqueSerial, this.deviceLabel});
  factory AuditCount.fromMap(Map<String, dynamic> m) => AuditCount(
    id: m['id'] as String, sessionId: m['session_id'] as String,
    partNo: m['part_no'] as String, scannedAt: m['scanned_at'] as String,
    partName: m['part_name'] as String?, uniqueSerial: m['unique_serial'] as String?,
    deviceLabel: m['device_label'] as String?,
  );
}

// ─────────────────────────────────────────────────────────────
// DEVICE SESSIONS
// ─────────────────────────────────────────────────────────────
class DeviceSession {
  final String userId, deviceLabel;
  final String? currentMode, currentTask;
  final String lastSeenAt;
  final int scansToday;
  const DeviceSession({required this.userId, required this.deviceLabel,
    this.currentMode, this.currentTask,
    required this.lastSeenAt, required this.scansToday});
  bool get isActive {
    final diff = DateTime.now().difference(DateTime.parse(lastSeenAt));
    return diff.inMinutes < 5;
  }
  bool get isIdle {
    final diff = DateTime.now().difference(DateTime.parse(lastSeenAt));
    return diff.inMinutes >= 5 && diff.inMinutes < 30;
  }
  factory DeviceSession.fromMap(Map<String, dynamic> m) => DeviceSession(
    userId: m['user_id'] as String, deviceLabel: m['device_label'] as String,
    currentMode: m['current_mode'] as String?, currentTask: m['current_task'] as String?,
    lastSeenAt: m['last_seen_at'] as String,
    scansToday: (m['scans_today'] as num?)?.toInt() ?? 0,
  );
}
