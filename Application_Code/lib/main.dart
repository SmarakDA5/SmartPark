import 'package:flutter/material.dart';
import 'screens/nearby_lots_screen.dart';
import 'services/location_service.dart';
import 'services/settings_store.dart';
import 'theme/app_theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SmartParkApp());
}

class SmartParkApp extends StatelessWidget {
  const SmartParkApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SmartPark',
      debugShowCheckedModeBanner: false,
      theme: buildSmartParkTheme(),
      home: NearbyLotsScreen(
        settingsStore: SettingsStore(),
        locationService: LocationService(),
      ),
    );
  }
}
