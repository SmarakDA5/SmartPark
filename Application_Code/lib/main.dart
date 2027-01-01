import 'package:flutter/material.dart';
import 'screens/app_shell.dart';
import 'services/location_service.dart';
import 'services/settings_store.dart';
import 'theme/app_theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SmartParkApp());
}

class SmartParkApp extends StatefulWidget {
  const SmartParkApp({super.key});

  @override
  State<SmartParkApp> createState() => _SmartParkAppState();
}

class _SmartParkAppState extends State<SmartParkApp> {
  final SettingsStore _store = SettingsStore();
  final LocationService _locationService = LocationService();
  AppSettings _settings = AppSettings.defaults;

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    final loaded = await _store.load();
    if (!mounted) return;
    setState(() => _settings = loaded);
  }

  Future<void> _updateSettings(AppSettings next) async {
    setState(() => _settings = next);
    await _store.save(next);
  }

  Future<void> _resetAllSettings() async {
    final defaults = await _store.reset();
    if (!mounted) return;
    setState(() => _settings = defaults);
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SmartPark',
      debugShowCheckedModeBanner: false,
      theme: buildSmartParkTheme(darkMode: _settings.darkMode),
      themeAnimationDuration: const Duration(milliseconds: 220),
      home: AppShell(
        settings: _settings,
        onSettingsChanged: _updateSettings,
        onResetAllSettings: _resetAllSettings,
        locationService: _locationService,
      ),
    );
  }
}
