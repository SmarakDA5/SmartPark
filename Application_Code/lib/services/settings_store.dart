import 'package:shared_preferences/shared_preferences.dart';
import '../config.dart';

class AppSettings {
  final String baseUrl;
  final bool autoTrackEnabled;
  final bool useManualLocation;
  final double manualLat;
  final double manualLng;
  final bool demoMode;

  const AppSettings({
    required this.baseUrl,
    required this.autoTrackEnabled,
    required this.useManualLocation,
    required this.manualLat,
    required this.manualLng,
    required this.demoMode,
  });

  static const AppSettings defaults = AppSettings(
    baseUrl: kDefaultRenderBaseUrl,
    autoTrackEnabled: true,
    useManualLocation: false,
    manualLat: kDefaultManualLat,
    manualLng: kDefaultManualLng,
    demoMode: false,
  );

  AppSettings copyWith({
    String? baseUrl,
    bool? autoTrackEnabled,
    bool? useManualLocation,
    double? manualLat,
    double? manualLng,
    bool? demoMode,
  }) =>
      AppSettings(
        baseUrl: baseUrl ?? this.baseUrl,
        autoTrackEnabled: autoTrackEnabled ?? this.autoTrackEnabled,
        useManualLocation: useManualLocation ?? this.useManualLocation,
        manualLat: manualLat ?? this.manualLat,
        manualLng: manualLng ?? this.manualLng,
        demoMode: demoMode ?? this.demoMode,
      );
}

class SettingsStore {
  static const _kBaseUrl = 'smartpark_base_url';
  static const _kAutoTrack = 'smartpark_auto_track';
  static const _kUseManual = 'smartpark_use_manual_loc';
  static const _kManualLat = 'smartpark_manual_lat';
  static const _kManualLng = 'smartpark_manual_lng';
  static const _kDemoMode = 'smartpark_demo_mode';

  Future<AppSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    return AppSettings(
      baseUrl: prefs.getString(_kBaseUrl) ?? kDefaultRenderBaseUrl,
      autoTrackEnabled: prefs.getBool(_kAutoTrack) ?? true,
      useManualLocation: prefs.getBool(_kUseManual) ?? false,
      manualLat: prefs.getDouble(_kManualLat) ?? kDefaultManualLat,
      manualLng: prefs.getDouble(_kManualLng) ?? kDefaultManualLng,
      demoMode: prefs.getBool(_kDemoMode) ?? false,
    );
  }

  Future<void> save(AppSettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kBaseUrl, settings.baseUrl.trim());
    await prefs.setBool(_kAutoTrack, settings.autoTrackEnabled);
    await prefs.setBool(_kUseManual, settings.useManualLocation);
    await prefs.setDouble(_kManualLat, settings.manualLat);
    await prefs.setDouble(_kManualLng, settings.manualLng);
    await prefs.setBool(_kDemoMode, settings.demoMode);
  }
}
