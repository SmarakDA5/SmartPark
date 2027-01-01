import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_park/models/parking_models.dart';
import 'package:smart_park/services/demo_data.dart';
import 'package:smart_park/services/location_service.dart';
import 'package:smart_park/theme/app_theme.dart';
import 'package:smart_park/widgets/parking_lot_canvas.dart';

void main() {
  test('Light palette tokens match mockup exactly', () {
    expect(SmartParkPalette.light.canvas, const Color(0xFFE5F2E5));
    expect(SmartParkPalette.light.tray, const Color(0xFFF0F6F0));
    expect(SmartParkPalette.light.card, const Color(0xFFFFFFFF));
    expect(SmartParkPalette.light.free, const Color(0xFFC1FF72));
    expect(SmartParkPalette.light.occupied, const Color(0xFFFF5757));
  });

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
    expect(res.lots.first.slots.first.label, 'S0');
    expect(res.lots.first.slots.first.isOccupied, true);
  });

  test('Closest, Most Free, and Limitless produce distinct ordering/filtering', () {
    final lots = DemoData.buildLots(lat: 22.4391, lng: 88.4012);

    final closest = filterAndSortLots(
      lots: lots,
      mode: LotFilterMode.closest,
      maxRadiusKm: 2.0,
      userLat: 22.4391,
      userLng: 88.4012,
    );
    expect(closest.map((l) => l.deviceId).toList(), ['Lot 1', 'Lot 2']);

    final mostFree = filterAndSortLots(
      lots: lots,
      mode: LotFilterMode.mostFree,
      maxRadiusKm: 2.0,
      userLat: 22.4391,
      userLng: 88.4012,
    );
    expect(mostFree.map((l) => l.deviceId).toList(), ['Lot 2', 'Lot 1']);

    final limitless = filterAndSortLots(
      lots: lots,
      mode: LotFilterMode.limitless,
      maxRadiusKm: 2.0,
      userLat: 22.4391,
      userLng: 88.4012,
    );
    expect(limitless.map((l) => l.deviceId).toList(), ['Lot 1', 'Lot 2', 'Lot 3']);
  });

  test('Demo bay flipper toggles occupancy cleanly', () {
    final lots = DemoData.buildLots(lat: 22.4391, lng: 88.4012);
    final flipped = DemoData.flipRandomBays(lots, math.Random(42));
    final totalBefore = lots.fold<int>(0, (s, l) => s + l.occupiedCount);
    final totalAfter = flipped.fold<int>(0, (s, l) => s + l.occupiedCount);
    expect((totalAfter - totalBefore).abs(), 1);
  });

  test('Parses approximate IP geolocation payloads', () {
    final ipWho = LocationService.parseApproxPayload({
      'success': true,
      'latitude': 22.5726,
      'longitude': 88.3639,
      'city': 'Kolkata',
      'region': 'West Bengal',
    });
    expect(ipWho, isNotNull);
    expect(ipWho!.source, LocationSource.approxNetwork);
    expect(ipWho.areaLabel, 'Kolkata, West Bengal');

    final failed = LocationService.parseApproxPayload({'success': false});
    expect(failed, isNull);
  });

  testWidgets('Renders minimal ParkingLotCanvas without errors', (tester) async {
    final lots = DemoData.buildLots(lat: 22.4391, lng: 88.4012);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildSmartParkTheme(darkMode: false),
        home: Scaffold(
          body: ParkingLotCanvas(lot: lots.first, showLabels: false),
        ),
      ),
    );
    expect(find.byType(ParkingLotCanvas), findsOneWidget);
  });
}
