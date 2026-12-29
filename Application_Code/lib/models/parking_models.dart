enum LocationSource {
  gpsLive,
  gpsCached,
  approxNetwork,
  manual,
}

class ResolvedLocation {
  final double latitude;
  final double longitude;
  final LocationSource source;
  final double? accuracyMeters;
  final String? areaLabel;
  final DateTime timestamp;

  const ResolvedLocation({
    required this.latitude,
    required this.longitude,
    required this.source,
    this.accuracyMeters,
    this.areaLabel,
    required this.timestamp,
  });

  bool get isApproximate => source == LocationSource.approxNetwork;
  bool get isLiveGps => source == LocationSource.gpsLive;
}

class ParkingSlot {
  final int slotIndex;
  final String status;
  final bool isOccupied;
  final double posX;
  final double posY;
  final double slotW;
  final double slotH;
  final double angleDeg;

  const ParkingSlot({
    required this.slotIndex,
    required this.status,
    required this.isOccupied,
    required this.posX,
    required this.posY,
    required this.slotW,
    required this.slotH,
    required this.angleDeg,
  });

  String get label => 'S${slotIndex + 1}';

  factory ParkingSlot.fromJson(Map<String, dynamic> j) => ParkingSlot(
        slotIndex: (j['slot_index'] as num).toInt(),
        status: (j['status'] as String?) ?? 'empty',
        isOccupied: (j['is_occupied'] as bool?) ?? false,
        posX: (j['pos_x'] as num).toDouble(),
        posY: (j['pos_y'] as num).toDouble(),
        slotW: (j['slot_w'] as num?)?.toDouble() ?? 0.12,
        slotH: (j['slot_h'] as num?)?.toDouble() ?? 0.22,
        angleDeg: (j['angle_deg'] as num?)?.toDouble() ?? 0.0,
      );
}

class ParkingLot {
  final String deviceId;
  final String location;
  final double latitude;
  final double longitude;
  final bool camOnline;
  final double boardAspect;
  final int activeSlots;
  final int occupiedCount;
  final int freeCount;
  final int lastScanId;
  final DateTime updatedAt;
  final int? straightLineM;
  final int? roadDistanceM;
  final int? etaSeconds;
  final List<ParkingSlot> slots;

  const ParkingLot({
    required this.deviceId,
    required this.location,
    required this.latitude,
    required this.longitude,
    required this.camOnline,
    required this.boardAspect,
    required this.activeSlots,
    required this.occupiedCount,
    required this.freeCount,
    required this.lastScanId,
    required this.updatedAt,
    required this.straightLineM,
    required this.roadDistanceM,
    required this.etaSeconds,
    required this.slots,
  });

  int? get bestDistanceM => roadDistanceM ?? straightLineM;

  List<ParkingSlot> get freeSlots =>
      slots.where((s) => !s.isOccupied).toList(growable: false);

  ParkingLot copyWithSnapshot(ParkingLot fresh) => ParkingLot(
        deviceId: fresh.deviceId,
        location: fresh.location,
        latitude: fresh.latitude,
        longitude: fresh.longitude,
        camOnline: fresh.camOnline,
        boardAspect: fresh.boardAspect,
        activeSlots: fresh.activeSlots,
        occupiedCount: fresh.occupiedCount,
        freeCount: fresh.freeCount,
        lastScanId: fresh.lastScanId,
        updatedAt: fresh.updatedAt,
        straightLineM: straightLineM,
        roadDistanceM: roadDistanceM,
        etaSeconds: etaSeconds,
        slots: fresh.slots,
      );

  factory ParkingLot.fromJson(Map<String, dynamic> j) {
    final rawAspect = (j['board_aspect'] as num?)?.toDouble() ?? 1.5;
    final rawSlots = (j['slots'] as List<dynamic>?) ?? const [];
    return ParkingLot(
      deviceId: j['device_id'] as String,
      location: j['location'] as String,
      latitude: (j['latitude'] as num?)?.toDouble() ?? 0.0,
      longitude: (j['longitude'] as num?)?.toDouble() ?? 0.0,
      camOnline: (j['cam_online'] as bool?) ?? true,
      boardAspect: rawAspect > 0 ? rawAspect : 1.5,
      activeSlots: (j['active_slots'] as num?)?.toInt() ?? rawSlots.length,
      occupiedCount: (j['occupied_count'] as num?)?.toInt() ?? 0,
      freeCount: (j['free_count'] as num?)?.toInt() ?? 0,
      lastScanId: (j['last_scan_id'] as num?)?.toInt() ?? 0,
      updatedAt:
          DateTime.tryParse(j['updated_at']?.toString() ?? '') ?? DateTime.now(),
      straightLineM: (j['straight_line_m'] as num?)?.toInt(),
      roadDistanceM: (j['road_distance_m'] as num?)?.toInt(),
      etaSeconds: (j['eta_seconds'] as num?)?.toInt(),
      slots: rawSlots
          .map((e) => ParkingSlot.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

class NearbySearchResponse {
  final double originLat;
  final double originLng;
  final int radiusM;
  final String distanceSource;
  final int count;
  final List<ParkingLot> lots;

  const NearbySearchResponse({
    required this.originLat,
    required this.originLng,
    required this.radiusM,
    required this.distanceSource,
    required this.count,
    required this.lots,
  });

  NearbySearchResponse copyWithLots(List<ParkingLot> updatedLots) =>
      NearbySearchResponse(
        originLat: originLat,
        originLng: originLng,
        radiusM: radiusM,
        distanceSource: distanceSource,
        count: updatedLots.length,
        lots: updatedLots,
      );

  factory NearbySearchResponse.fromJson(Map<String, dynamic> j) {
    final origin = (j['origin'] as Map<String, dynamic>?) ?? const {};
    final rawLots = (j['lots'] as List<dynamic>?) ?? const [];
    return NearbySearchResponse(
      originLat: (origin['lat'] as num?)?.toDouble() ?? 0.0,
      originLng: (origin['lng'] as num?)?.toDouble() ?? 0.0,
      radiusM: (j['radius_m'] as num?)?.toInt() ?? 3000,
      distanceSource: (j['distance_source'] as String?) ?? 'none',
      count: (j['count'] as num?)?.toInt() ?? rawLots.length,
      lots: rawLots
          .map((e) => ParkingLot.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}
