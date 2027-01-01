import 'dart:async';
import 'dart:convert';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import '../config.dart';
import '../models/parking_models.dart';
import 'settings_store.dart';

class LocationService {
  // Tiered automatic resolution:
  // 1) Manual override (if toggled in Settings)
  // 2) Device GPS (medium accuracy, fast lock)
  // 3) Cached last-known device GPS
  // 4) Automatic approximate network coordinates (IP geolocation, dual HTTPS fallback)
  Future<ResolvedLocation> resolveLocation(
    AppSettings settings, {
    bool requestPermissionIfNeeded = true,
  }) async {
    if (settings.manualCoordsEnabled) {
      return ResolvedLocation(
        latitude: settings.manualLat,
        longitude: settings.manualLng,
        source: LocationSource.manual,
        timestamp: DateTime.now(),
      );
    }

    final gpsResult = await _tryDeviceGps(
      requestPermissionIfNeeded: requestPermissionIfNeeded,
    );
    if (gpsResult != null) return gpsResult;

    final approx = await fetchApproxNetworkLocation();
    if (approx != null) return approx;

    throw Exception(
      'Unable to determine GPS or approximate network location. '
      'Enable GPS, check internet connection, or set Manual Coordinates in Settings.',
    );
  }

  // Starts live movement stream when GPS is active; returns null if GPS unavailable
  Future<Stream<ResolvedLocation>?> startGpsAutoTrackStream() async {
    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) return null;

      final perm = await Geolocator.checkPermission();
      if (perm != LocationPermission.always &&
          perm != LocationPermission.whileInUse) {
        return null;
      }

      final stream = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.medium,
          distanceFilter: kAutoTrackDistanceMeters,
        ),
      );

      return stream.map(
        (pos) => ResolvedLocation(
          latitude: pos.latitude,
          longitude: pos.longitude,
          source: LocationSource.gpsLive,
          accuracyMeters: pos.accuracy,
          timestamp: DateTime.now(),
        ),
      );
    } catch (_) {
      return null;
    }
  }

  Future<ResolvedLocation?> _tryDeviceGps({
    required bool requestPermissionIfNeeded,
  }) async {
    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) return null;

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied &&
          requestPermissionIfNeeded) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        return null;
      }

      try {
        final pos = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.medium,
            timeLimit: Duration(seconds: 10),
          ),
        );
        return ResolvedLocation(
          latitude: pos.latitude,
          longitude: pos.longitude,
          source: LocationSource.gpsLive,
          accuracyMeters: pos.accuracy,
          timestamp: DateTime.now(),
        );
      } on TimeoutException {
        final last = await Geolocator.getLastKnownPosition();
        if (last != null) {
          return ResolvedLocation(
            latitude: last.latitude,
            longitude: last.longitude,
            source: LocationSource.gpsCached,
            accuracyMeters: last.accuracy,
            timestamp: DateTime.now(),
          );
        }
        return null;
      }
    } catch (_) {
      return null;
    }
  }

  Future<ResolvedLocation?> fetchApproxNetworkLocation() async {
    const endpoints = [
      'https://ipwho.is/',
      'https://get.geojs.io/v1/ip/geo.json',
    ];

    final client = http.Client();
    try {
      for (final rawUrl in endpoints) {
        try {
          final res = await client
              .get(Uri.parse(rawUrl))
              .timeout(const Duration(seconds: 6));
          if (res.statusCode != 200) continue;
          final parsed = jsonDecode(res.body);
          if (parsed is Map<String, dynamic>) {
            final loc = parseApproxPayload(parsed);
            if (loc != null) return loc;
          }
        } catch (_) {
          // Try next fallback provider
        }
      }
    } finally {
      client.close();
    }
    return null;
  }

  // Exposed as static for unit testing
  static ResolvedLocation? parseApproxPayload(Map<String, dynamic> data) {
    if (data.containsKey('success') && data['success'] == false) {
      return null;
    }

    final lat = _parseDouble(data['latitude'] ?? data['lat']);
    final lng = _parseDouble(data['longitude'] ?? data['lon'] ?? data['lng']);
    if (lat == null || lng == null) return null;
    if (lat < -90 || lat > 90 || lng < -180 || lng > 180) return null;

    final city = (data['city'] ?? '').toString().trim();
    final region = (data['region'] ?? '').toString().trim();
    final parts = [
      if (city.isNotEmpty) city,
      if (region.isNotEmpty && region != city) region,
    ];

    return ResolvedLocation(
      latitude: lat,
      longitude: lng,
      source: LocationSource.approxNetwork,
      areaLabel: parts.isEmpty ? null : parts.join(', '),
      timestamp: DateTime.now(),
    );
  }

  static double? _parseDouble(dynamic v) {
    if (v is num) return v.toDouble();
    if (v is String) return double.tryParse(v.trim());
    return null;
  }
}
