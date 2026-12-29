import 'package:flutter_test/flutter_test.dart';
import 'package:smart_park/models/parking_models.dart';

void main() {
  test('Parses bundled nearby lot response with slot geometry', () {
    final res = NearbySearchResponse.fromJson({
      'origin': {'lat': 22.4391, 'lng': 88.4012},
      'radius_m': 3000,
      'distance_source': 'openrouteservice',
      'count': 1,
      'lots': [
        {
          'device_id': 'LOT-A-01',
          'location': 'Zone A - Ground Floor',
          'latitude': 22.4445,
          'longitude': 88.4089,
          'cam_online': true,
          'board_aspect': 1.5,
          'active_slots': 8,
          'occupied_count': 1,
          'free_count': 7,
          'last_scan_id': 12,
          'updated_at': '2026-12-29T15:10:00Z',
          'straight_line_m': 992,
          'road_distance_m': 1340,
          'eta_seconds': 240,
          'slots': [
            {
              'slot_index': 0,
              'status': 'parked',
              'is_occupied': true,
              'pos_x': 0.2,
              'pos_y': 0.3,
              'slot_w': 0.12,
              'slot_h': 0.22,
              'angle_deg': 0.0,
            },
          ],
        },
      ],
    });

    expect(res.count, 1);
    expect(res.lots.first.deviceId, 'LOT-A-01');
    expect(res.lots.first.roadDistanceM, 1340);
    expect(res.lots.first.slots.first.label, 'S1');
    expect(res.lots.first.slots.first.isOccupied, true);
  });
}
