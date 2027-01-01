import 'package:shared_preferences/shared_preferences.dart';
import '../config.dart';
import '../models/parking_models.dart';

class AppSettings {
  final bool demoMode;
  final bool darkMode;
  final bool manualCoordsEnabled;
  final double manualLat;
  final double manualLng;
  final String apiBaseUrl;
  final int pollIntervalSec;
  final DistanceUnit distanceUnit;
  final double maxRadiusKm;
  final bool showSlotLabels;

  const AppSettings({
    required this.demoMode,
    required this.darkMode,
    required this.manualCoordsEnabled,
    required this.manualLat,
    required this.manualLng,
    required this.apiBaseUrl,
    required this.pollIntervalSec,
    required this.distanceUnit,
    required this.maxRadiusKm,
    required this.showSlotLabels,
  });

  static const AppSettings defaults = AppSettings(
    demoMode: false,
    darkMode: false,
    manualCoordsEnabled: false,
    manualLat: kDefaultManualLat,
    manualLng: kDefaultManualLng,
    apiBaseUrl: kDefaultRenderBaseUrl,
    pollIntervalSec: kDefaultPollIntervalSec,
    distanceUnit: DistanceUnit.km,
    maxRadiusKm: kDefaultMaxRadiusKm,
    showSlotLabels: false,
  );

  AppSettings copyWith({
    bool? demoMode,
    bool? darkMode,
    bool? manualCoordsEnabled,
    double? manualLat,
    double? manualLng,
    String? apiBaseUrl,
    int? pollIntervalSec,
    DistanceUnit? distanceUnit,
    double? maxRadiusKm,
    bool? showSlotLabels,
  }) =>
      AppSettings(
        demoMode: demoMode ?? this.demoMode,
        darkMode: darkMode ?? this.darkMode,
        manualCoordsEnabled: manualCoordsEnabled ?? this.manualCoordsEnabled,
        manualLat: manualLat ?? this.manualLat,
        manualLng: manualLng ?? this.manualLng,
        apiBaseUrl: apiBaseUrl ?? this.apiBaseUrl,
        pollIntervalSec: pollIntervalSec ?? this.pollIntervalSec,
        distanceUnit: distanceUnit ?? this.distanceUnit,
        maxRadiusKm: maxRadiusKm ?? this.maxRadiusKm,
        showSlotLabels: showSlotLabels ?? this.showSlotLabels,
      );
}

class SettingsStore {
  static const _kDemoMode = 'sp_demo_mode';
  static const _kDarkMode = 'sp_dark_mode';
  static const _kManualEnabled = 'sp_manual_enabled';
  static const _kManualLat = 'sp_manual_lat';
  static const _kManualLng = 'sp_manual_lng';
  static const _kApiBaseUrl = 'smartpark_base_url';
  static const _kPollInterval = 'sp_poll_interval_sec';
  static const _kDistanceUnit = 'sp_distance_unit';
  static const _kMaxRadiusKm = 'sp_max_radius_km';
  static const _kShowSlotLabels = 'sp_show_slot_labels';

  Future<AppSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    final unitRaw = prefs.getString(_kDistanceUnit);
    final pollRaw = prefs.getInt(_kPollInterval) ?? kDefaultPollIntervalSec;
    return AppSettings(
      demoMode: prefs.getBool(_kDemoMode) ?? false,
      darkMode: prefs.getBool(_kDarkMode) ?? false,
      manualCoordsEnabled: prefs.getBool(_kManualEnabled) ?? false,
      manualLat: prefs.getDouble(_kManualLat) ?? kDefaultManualLat,
      manualLng: prefs.getDouble(_kManualLng) ?? kDefaultManualLng,
      apiBaseUrl: prefs.getString(_kApiBaseUrl) ?? kDefaultRenderBaseUrl,
      pollIntervalSec:
          kPollIntervalOptions.contains(pollRaw) ? pollRaw : kDefaultPollIntervalSec,
      distanceUnit: unitRaw == 'mi' ? DistanceUnit.mi : DistanceUnit.km,
      maxRadiusKm: (prefs.getDouble(_kMaxRadiusKm) ?? kDefaultMaxRadiusKm)
          .clamp(1.0, 25.0),
      showSlotLabels: prefs.getBool(_kShowSlotLabels) ?? false,
    );
  }

  Future<void> save(AppSettings s) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kDemoMode, s.demoMode);
    await prefs.setBool(_kDarkMode, s.darkMode);
    await prefs.setBool(_kManualEnabled, s.manualCoordsEnabled);
    await prefs.setDouble(_kManualLat, s.manualLat);
    await prefs.setDouble(_kManualLng, s.manualLng);
    await prefs.setString(_kApiBaseUrl, s.apiBaseUrl.trim());
    await prefs.setInt(_kPollInterval, s.pollIntervalSec);
    await prefs.setString(_kDistanceUnit, s.distanceUnit == DistanceUnit.mi ? 'mi' : 'km');
    await prefs.setDouble(_kMaxRadiusKm, s.maxRadiusKm);
    await prefs.setBool(_kShowSlotLabels, s.showSlotLabels);
  }

  Future<AppSettings> reset() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kDemoMode);
    await prefs.remove(_kDarkMode);
    await prefs.remove(_kManualEnabled);
    await prefs.remove(_kManualLat);
    await prefs.remove(_kManualLng);
    await prefs.remove(_kApiBaseUrl);
    await prefs.remove(_kPollInterval);
    await prefs.remove(_kDistanceUnit);
    await prefs.remove(_kMaxRadiusKm);
    await prefs.remove(_kShowSlotLabels);
    return AppSettings.defaults;
  }
}
