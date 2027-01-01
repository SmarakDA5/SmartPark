import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../config.dart';
import '../models/parking_models.dart';
import '../services/demo_data.dart';
import '../services/location_service.dart';
import '../services/parking_api.dart';
import '../services/settings_store.dart';
import '../theme/app_theme.dart';
import '../widgets/floating_pill_nav.dart';
import 'home_screen.dart';
import 'lot_detail_screen.dart';
import 'settings_screen.dart';

class AppShell extends StatefulWidget {
  final AppSettings settings;
  final ValueChanged<AppSettings> onSettingsChanged;
  final Future<void> Function() onResetAllSettings;
  final LocationService locationService;

  const AppShell({
    super.key,
    required this.settings,
    required this.onSettingsChanged,
    required this.onResetAllSettings,
    required this.locationService,
  });

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  final math.Random _rng = math.Random();
  late ParkingApi _api;

  int _tabIndex = 0; // 0 = Home, 1 = Settings
  LotFilterMode _filterMode = LotFilterMode.closest;

  List<ParkingLot> _rawLots = const [];
  String? _selectedDeviceId;
  bool _mobileDetailOpen = false;

  bool _loading = true;
  String? _error;
  ResolvedLocation? _location;

  int _fetchSeq = 0;
  Timer? _pollTimer;
  Timer? _demoFlipTimer;

  @override
  void initState() {
    super.initState();
    _api = ParkingApi(widget.settings.apiBaseUrl);
    _initData();
  }

  @override
  void didUpdateWidget(covariant AppShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    final urlChanged = oldWidget.settings.apiBaseUrl != widget.settings.apiBaseUrl;
    final demoChanged = oldWidget.settings.demoMode != widget.settings.demoMode;
    final coordsChanged =
        oldWidget.settings.manualCoordsEnabled != widget.settings.manualCoordsEnabled ||
        oldWidget.settings.manualLat != widget.settings.manualLat ||
        oldWidget.settings.manualLng != widget.settings.manualLng;
    final pollChanged =
        oldWidget.settings.pollIntervalSec != widget.settings.pollIntervalSec;

    if (urlChanged) {
      _api.close();
      _api = ParkingApi(widget.settings.apiBaseUrl);
    }

    if (demoChanged || urlChanged || coordsChanged) {
      _restartTimers();
      _refreshNow(requestGpsPermission: false);
    } else if (pollChanged) {
      _restartTimers();
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _demoFlipTimer?.cancel();
    _api.close();
    super.dispose();
  }

  Future<void> _initData() async {
    if (!widget.settings.demoMode) {
      _api.wakeServer();
    }
    await _refreshNow(requestGpsPermission: true);
    _restartTimers();
  }

  void _restartTimers() {
    _pollTimer?.cancel();
    _demoFlipTimer?.cancel();

    if (widget.settings.demoMode) {
      _demoFlipTimer = Timer.periodic(
        Duration(seconds: math.max(2, widget.settings.pollIntervalSec)),
        (_) {
          if (!mounted) return;
          setState(() {
            _rawLots = DemoData.flipRandomBays(_rawLots, _rng);
          });
        },
      );
    } else {
      _pollTimer = Timer.periodic(
        Duration(seconds: widget.settings.pollIntervalSec),
        (_) => _refreshNow(requestGpsPermission: false, silent: true),
      );
    }
  }

  Future<void> _refreshNow({
    bool requestGpsPermission = false,
    bool silent = false,
  }) async {
    final seq = ++_fetchSeq;
    if (!silent && mounted) {
      setState(() {
        _loading = _rawLots.isEmpty;
        _error = null;
      });
    }

    ResolvedLocation? loc = _location;
    if (widget.settings.manualCoordsEnabled) {
      loc = ResolvedLocation(
        latitude: widget.settings.manualLat,
        longitude: widget.settings.manualLng,
        source: LocationSource.manual,
        timestamp: DateTime.now(),
      );
    } else if (!silent || loc == null) {
      try {
        loc = await widget.locationService.resolveLocation(
          widget.settings,
          requestPermissionIfNeeded: requestGpsPermission,
        );
      } catch (_) {
        // PC or offline GPS fallback: keep previous location or default coords
      }
    }

    if (!mounted || seq != _fetchSeq) return;
    if (loc != null) {
      _location = loc;
    }

    final queryLat = loc?.latitude ?? widget.settings.manualLat;
    final queryLng = loc?.longitude ?? widget.settings.manualLng;

    if (widget.settings.demoMode) {
      setState(() {
        _rawLots = DemoData.buildLots(lat: queryLat, lng: queryLng);
        _loading = false;
        _error = null;
        if (_selectedDeviceId == null && _rawLots.isNotEmpty) {
          _selectedDeviceId = _rawLots.first.deviceId;
        }
      });
      return;
    }

    final radiusM = _filterMode == LotFilterMode.limitless
        ? kRenderMaxRadiusMeters
        : math.min(
            kRenderMaxRadiusMeters,
            math.max(100, (widget.settings.maxRadiusKm * 1000).round()),
          );

    try {
      final res = await _api.fetchNearbyLots(
        lat: queryLat,
        lng: queryLng,
        radiusM: radiusM,
      );
      if (!mounted || seq != _fetchSeq) return;
      setState(() {
        _rawLots = res.lots;
        _loading = false;
        _error = null;
        if (_rawLots.isNotEmpty &&
            (_selectedDeviceId == null ||
                !_rawLots.any((l) => l.deviceId == _selectedDeviceId))) {
          _selectedDeviceId = _rawLots.first.deviceId;
        }
      });
    } catch (e) {
      if (!mounted || seq != _fetchSeq) return;
      setState(() {
        _loading = false;
        if (!silent || _rawLots.isEmpty) {
          _error = e.toString().replaceFirst('Exception: ', '');
        }
      });
    }
  }

  Future<ResolvedLocation?> _fetchCurrentGpsForSettings() async {
    try {
      return await widget.locationService.resolveLocation(
        widget.settings.copyWith(manualCoordsEnabled: false),
        requestPermissionIfNeeded: true,
      );
    } catch (_) {
      return null;
    }
  }

  Future<PingResult> _pingUrl(String url) async {
    final temp = ParkingApi(url);
    try {
      return await temp.pingHealth();
    } finally {
      temp.close();
    }
  }

  List<ParkingLot> _visibleLots() {
    return filterAndSortLots(
      lots: _rawLots,
      mode: _filterMode,
      maxRadiusKm: widget.settings.maxRadiusKm,
      userLat: _location?.latitude,
      userLng: _location?.longitude,
    );
  }

  @override
  Widget build(BuildContext context) {
    final sp = context.sp;
    final visible = _visibleLots();

    ParkingLot? activeLot;
    if (visible.isNotEmpty) {
      activeLot = visible.firstWhere(
        (l) => l.deviceId == _selectedDeviceId,
        orElse: () => visible.first,
      );
    }

    return Scaffold(
      backgroundColor: sp.canvas,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final isWide = constraints.maxWidth >= kWideLayoutBreakpoint;

            Widget content;
            if (_tabIndex == 1) {
              content = Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: SettingsScreen(
                    settings: widget.settings,
                    onChanged: widget.onSettingsChanged,
                    onForceRefresh: () => _refreshNow(requestGpsPermission: false),
                    onUseCurrentGps: _fetchCurrentGpsForSettings,
                    onTestPing: _pingUrl,
                    onResetAll: widget.onResetAllSettings,
                  ),
                ),
              );
            } else if (isWide) {
              content = Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1080),
                  child: Row(
                    children: [
                      Expanded(
                        flex: 10,
                        child: HomeScreen(
                          lots: visible,
                          filterMode: _filterMode,
                          distanceUnit: widget.settings.distanceUnit,
                          userLat: _location?.latitude,
                          userLng: _location?.longitude,
                          loading: _loading,
                          error: _error,
                          selectedDeviceId: activeLot?.deviceId,
                          onFilterChanged: (mode) {
                            setState(() => _filterMode = mode);
                            if (!widget.settings.demoMode) {
                              _refreshNow(requestGpsPermission: false, silent: true);
                            }
                          },
                          onLotSelected: (lot) {
                            setState(() => _selectedDeviceId = lot.deviceId);
                          },
                          onRefresh: () => _refreshNow(requestGpsPermission: true),
                        ),
                      ),
                      Expanded(
                        flex: 11,
                        child: activeLot == null
                            ? Center(
                                child: Text(
                                  'Select a parking lot',
                                  style: TextStyle(color: sp.mutedInk, fontSize: 15),
                                ),
                              )
                            : LotDetailScreen(
                                lot: activeLot,
                                distanceUnit: widget.settings.distanceUnit,
                                userLat: _location?.latitude,
                                userLng: _location?.longitude,
                                showSlotLabels: widget.settings.showSlotLabels,
                              ),
                      ),
                    ],
                  ),
                ),
              );
            } else if (_mobileDetailOpen && activeLot != null) {
              content = LotDetailScreen(
                lot: activeLot,
                distanceUnit: widget.settings.distanceUnit,
                userLat: _location?.latitude,
                userLng: _location?.longitude,
                showSlotLabels: widget.settings.showSlotLabels,
                onBack: () => setState(() => _mobileDetailOpen = false),
              );
            } else {
              content = HomeScreen(
                lots: visible,
                filterMode: _filterMode,
                distanceUnit: widget.settings.distanceUnit,
                userLat: _location?.latitude,
                userLng: _location?.longitude,
                loading: _loading,
                error: _error,
                selectedDeviceId: null,
                onFilterChanged: (mode) {
                  setState(() => _filterMode = mode);
                  if (!widget.settings.demoMode) {
                    _refreshNow(requestGpsPermission: false, silent: true);
                  }
                },
                onLotSelected: (lot) {
                  setState(() {
                    _selectedDeviceId = lot.deviceId;
                    _mobileDetailOpen = true;
                  });
                },
                onRefresh: () => _refreshNow(requestGpsPermission: true),
              );
            }

            return Stack(
              children: [
                Positioned.fill(child: content),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 20,
                  child: Center(
                    child: FloatingPillNav(
                      currentIndex: _tabIndex,
                      onChanged: (idx) {
                        setState(() {
                          _tabIndex = idx;
                          if (idx == 0) _mobileDetailOpen = false;
                        });
                      },
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
