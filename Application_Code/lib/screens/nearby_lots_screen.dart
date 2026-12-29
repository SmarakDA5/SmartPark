import 'dart:async';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:url_launcher/url_launcher.dart';
import '../config.dart';
import '../models/parking_models.dart';
import '../services/parking_api.dart';
import '../services/settings_store.dart';
import '../widgets/settings_sheet.dart';
import 'lot_detail_screen.dart';

class NearbyLotsScreen extends StatefulWidget {
  final SettingsStore settingsStore;
  const NearbyLotsScreen({super.key, required this.settingsStore});

  @override
  State<NearbyLotsScreen> createState() => _NearbyLotsScreenState();
}

class _NearbyLotsScreenState extends State<NearbyLotsScreen> {
  AppSettings _settings = AppSettings.defaults;
  late ParkingApi _api;

  int _selectedRadiusM = kDefaultRadiusMeters;
  bool _loading = true;
  String? _error;
  NearbySearchResponse? _response;
  int _searchSeq = 0;

  @override
  void initState() {
    super.initState();
    _api = ParkingApi(_settings.baseUrl);
    _bootstrap();
  }

  @override
  void dispose() {
    _api.close();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    final loaded = await widget.settingsStore.load();
    if (!mounted) return;
    _api.close();
    setState(() {
      _settings = loaded;
      _api = ParkingApi(loaded.baseUrl);
    });
    _api.wakeServer();
    await _searchNearby();
  }

  Future<(double, double)> _resolveCoordinates() async {
    if (_settings.useManualLocation) {
      return (_settings.manualLat, _settings.manualLng);
    }

    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      throw Exception('Location services are disabled. Turn on GPS and retry.');
    }

    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.denied) {
      throw Exception('Location permission denied.');
    }
    if (permission == LocationPermission.deniedForever) {
      throw Exception(
        'Location permission permanently denied. Enable it in phone Settings.',
      );
    }

    try {
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.medium,
          timeLimit: Duration(seconds: 12),
        ),
      );
      return (pos.latitude, pos.longitude);
    } on TimeoutException {
      final last = await Geolocator.getLastKnownPosition();
      if (last != null) return (last.latitude, last.longitude);
      throw Exception(
        'GPS lock timed out indoors. Move near a window or enable Manual Coordinates in Settings.',
      );
    }
  }

  Future<void> _searchNearby() async {
    final seq = ++_searchSeq;
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final (lat, lng) = await _resolveCoordinates();
      final result = await _api.fetchNearbyLots(
        lat: lat,
        lng: lng,
        radiusM: _selectedRadiusM,
      );
      if (!mounted || seq != _searchSeq) return;
      setState(() => _response = result);
    } catch (e) {
      if (!mounted || seq != _searchSeq) return;
      setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted && seq == _searchSeq) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _openSettings() async {
    final updated = await showModalBottomSheet<AppSettings>(
      context: context,
      isScrollControlled: true,
      builder: (_) => SettingsSheet(initialSettings: _settings),
    );
    if (updated == null || !mounted) return;

    await widget.settingsStore.save(updated);
    if (!mounted) return;

    _api.close();
    setState(() {
      _settings = updated;
      _api = ParkingApi(updated.baseUrl);
    });
    _api.wakeServer();
    await _searchNearby();
  }

  Future<void> _openLotNavigation(ParkingLot lot) async {
    final uri = Uri.parse(
      'https://www.google.com/maps/dir/?api=1'
      '&destination=${lot.latitude},${lot.longitude}&travelmode=driving',
    );
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open Maps application.')),
      );
    }
  }

  String _radiusLabel(int meters) {
    if (meters >= 1000) {
      final km = meters / 1000;
      return km == km.roundToDouble() ? '${km.toInt()} km' : '$km km';
    }
    return '$meters m';
  }

  String _lotDistanceSubtitle(ParkingLot lot) {
    final m = lot.bestDistanceM;
    if (m == null) return 'Distance unavailable';
    final distStr = m >= 1000 ? '${(m / 1000).toStringAsFixed(2)} km' : '$m m';
    if (lot.etaSeconds != null) {
      final mins = (lot.etaSeconds! / 60).ceil();
      return '$distStr • ~$mins min drive';
    }
    return '$distStr (approx.)';
  }

  String _distanceSourceLabel(String src) {
    if (src == 'openrouteservice') return 'Road distance';
    if (src == 'straight_line') return 'Straight-line fallback';
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final lots = _response?.lots ?? const <ParkingLot>[];
    final totalFree = lots.fold<int>(0, (sum, l) => sum + l.freeCount);

    return Scaffold(
      appBar: AppBar(
        title: const Text('SmartPark Nearby'),
        actions: [
          IconButton(
            tooltip: 'Refresh nearby parking',
            onPressed: _loading ? null : _searchNearby,
            icon: const Icon(Icons.my_location),
          ),
          IconButton(
            tooltip: 'Settings',
            onPressed: _openSettings,
            icon: const Icon(Icons.tune),
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: kRadiusOptionsMeters.map((radius) {
                    return ChoiceChip(
                      label: Text(_radiusLabel(radius)),
                      selected: _selectedRadiusM == radius,
                      onSelected: _loading
                          ? null
                          : (selected) {
                              if (!selected || _selectedRadiusM == radius) {
                                return;
                              }
                              setState(() => _selectedRadiusM = radius);
                              _searchNearby();
                            },
                    );
                  }).toList(),
                ),
                if (_settings.useManualLocation) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Manual test location: '
                    '${_settings.manualLat.toStringAsFixed(4)}, '
                    '${_settings.manualLng.toStringAsFixed(4)}',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Colors.amberAccent,
                        ),
                  ),
                ],
                if (!_loading && _error == null && _response != null) ...[
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        '${lots.length} ${lots.length == 1 ? 'lot' : 'lots'} • '
                        '$totalFree free spots',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      if (_distanceSourceLabel(_response!.distanceSource)
                          .isNotEmpty)
                        Text(
                          _distanceSourceLabel(_response!.distanceSource),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _loading
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          CircularProgressIndicator(),
                          SizedBox(height: 16),
                          Text('Finding closest available parking...'),
                          SizedBox(height: 6),
                          Text(
                            'First request may take up to 45 s if the server is waking up.',
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 12, color: Colors.grey),
                          ),
                        ],
                      ),
                    ),
                  )
                : _error != null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.cloud_off,
                                size: 42,
                                color: Colors.redAccent,
                              ),
                              const SizedBox(height: 12),
                              Text(
                                _error!,
                                textAlign: TextAlign.center,
                                style: const TextStyle(color: Colors.redAccent),
                              ),
                              const SizedBox(height: 16),
                              Wrap(
                                spacing: 12,
                                children: [
                                  FilledButton(
                                    onPressed: _searchNearby,
                                    child: const Text('Retry'),
                                  ),
                                  OutlinedButton(
                                    onPressed: _openSettings,
                                    child: const Text('Settings'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      )
                    : lots.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.local_parking,
                                    size: 42,
                                    color: Colors.grey,
                                  ),
                                  const SizedBox(height: 12),
                                  Text(
                                    'No available parking within ${_radiusLabel(_selectedRadiusM)}.',
                                    textAlign: TextAlign.center,
                                  ),
                                  const SizedBox(height: 12),
                                  OutlinedButton(
                                    onPressed: _searchNearby,
                                    child: const Text('Search Again'),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : RefreshIndicator(
                            onRefresh: _searchNearby,
                            child: ListView.separated(
                              padding: const EdgeInsets.all(16),
                              itemCount: lots.length,
                              separatorBuilder: (context, index) =>
                                  const SizedBox(height: 10),
                              itemBuilder: (context, index) {
                                final lot = lots[index];
                                final ratio = lot.activeSlots > 0
                                    ? lot.freeCount / lot.activeSlots
                                    : 0.0;
                                final badgeColor = ratio >= 0.4
                                    ? const Color(0xFF43A047)
                                    : const Color(0xFFFB8C00);

                                return Card(
                                  clipBehavior: Clip.antiAlias,
                                  child: InkWell(
                                    onTap: () {
                                      Navigator.of(context).push(
                                        MaterialPageRoute(
                                          builder: (_) => LotDetailScreen(
                                            initialLot: lot,
                                            api: _api,
                                          ),
                                        ),
                                      );
                                    },
                                    child: Padding(
                                      padding: const EdgeInsets.all(14),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            children: [
                                              Expanded(
                                                child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    Text(
                                                      lot.location,
                                                      style: const TextStyle(
                                                        fontSize: 16,
                                                        fontWeight:
                                                            FontWeight.w700,
                                                      ),
                                                    ),
                                                    const SizedBox(height: 4),
                                                    Text(
                                                      _lotDistanceSubtitle(lot),
                                                      style: Theme.of(context)
                                                          .textTheme
                                                          .bodyMedium,
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 10,
                                                  vertical: 6,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: Color.fromRGBO(
                                                    ratio >= 0.4 ? 67 : 251,
                                                    ratio >= 0.4 ? 160 : 140,
                                                    ratio >= 0.4 ? 71 : 0,
                                                    0.18,
                                                  ),
                                                  borderRadius:
                                                      BorderRadius.circular(20),
                                                  border: Border.all(
                                                    color: badgeColor,
                                                  ),
                                                ),
                                                child: Text(
                                                  '${lot.freeCount}/${lot.activeSlots} free',
                                                  style: TextStyle(
                                                    color: badgeColor,
                                                    fontWeight: FontWeight.w700,
                                                    fontSize: 13,
                                                  ),
                                                ),
                                              ),
                                              IconButton(
                                                tooltip: 'Navigate',
                                                onPressed: () =>
                                                    _openLotNavigation(lot),
                                                icon: const Icon(
                                                  Icons.directions,
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 10),
                                          ClipRRect(
                                            borderRadius:
                                                BorderRadius.circular(4),
                                            child: LinearProgressIndicator(
                                              value: ratio,
                                              minHeight: 5,
                                              color: badgeColor,
                                              backgroundColor: Colors.white12,
                                            ),
                                          ),
                                          const SizedBox(height: 6),
                                          Row(
                                            mainAxisAlignment:
                                                MainAxisAlignment.spaceBetween,
                                            children: [
                                              Text(
                                                lot.deviceId,
                                                style: Theme.of(context)
                                                    .textTheme
                                                    .bodySmall,
                                              ),
                                              Text(
                                                'Tap to view bay map',
                                                style: Theme.of(context)
                                                    .textTheme
                                                    .bodySmall,
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
          ),
        ],
      ),
    );
  }
}
