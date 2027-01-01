import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import '../models/parking_models.dart';

class PingResult {
  final bool ok;
  final int? statusCode;
  final int latencyMs;
  final String message;

  const PingResult({
    required this.ok,
    this.statusCode,
    required this.latencyMs,
    required this.message,
  });
}

class ParkingApi {
  final String _baseUrl;
  final http.Client _client;

  ParkingApi(String baseUrl, {http.Client? client})
      : _baseUrl = baseUrl.trim().replaceAll(RegExp(r'/+$'), ''),
        _client = client ?? http.Client();

  String get baseUrl => _baseUrl;

  bool get isConfigured {
    if (_baseUrl.isEmpty) return false;
    if (_baseUrl.contains('YOUR-RENDER-SERVICE')) return false;
    final parsed = Uri.tryParse(_baseUrl);
    return parsed != null &&
        (parsed.scheme == 'http' || parsed.scheme == 'https') &&
        parsed.host.isNotEmpty;
  }

  Future<void> wakeServer() async {
    if (!isConfigured) return;
    try {
      await _client
          .get(Uri.parse('$_baseUrl/health'))
          .timeout(const Duration(seconds: 15));
    } catch (_) {}
  }

  Future<PingResult> pingHealth() async {
    if (!isConfigured) {
      return const PingResult(
        ok: false,
        latencyMs: 0,
        message: 'Invalid API URL',
      );
    }
    final sw = Stopwatch()..start();
    try {
      final res = await _client
          .get(Uri.parse('$_baseUrl/health'))
          .timeout(const Duration(seconds: 15));
      sw.stop();
      return PingResult(
        ok: res.statusCode == 200,
        statusCode: res.statusCode,
        latencyMs: sw.elapsedMilliseconds,
        message: 'HTTP ${res.statusCode} in ${sw.elapsedMilliseconds} ms',
      );
    } on TimeoutException {
      sw.stop();
      return PingResult(
        ok: false,
        latencyMs: sw.elapsedMilliseconds,
        message: 'Timed out after ${sw.elapsedMilliseconds} ms',
      );
    } catch (e) {
      sw.stop();
      return PingResult(
        ok: false,
        latencyMs: sw.elapsedMilliseconds,
        message: e.toString().replaceFirst('Exception: ', ''),
      );
    }
  }

  Future<NearbySearchResponse> fetchNearbyLots({
    required double lat,
    required double lng,
    required int radiusM,
  }) async {
    if (!isConfigured) {
      throw Exception('API Endpoint URL is not configured.');
    }

    final uri = Uri.parse('$_baseUrl/api/parking/nearby').replace(
      queryParameters: {
        'lat': lat.toStringAsFixed(6),
        'lng': lng.toStringAsFixed(6),
        'radius': radiusM.toString(),
      },
    );

    final res = await _safeGet(uri);
    return NearbySearchResponse.fromJson(
      jsonDecode(res.body) as Map<String, dynamic>,
    );
  }

  Future<ParkingLot> fetchLotSnapshot(String deviceId) async {
    if (!isConfigured) {
      throw Exception('API Endpoint URL is not configured.');
    }

    final uri = Uri.parse(
      '$_baseUrl/api/lots/${Uri.encodeComponent(deviceId)}',
    );
    final res = await _safeGet(uri);
    return ParkingLot.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  Future<http.Response> _safeGet(Uri uri) async {
    try {
      final res = await _client.get(uri).timeout(const Duration(seconds: 65));
      if (res.statusCode != 200) {
        String detail = res.body;
        try {
          final parsed = jsonDecode(res.body);
          if (parsed is Map && parsed['error'] != null) {
            detail = parsed['error'].toString();
          }
        } catch (_) {}
        throw Exception('HTTP ${res.statusCode}: $detail');
      }
      return res;
    } on TimeoutException {
      throw Exception('Server timed out. Pull down to retry.');
    } on SocketException {
      throw Exception('Cannot reach server.');
    }
  }

  void close() {
    _client.close();
  }
}
