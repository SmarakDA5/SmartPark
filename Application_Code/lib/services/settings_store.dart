import 'package:shared_preferences/shared_preferences.dart';
import '../config.dart';

class AppSettings {
  final String baseUrl;
  final bool useManualLocation;
  final double manualLat;
  final double manualLng;

  const AppSettings({
    required this.baseUrl,
    required this.useManualLocation,
    required this.manualLat,
    required this.manualLng,
  });

  static const AppSettings defaults = AppSettings(
    baseUrl: kDefaultRenderBaseUrl,
    useManualLocation: false,
    manualLat: kDefaultManualLat,
    manualLng: kDefaultManualLng,
  );
}

class SettingsStore {
  static const _kBaseUrl = 'smartpark_base_url';
  static const _kUseManual = 'smartpark_use_manual_loc';
  static const _kManualLat = 'smartpark_manual_lat';
  static const _kManualLng = 'smartpark_manual_lng';

  Future<AppSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    return AppSettings(
      baseUrl: prefs.getString(_kBaseUrl) ?? kDefaultRenderBaseUrl,
      useManualLocation: prefs.getBool(_kUseManual) ?? false,
      manualLat: prefs.getDouble(_kManualLat) ?? kDefaultManualLat,
      manualLng: prefs.getDouble(_kManualLng) ?? kDefaultManualLng,
    );
  }

  Future<void> save(AppSettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kBaseUrl, settings.baseUrl.trim());
    await prefs.setBool(_kUseManual, settings.useManualLocation);
    await prefs.setDouble(_kManualLat, settings.manualLat);
    await prefs.setDouble(_kManualLng, settings.manualLng);
  }
}
