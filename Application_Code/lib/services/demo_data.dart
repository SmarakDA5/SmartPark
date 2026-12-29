import '../models/parking_models.dart';

// Generates realistic mock lots around the active coordinate when Demo Preview is toggled in Settings.
class DemoData {
  static NearbySearchResponse buildNearby({
    required double lat,
    required double lng,
    required int radiusM,
  }) {
    final now = DateTime.now();

    final allLots = <ParkingLot>[
      ParkingLot(
        deviceId: 'LOT-A-01',
        location: 'Central Plaza — Ground Bay',
        latitude: lat + 0.0012,
        longitude: lng + 0.0008,
        camOnline: true,
        boardAspect: 1.5,
        activeSlots: 8,
        occupiedCount: 3,
        freeCount: 5,
        lastScanId: 42,
        updatedAt: now.subtract(const Duration(seconds: 18)),
        straightLineM: 155,
        roadDistanceM: 190,
        etaSeconds: 55,
        slots: _buildTwoRowGrid(occupiedIndices: {0, 2, 5}),
      ),
      ParkingLot(
        deviceId: 'LOT-B-02',
        location: 'Metro Gate 2 — North Lot',
        latitude: lat + 0.0085,
        longitude: lng - 0.0042,
        camOnline: true,
        boardAspect: 1.5,
        activeSlots: 8,
        occupiedCount: 6,
        freeCount: 2,
        lastScanId: 118,
        updatedAt: now.subtract(const Duration(minutes: 2)),
        straightLineM: 1040,
        roadDistanceM: 1380,
        etaSeconds: 240,
        slots: _buildAngledGrid(occupiedIndices: {0, 1, 3, 4, 6, 7}),
      ),
      ParkingLot(
        deviceId: 'LOT-C-03',
        location: 'Tech Park Annex — Block C',
        latitude: lat - 0.0220,
        longitude: lng + 0.0155,
        camOnline: true,
        boardAspect: 1.5,
        activeSlots: 8,
        occupiedCount: 1,
        freeCount: 7,
        lastScanId: 79,
        updatedAt: now.subtract(const Duration(minutes: 5)),
        straightLineM: 2910,
        roadDistanceM: 3420,
        etaSeconds: 510,
        slots: _buildTwoRowGrid(occupiedIndices: {4}),
      ),
    ];

    final filtered = allLots
        .where((l) => (l.roadDistanceM ?? l.straightLineM ?? 0) <= radiusM)
        .toList();

    return NearbySearchResponse(
      originLat: lat,
      originLng: lng,
      radiusM: radiusM,
      distanceSource: 'openrouteservice',
      count: filtered.length,
      lots: filtered,
    );
  }

  static List<ParkingSlot> _buildTwoRowGrid({
    required Set<int> occupiedIndices,
  }) {
    const xs = [0.20, 0.40, 0.60, 0.80];
    const ys = [0.27, 0.73];
    final slots = <ParkingSlot>[];
    int idx = 0;
    for (final y in ys) {
      for (final x in xs) {
        final occ = occupiedIndices.contains(idx);
        slots.add(
          ParkingSlot(
            slotIndex: idx,
            status: occ ? 'parked' : 'empty',
            isOccupied: occ,
            posX: x,
            posY: y,
            slotW: 0.13,
            slotH: 0.24,
            angleDeg: 0.0,
          ),
        );
        idx++;
      }
    }
    return slots;
  }

  static List<ParkingSlot> _buildAngledGrid({
    required Set<int> occupiedIndices,
  }) {
    const xs = [0.20, 0.40, 0.60, 0.80];
    const ys = [0.28, 0.72];
    final slots = <ParkingSlot>[];
    int idx = 0;
    for (final y in ys) {
      for (final x in xs) {
        final occ = occupiedIndices.contains(idx);
        slots.add(
          ParkingSlot(
            slotIndex: idx,
            status: occ ? 'parked' : 'empty',
            isOccupied: occ,
            posX: x,
            posY: y,
            slotW: 0.12,
            slotH: 0.23,
            angleDeg: -22.0,
          ),
        );
        idx++;
      }
    }
    return slots;
  }
}
