import 'dart:async';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:url_launcher/url_launcher.dart';
import '../config.dart';
import '../models/parking_models.dart';
import '../services/demo_data.dart';
import '../services/location_service.dart';
import '../services/parking_api.dart';
import '../services/settings_store.dart';
import '../theme/app_theme.dart';
import '../widgets/settings_sheet.dart';
import 'lot_detail_screen.dart';

enum _LotSortMode { closest, mostFree }

class NearbyLotsScreen extends StatefulWidget {
  final SettingsStore settingsStore;
  final LocationService locationService;

  const NearbyLotsScreen({
    super.key,
    required this.settingsStore,
    required this.locationService,
  });

  @override
  State<NearbyLotsScreen> createState() => _NearbyLotsScreenState();
}

class _NearbyLotsScreenState extends State<NearbyLotsScreen> {
  AppSettings _settings = AppSettings.defaults;
  late ParkingApi _api;

  int _selectedRadiusM = kDefaultRadiusMeters;
  _LotSortMode _sortMode = _LotSortMode.closest;

  bool _loading = true;
  bool _backgroundUpdating = false;
  String? _error;
  ResolvedLocation? _activeLocation;
  NearbySearchResponse? _response;

  int _searchSeq = 0;
  DateTime? _lastAutoFetchAt;
  StreamSubscription<ResolvedLocation>? _gpsSub;
  Timer? _approxRetryTimer;

  @override
  void initState() {
    super.initState();
    _api = ParkingApi(_settings.baseUrl);
    _bootstrap();
  }

  @override
  void dispose() {
    _stopAutoTrack();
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
    if (!loaded.demoMode) {
      _api.wakeServer();
    }
    await _searchNearby(requestGpsPermission: true);
    await _configureAutoTrack();
  }

  void _stopAutoTrack() {
    _gpsSub?.cancel();
    _gpsSub = null;
    _approxRetryTimer?.cancel();
    _approxRetryTimer = null;
  }

  Future<void> _configureAutoTrack() async {
    _stopAutoTrack();
    if (!_settings.autoTrackEnabled || _settings.useManualLocation) return;

    final stream = await widget.locationService.startGpsAutoTrackStream();
    if (!mounted) return;

    if (stream != null) {
      _gpsSub = stream.listen(
        (loc) {
          if (!mounted) return;
          setState(() => _activeLocation = loc);
          final now = DateTime.now();
          final cooledDown = _lastAutoFetchAt == null ||
              now.difference(_lastAutoFetchAt!).inSeconds >=
                  kAutoTrackCooldownSeconds;
          if (cooledDown && !_loading && !_backgroundUpdating) {
            _lastAutoFetchAt = now;
            _fetchForLocation(loc, silent: true);
          }
        },
        onError: (_) {
          // If GPS stops mid-session, drop cleanly into approximate fallback polling
          _stopAutoTrack();
          _startApproxUpgradeTimer();
        },
      );
    } else {
      // Operating on approximate network coordinates — periodically check if GPS came online
      _startApproxUpgradeTimer();
    }
  }

  void _startApproxUpgradeTimer() {
    _approxRetryTimer?.cancel();
    if (!_settings.autoTrackEnabled || _settings.useManualLocation) return;
    _approxRetryTimer = Timer.periodic(
      const Duration(seconds: 60),
      (_) async {
        if (!mounted || _loading || _backgroundUpdating) return;
        final stream = await widget.locationService.startGpsAutoTrackStream();
        if (stream != null && mounted) {
          _approxRetryTimer?.cancel();
          _approxRetryTimer = null;
          await _configureAutoTrack();
          await _searchNearby(requestGpsPermission: false, silent: true);
        }
      },
    );
  }

  Future<void> _searchNearby({
    bool requestGpsPermission = false,
    bool silent = false,
  }) async {
    final seq = ++_searchSeq;
    setState(() {
      if (silent && _response != null) {
        _backgroundUpdating = true;
      } else {
        _loading = true;
      }
      _error = null;
    });

    try {
      final loc = await widget.locationService.resolveLocation(
        _settings,
        requestPermissionIfNeeded: requestGpsPermission,
      );
      if (!mounted || seq != _searchSeq) return;
      setState(() => _activeLocation = loc);

      await _fetchForLocation(loc, seqOverride: seq, silent: silent);
      if (_settings.autoTrackEnabled &&
          !_settings.useManualLocation &&
          _gpsSub == null &&
          loc.isLiveGps) {
        await _configureAutoTrack();
      }
    } catch (e) {
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _loading = false;
        _backgroundUpdating = false;
      });
    }
  }

  Future<void> _fetchForLocation(
    ResolvedLocation loc, {
    int? seqOverride,
    bool silent = false,
  }) async {
    final seq = seqOverride ?? ++_searchSeq;
    if (seqOverride == null) {
      setState(() {
        if (silent && _response != null) {
          _backgroundUpdating = true;
        } else {
          _loading = true;
        }
        _error = null;
      });
    }

    try {
      final NearbySearchResponse result;
      if (_settings.demoMode) {
        await Future<void>.delayed(const Duration(milliseconds: 220));
        result = DemoData.buildNearby(
          lat: loc.latitude,
          lng: loc.longitude,
          radiusM: _selectedRadiusM,
        );
      } else {
        result = await _api.fetchNearbyLots(
          lat: loc.latitude,
          lng: loc.longitude,
          radiusM: _selectedRadiusM,
        );
      }

      if (!mounted || seq != _searchSeq) return;
      _lastAutoFetchAt = DateTime.now();
      setState(() {
        _response = result;
        _error = null;
      });
    } catch (e) {
      if (!mounted || seq != _searchSeq) return;
      if (!silent || _response == null) {
        setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted && seq == _searchSeq) {
        setState(() {
          _loading = false;
          _backgroundUpdating = false;
        });
      }
    }
  }

  Future<void> _toggleAutoTrack() async {
    final updated = _settings.copyWith(
      autoTrackEnabled: !_settings.autoTrackEnabled,
    );
    await widget.settingsStore.save(updated);
    if (!mounted) return;
    setState(() => _settings = updated);
    await _configureAutoTrack();
  }

  Future<void> _openSettings() async {
    final updated = await showModalBottomSheet<AppSettings>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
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
    if (!updated.demoMode) {
      _api.wakeServer();
    }
    await _searchNearby(requestGpsPermission: !updated.useManualLocation);
    await _configureAutoTrack();
  }

  Future<void> _openLotNavigation(ParkingLot lot) async {
    final uri = Uri.parse(
      'https://www.google.com/maps/dir/?api=1'
      '&destination=${lot.latitude},${lot.longitude}&travelmode=driving',
    );
    var launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched) {
      launched = await launchUrl(uri, mode: LaunchMode.platformDefault);
    }
    if (!launched && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open Maps application.')),
      );
    }
  }

  void _handleLotUpdated(ParkingLot updatedLot) {
    final res = _response;
    if (res == null || !mounted) return;
    final nextLots = res.lots
        .map((l) => l.deviceId == updatedLot.deviceId ? updatedLot : l)
        .toList();
    setState(() => _response = res.copyWithLots(nextLots));
  }

  List<ParkingLot> _sortedLots() {
    final base = List<ParkingLot>.from(_response?.lots ?? const <ParkingLot>[]);
    if (_sortMode == _LotSortMode.mostFree) {
      base.sort((a, b) {
        if (b.freeCount != a.freeCount) return b.freeCount - a.freeCount;
        return (a.bestDistanceM ?? 1 << 30) - (b.bestDistanceM ?? 1 << 30);
      });
    } else {
      base.sort((a, b) {
        final da = a.bestDistanceM ?? 1 << 30;
        final db = b.bestDistanceM ?? 1 << 30;
        if (da != db) return da - db;
        return (a.etaSeconds ?? 1 << 30) - (b.etaSeconds ?? 1 << 30);
      });
    }
    return base;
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

  Widget _buildLocationBanner() {
    final loc = _activeLocation;
    Color dotColor = AppColors.textMuted;
    String label = 'Locating...';
    bool showEnableGpsAction = false;

    if (loc != null) {
      switch (loc.source) {
        case LocationSource.gpsLive:
          dotColor = AppColors.free;
          label = _settings.autoTrackEnabled
              ? 'GPS Live • Auto-tracking'
              : 'GPS Locked';
          break;
        case LocationSource.gpsCached:
          dotColor = AppColors.accent;
          label = 'Cached GPS • Searching nearby';
          break;
        case LocationSource.approxNetwork:
          dotColor = AppColors.warn;
          final area = loc.areaLabel != null ? ' (${loc.areaLabel})' : '';
          label = 'Approx. Coordinates$area';
          showEnableGpsAction = true;
          break;
        case LocationSource.manual:
          dotColor = const Color(0xFFAB47BC);
          label =
              'Manual (${loc.latitude.toStringAsFixed(3)}, ${loc.longitude.toStringAsFixed(3)})';
          break;
      }
    }

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 6, 16, 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
            ),
          ),
          if (_backgroundUpdating) ...[
            const SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 8),
          ],
          if (showEnableGpsAction)
            InkWell(
              onTap: () async {
                final enabled = await Geolocator.isLocationServiceEnabled();
                if (!enabled) {
                  await Geolocator.openLocationSettings();
                } else {
                  await _searchNearby(requestGpsPermission: true);
                }
              },
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                child: Text(
                  'Use GPS',
                  style: TextStyle(
                    color: AppColors.accent,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            )
          else if (!_settings.useManualLocation)
            InkWell(
              onTap: _toggleAutoTrack,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                child: Text(
                  _settings.autoTrackEnabled ? 'Auto ON' : 'Auto OFF',
                  style: TextStyle(
                    color: _settings.autoTrackEnabled
                        ? AppColors.free
                        : AppColors.textMuted,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final lots = _sortedLots();
    final totalFree = lots.fold<int>(0, (sum, l) => sum + l.freeCount);

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            const Text('SmartPark'),
            if (_settings.demoMode) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color.fromRGBO(255, 179, 0, 0.2),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: AppColors.warn),
                ),
                child: const Text(
                  'DEMO',
                  style: TextStyle(
                    color: AppColors.warn,
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh location & nearby parking',
            onPressed: _loading
                ? null
                : () => _searchNearby(requestGpsPermission: true),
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
          _buildLocationBanner(),
          // Radius selector strip
          SizedBox(
            height: 44,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              scrollDirection: Axis.horizontal,
              itemCount: kRadiusOptionsMeters.length,
              separatorBuilder: (context, index) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final radius = kRadiusOptionsMeters[index];
                return ChoiceChip(
                  label: Text(_radiusLabel(radius)),
                  selected: _selectedRadiusM == radius,
                  onSelected: _loading
                      ? null
                      : (selected) {
                          if (!selected || _selectedRadiusM == radius) return;
                          setState(() => _selectedRadiusM = radius);
                          if (_activeLocation != null) {
                            _fetchForLocation(_activeLocation!);
                          } else {
                            _searchNearby();
                          }
                        },
                );
              },
            ),
          ),
          // Results summary + local sort switch
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  _loading
                      ? 'Scanning within ${_radiusLabel(_selectedRadiusM)}...'
                      : '${lots.length} ${lots.length == 1 ? 'lot' : 'lots'} • $totalFree free',
                  style: const TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Row(
                  children: [
                    _SortPill(
                      label: 'Closest',
                      selected: _sortMode == _LotSortMode.closest,
                      onTap: () =>
                          setState(() => _sortMode = _LotSortMode.closest),
                    ),
                    const SizedBox(width: 6),
                    _SortPill(
                      label: 'Most Free',
                      selected: _sortMode == _LotSortMode.mostFree,
                      onTap: () =>
                          setState(() => _sortMode = _LotSortMode.mostFree),
                    ),
                  ],
                ),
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
                          Text(
                            'Finding closest available parking...',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          SizedBox(height: 6),
                          Text(
                            'First request may take up to 45 s if the Render server is waking up.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 12,
                              color: AppColors.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                : RefreshIndicator(
                    onRefresh: () => _searchNearby(requestGpsPermission: false),
                    child: _error != null
                        ? ListView(
                            physics: const AlwaysScrollableScrollPhysics(),
                            padding: const EdgeInsets.all(24),
                            children: [
                              const SizedBox(height: 60),
                              const Icon(
                                Icons.cloud_off,
                                size: 46,
                                color: AppColors.occupied,
                              ),
                              const SizedBox(height: 14),
                              Text(
                                _error!,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  color: AppColors.occupied,
                                  fontSize: 14,
                                ),
                              ),
                              const SizedBox(height: 18),
                              Wrap(
                                alignment: WrapAlignment.center,
                                spacing: 12,
                                runSpacing: 10,
                                children: [
                                  FilledButton(
                                    onPressed: () => _searchNearby(),
                                    child: const Text('Retry'),
                                  ),
                                  OutlinedButton(
                                    onPressed: _openSettings,
                                    child: const Text('Settings'),
                                  ),
                                ],
                              ),
                            ],
                          )
                        : lots.isEmpty
                            ? ListView(
                                physics: const AlwaysScrollableScrollPhysics(),
                                padding: const EdgeInsets.all(24),
                                children: [
                                  const SizedBox(height: 60),
                                  const Icon(
                                    Icons.local_parking,
                                    size: 46,
                                    color: AppColors.textMuted,
                                  ),
                                  const SizedBox(height: 14),
                                  Text(
                                    'No available parking within ${_radiusLabel(_selectedRadiusM)}.',
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(fontSize: 15),
                                  ),
                                  const SizedBox(height: 6),
                                  const Text(
                                    'Try increasing the search radius above or pull down to refresh.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: AppColors.textMuted,
                                      fontSize: 12.5,
                                    ),
                                  ),
                                ],
                              )
                            : ListView.separated(
                                physics: const AlwaysScrollableScrollPhysics(),
                                padding: const EdgeInsets.all(16),
                                itemCount: lots.length,
                                separatorBuilder: (context, index) =>
                                    const SizedBox(height: 12),
                                itemBuilder: (context, index) {
                                  final lot = lots[index];
                                  final isTopPick = index == 0 &&
                                      _sortMode == _LotSortMode.closest;
                                  return _LotCard(
                                    lot: lot,
                                    isTopPick: isTopPick,
                                    distanceText: _lotDistanceSubtitle(lot),
                                    onNavigate: () => _openLotNavigation(lot),
                                    onTap: () {
                                      Navigator.of(context).push(
                                        MaterialPageRoute(
                                          builder: (_) => LotDetailScreen(
                                            initialLot: lot,
                                            api: _api,
                                            isDemoMode: _settings.demoMode,
                                            onLotUpdated: _handleLotUpdated,
                                          ),
                                        ),
                                      );
                                    },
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

class _SortPill extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _SortPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: selected
              ? const Color.fromRGBO(41, 121, 255, 0.22)
              : AppColors.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? AppColors.accent : AppColors.border,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: selected ? Colors.white : AppColors.textMuted,
          ),
        ),
      ),
    );
  }
}

class _LotCard extends StatelessWidget {
  final ParkingLot lot;
  final bool isTopPick;
  final String distanceText;
  final VoidCallback onTap;
  final VoidCallback onNavigate;

  const _LotCard({
    required this.lot,
    required this.isTopPick,
    required this.distanceText,
    required this.onTap,
    required this.onNavigate,
  });

  @override
  Widget build(BuildContext context) {
    final ratio = lot.activeSlots > 0
        ? (lot.freeCount / lot.activeSlots).clamp(0.0, 1.0)
        : 0.0;
    final bool healthy = ratio >= 0.4;
    final Color statusColor = healthy ? AppColors.free : AppColors.warn;
    final Color badgeBg = healthy
        ? const Color.fromRGBO(0, 200, 83, 0.16)
        : const Color.fromRGBO(255, 179, 0, 0.16);

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (isTopPick)
                          Container(
                            margin: const EdgeInsets.only(bottom: 6),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: const Color.fromRGBO(41, 121, 255, 0.2),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: const Text(
                              'CLOSEST AVAILABLE',
                              style: TextStyle(
                                color: AppColors.accent,
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.4,
                              ),
                            ),
                          ),
                        Text(
                          lot.location,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          distanceText,
                          style: const TextStyle(
                            color: AppColors.textMuted,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: badgeBg,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: statusColor),
                    ),
                    child: Text(
                      '${lot.freeCount}/${lot.activeSlots} free',
                      style: TextStyle(
                        color: statusColor,
                        fontWeight: FontWeight.w800,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Navigate',
                    onPressed: onNavigate,
                    icon: const Icon(Icons.directions, color: AppColors.accent),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              // Mini visual bay preview strip (green = free, red = occupied)
              if (lot.slots.isNotEmpty)
                Row(
                  children: lot.slots.map((s) {
                    return Expanded(
                      child: Container(
                        height: 6,
                        margin: const EdgeInsets.symmetric(horizontal: 2),
                        decoration: BoxDecoration(
                          color: s.isOccupied
                              ? AppColors.occupied
                              : AppColors.free,
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    );
                  }).toList(),
                )
              else
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: ratio,
                    minHeight: 6,
                    color: statusColor,
                    backgroundColor: AppColors.border,
                  ),
                ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    lot.deviceId,
                    style: const TextStyle(
                      color: AppColors.textMuted,
                      fontSize: 11.5,
                    ),
                  ),
                  const Row(
                    children: [
                      Text(
                        'View bay map',
                        style: TextStyle(
                          color: AppColors.textMuted,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      SizedBox(width: 2),
                      Icon(
                        Icons.chevron_right,
                        size: 16,
                        color: AppColors.textMuted,
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
