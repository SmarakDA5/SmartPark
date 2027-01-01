import 'dart:math' as math;
import '../models/parking_models.dart';

class DemoData {
  static List<ParkingLot> buildLots({
    required double lat,
    required double lng,
  }) {
    final now = DateTime.now();
    return [
      ParkingLot(
        deviceId: 'Lot 1',
        location: 'Central Plaza',
        latitude: lat + 0.0028,
        longitude: lng + 0.0018,
        camOnline: true,
        boardAspect: 0.78,
        activeSlots: 8,
        occupiedCount: 3,
        freeCount: 5,
        lastScanId: 42,
        updatedAt: now,
        straightLineM: 360,
        roadDistanceM: 420,
        etaSeconds: 95,
        slots: buildMockupLayout(occupiedIndices: {0, 2, 5}),
      ),
      ParkingLot(
        deviceId: 'Lot 2',
        location: 'North Gate Annex',
        latitude: lat + 0.0110,
        longitude: lng - 0.0065,
        camOnline: true,
        boardAspect: 0.78,
        activeSlots: 8,
        occupiedCount: 1,
        freeCount: 7,
        lastScanId: 88,
        updatedAt: now,
        straightLineM: 1390,
        roadDistanceM: 1750,
        etaSeconds: 260,
        slots: buildMockupLayout(occupiedIndices: {4}),
      ),
      ParkingLot(
        deviceId: 'Lot 3',
        location: 'West Station Deck',
        latitude: lat - 0.0290,
        longitude: lng + 0.0210,
        camOnline: true,
        boardAspect: 0.78,
        activeSlots: 8,
        occupiedCount: 5,
        freeCount: 3,
        lastScanId: 114,
        updatedAt: now,
        straightLineM: 3890,
        roadDistanceM: 4600,
        etaSeconds: 590,
        slots: buildMockupLayout(occupiedIndices: {0, 1, 3, 6, 7}),
      ),
    ];
  }

  // Matches the crisp 8-bay vertical-top + horizontal-bottom mockup layout
  static List<ParkingSlot> buildMockupLayout({
    required Set<int> occupiedIndices,
  }) {
    final specs = <List<double>>[
      // Top row: 4 vertical bays
      [0.17, 0.24, 0.16, 0.30, 0.0],
      [0.39, 0.24, 0.16, 0.30, 0.0],
      [0.61, 0.24, 0.16, 0.30, 0.0],
      [0.83, 0.24, 0.16, 0.30, 0.0],
      // Bottom section: 4 horizontal bays (2x2)
      [0.30, 0.63, 0.34, 0.16, 0.0],
      [0.70, 0.63, 0.34, 0.16, 0.0],
      [0.30, 0.82, 0.34, 0.16, 0.0],
      [0.70, 0.82, 0.34, 0.16, 0.0],
    ];
    return [
      for (int i = 0; i < specs.length; i++)
        ParkingSlot(
          slotIndex: i,
          status: occupiedIndices.contains(i) ? 'parked' : 'empty',
          isOccupied: occupiedIndices.contains(i),
          posX: specs[i][0],
          posY: specs[i][1],
          slotW: specs[i][2],
          slotH: specs[i][3],
          angleDeg: specs[i][4],
        ),
    ];
  }

  static List<ParkingLot> flipRandomBays(
    List<ParkingLot> lots,
    math.Random rng,
  ) {
    if (lots.isEmpty) return lots;
    final next = List<ParkingLot>.from(lots);
    final lotIdx = rng.nextInt(next.length);
    final lot = next[lotIdx];
    if (lot.slots.isEmpty) return lots;
    final slotIdx = rng.nextInt(lot.slots.length);
    final slots = List<ParkingSlot>.from(lot.slots);
    slots[slotIdx] = slots[slotIdx].copyWithOccupancy(!slots[slotIdx].isOccupied);
    next[lotIdx] = lot.copyWithSlots(slots);
    return next;
  }
}
