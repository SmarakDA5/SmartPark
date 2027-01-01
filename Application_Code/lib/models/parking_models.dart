import 'dart:math' as math;

enum LocationSource {
  gpsLive,
  gpsCached,
  approxNetwork,
  manual,
}

enum LotFilterMode {
  closest,
  mostFree,
  limitless,
}

enum DistanceUnit {
  km,
  mi,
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

  String get label => 'S$slotIndex';

  ParkingSlot copyWithOccupancy(bool occupied) => ParkingSlot(
        slotIndex: slotIndex,
        status: occupied ? 'parked' : 'empty',
        isOccupied: occupied,
        posX: posX,
        posY: posY,
        slotW: slotW,
        slotH: slotH,
        angleDeg: angleDeg,
      );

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

  int distanceFromMeters(double? userLat, double? userLng) {
    if (roadDistanceM != null) return roadDistanceM!;
    if (userLat != null && userLng != null) {
      return haversineMeters(userLat, userLng, latitude, longitude).round();
    }
    return straightLineM ?? 0;
  }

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

  ParkingLot copyWithSlots(List<ParkingSlot> updatedSlots, {DateTime? now}) {
    final occ = updatedSlots.where((s) => s.isOccupied).length;
    final free = updatedSlots.length - occ;
    return ParkingLot(
      deviceId: deviceId,
      location: location,
      latitude: latitude,
      longitude: longitude,
      camOnline: camOnline,
      boardAspect: boardAspect,
      activeSlots: updatedSlots.length,
      occupiedCount: occ,
      freeCount: free,
      lastScanId: lastScanId + 1,
      updatedAt: now ?? DateTime.now(),
      straightLineM: straightLineM,
      roadDistanceM: roadDistanceM,
      etaSeconds: etaSeconds,
      slots: updatedSlots,
    );
  }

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

double haversineMeters(double lat1, double lng1, double lat2, double lng2) {
  const earthRadiusM = 6371000.0;
  final dLat = (lat2 - lat1) * math.pi / 180.0;
  final dLng = (lng2 - lng1) * math.pi / 180.0;
  final rLat1 = lat1 * math.pi / 180.0;
  final rLat2 = lat2 * math.pi / 180.0;
  final sinLat = math.sin(dLat / 2.0);
  final sinLng = math.sin(dLng / 2.0);
  final a = (sinLat * sinLat + math.cos(rLat1) * math.cos(rLat2) * sinLng * sinLng)
      .clamp(0.0, 1.0);
  return 2.0 * earthRadiusM * math.asin(math.sqrt(a));
}

String formatDistance(int? meters, DistanceUnit unit) {
  if (meters == null) return 'Distance unavailable';
  if (unit == DistanceUnit.mi) {
    final miles = meters / 1609.344;
    return '${miles.toStringAsFixed(miles < 10 ? 1 : 0)} mi';
  }
  final km = meters / 1000.0;
  return '${km.toStringAsFixed(km < 10 ? 1 : 0)} km';
}

List<ParkingLot> filterAndSortLots({
  required List<ParkingLot> lots,
  required LotFilterMode mode,
  required double maxRadiusKm,
  required double? userLat,
  required double? userLng,
}) {
  final hasCoords = userLat != null && userLng != null;
  final maxMeters = maxRadiusKm * 1000.0;

  double distOf(ParkingLot lot) {
    if (lot.roadDistanceM != null) return lot.roadDistanceM!.toDouble();
    if (hasCoords) {
      return haversineMeters(userLat, userLng, lot.latitude, lot.longitude);
    }
    return lot.straightLineM?.toDouble() ?? double.infinity;
  }

  final filtered = (mode == LotFilterMode.limitless || !hasCoords)
      ? List<ParkingLot>.from(lots)
      : lots.where((lot) => distOf(lot) <= maxMeters).toList();

  switch (mode) {
    case LotFilterMode.closest:
      filtered.sort((a, b) {
        final cmp = distOf(a).compareTo(distOf(b));
        return cmp != 0 ? cmp : a.deviceId.compareTo(b.deviceId);
      });
      break;
    case LotFilterMode.mostFree:
      filtered.sort((a, b) {
        final cmp = b.freeCount.compareTo(a.freeCount);
        return cmp != 0 ? cmp : distOf(a).compareTo(distOf(b));
      });
      break;
    case LotFilterMode.limitless:
      if (hasCoords) {
        filtered.sort((a, b) => distOf(a).compareTo(distOf(b)));
      } else {
        filtered.sort((a, b) => a.location.compareTo(b.location));
      }
      break;
  }
  return filtered;
}
