import 'package:flutter/material.dart';
import '../config.dart';
import '../models/parking_models.dart';
import '../services/parking_api.dart';
import '../services/settings_store.dart';
import '../theme/app_theme.dart';
import '../widgets/segmented_pill.dart';

class SettingsScreen extends StatefulWidget {
  final AppSettings settings;
  final ValueChanged<AppSettings> onChanged;
  final Future<void> Function() onForceRefresh;
  final Future<ResolvedLocation?> Function() onUseCurrentGps;
  final Future<PingResult> Function(String url) onTestPing;
  final Future<void> Function() onResetAll;

  const SettingsScreen({
    super.key,
    required this.settings,
    required this.onChanged,
    required this.onForceRefresh,
    required this.onUseCurrentGps,
    required this.onTestPing,
    required this.onResetAll,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController _latCtrl;
  late final TextEditingController _lngCtrl;
  late final TextEditingController _urlCtrl;

  String? _coordMessage;
  String? _pingStatus;
  bool _pinging = false;
  bool _fetchingGps = false;

  @override
  void initState() {
    super.initState();
    _latCtrl = TextEditingController(
      text: widget.settings.manualLat.toStringAsFixed(6),
    );
    _lngCtrl = TextEditingController(
      text: widget.settings.manualLng.toStringAsFixed(6),
    );
    _urlCtrl = TextEditingController(text: widget.settings.apiBaseUrl);
  }

  @override
  void didUpdateWidget(covariant SettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.settings.apiBaseUrl != widget.settings.apiBaseUrl &&
        _urlCtrl.text.trim() != widget.settings.apiBaseUrl) {
      _urlCtrl.text = widget.settings.apiBaseUrl;
    }
    if (oldWidget.settings.manualLat != widget.settings.manualLat) {
      _latCtrl.text = widget.settings.manualLat.toStringAsFixed(6);
    }
    if (oldWidget.settings.manualLng != widget.settings.manualLng) {
      _lngCtrl.text = widget.settings.manualLng.toStringAsFixed(6);
    }
  }

  @override
  void dispose() {
    _latCtrl.dispose();
    _lngCtrl.dispose();
    _urlCtrl.dispose();
    super.dispose();
  }

  void _applyCoords() {
    final lat = double.tryParse(_latCtrl.text.trim());
    final lng = double.tryParse(_lngCtrl.text.trim());
    if (lat == null || lat < -90 || lat > 90) {
      setState(() => _coordMessage = 'Latitude must be between -90 and 90.');
      return;
    }
    if (lng == null || lng < -180 || lng > 180) {
      setState(() => _coordMessage = 'Longitude must be between -180 and 180.');
      return;
    }
    setState(() => _coordMessage = 'Applied.');
    widget.onChanged(
      widget.settings.copyWith(
        manualCoordsEnabled: true,
        manualLat: lat,
        manualLng: lng,
      ),
    );
  }

  void _resetCoords() {
    _latCtrl.text = kDefaultManualLat.toStringAsFixed(6);
    _lngCtrl.text = kDefaultManualLng.toStringAsFixed(6);
    setState(() => _coordMessage = 'Reset to default coordinates.');
    widget.onChanged(
      widget.settings.copyWith(
        manualLat: kDefaultManualLat,
        manualLng: kDefaultManualLng,
      ),
    );
  }

  Future<void> _useCurrentGps() async {
    setState(() {
      _fetchingGps = true;
      _coordMessage = null;
    });
    final loc = await widget.onUseCurrentGps();
    if (!mounted) return;
    setState(() => _fetchingGps = false);
    if (loc != null) {
      _latCtrl.text = loc.latitude.toStringAsFixed(6);
      _lngCtrl.text = loc.longitude.toStringAsFixed(6);
      setState(() => _coordMessage = 'Loaded current coordinates.');
      widget.onChanged(
        widget.settings.copyWith(
          manualLat: loc.latitude,
          manualLng: loc.longitude,
        ),
      );
    } else {
      setState(() => _coordMessage = 'Location unavailable.');
    }
  }

  Future<void> _testPing() async {
    final cleanUrl = _urlCtrl.text.trim().replaceAll(RegExp(r'/+$'), '');
    if (cleanUrl != widget.settings.apiBaseUrl) {
      widget.onChanged(widget.settings.copyWith(apiBaseUrl: cleanUrl));
    }
    setState(() {
      _pinging = true;
      _pingStatus = null;
    });
    final res = await widget.onTestPing(cleanUrl);
    if (!mounted) return;
    setState(() {
      _pinging = false;
      _pingStatus = res.message;
    });
  }

  @override
  Widget build(BuildContext context) {
    final sp = context.sp;
    final s = widget.settings;

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 120),
      children: [
        Text(
          'Settings',
          style: TextStyle(
            fontSize: 32,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.8,
            color: sp.ink,
          ),
        ),
        const SizedBox(height: 18),
        _SettingsTray(
          title: 'Mode & Appearance',
          children: [
            _SwitchRow(
              title: 'Demo Mode',
              subtitle: 'Offline mock lots with live bay flips',
              value: s.demoMode,
              onChanged: (v) => widget.onChanged(s.copyWith(demoMode: v)),
            ),
            const SizedBox(height: 10),
            _SwitchRow(
              title: 'Dark Mode',
              subtitle: 'Paired low-glare forest surface palette',
              value: s.darkMode,
              onChanged: (v) => widget.onChanged(s.copyWith(darkMode: v)),
            ),
            const SizedBox(height: 10),
            _SwitchRow(
              title: 'Show Bay Labels (S0\u2013S7)',
              subtitle: 'Display bay identifiers inside rectangles',
              value: s.showSlotLabels,
              onChanged: (v) => widget.onChanged(s.copyWith(showSlotLabels: v)),
            ),
          ],
        ),
        const SizedBox(height: 16),
        _SettingsTray(
          title: 'Location & Coordinate Override',
          children: [
            _SwitchRow(
              title: 'Manual Coordinate Override',
              subtitle: 'Override GPS for testing or PC use',
              value: s.manualCoordsEnabled,
              onChanged: (v) =>
                  widget.onChanged(s.copyWith(manualCoordsEnabled: v)),
            ),
            if (s.manualCoordsEnabled) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: _FieldBox(
                      controller: _latCtrl,
                      label: 'Latitude',
                      keyboardType: const TextInputType.numberWithOptions(
                        signed: true,
                        decimal: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _FieldBox(
                      controller: _lngCtrl,
                      label: 'Longitude',
                      keyboardType: const TextInputType.numberWithOptions(
                        signed: true,
                        decimal: true,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _ActionPill(label: 'Apply', onTap: _applyCoords, primary: true),
                  _ActionPill(
                    label: _fetchingGps ? 'Locating...' : 'Use Current GPS',
                    onTap: _fetchingGps ? null : _useCurrentGps,
                  ),
                  _ActionPill(label: 'Reset', onTap: _resetCoords),
                ],
              ),
              if (_coordMessage != null) ...[
                const SizedBox(height: 8),
                Text(
                  _coordMessage!,
                  style: TextStyle(fontSize: 12.5, color: sp.mutedInk),
                ),
              ],
            ],
          ],
        ),
        const SizedBox(height: 16),
        _SettingsTray(
          title: 'Filters & Units',
          children: [
            Text(
              'Distance Unit',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: sp.ink,
              ),
            ),
            const SizedBox(height: 8),
            SegmentedPill<DistanceUnit>(
              items: const [
                (DistanceUnit.km, 'km'),
                (DistanceUnit.mi, 'mi'),
              ],
              selected: s.distanceUnit,
              onChanged: (v) => widget.onChanged(s.copyWith(distanceUnit: v)),
            ),
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Max Radius',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: sp.ink,
                  ),
                ),
                Text(
                  s.distanceUnit == DistanceUnit.mi
                      ? '${(s.maxRadiusKm * 0.621371).toStringAsFixed(1)} mi'
                      : '${s.maxRadiusKm.toStringAsFixed(0)} km',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: sp.mutedInk,
                  ),
                ),
              ],
            ),
            Slider(
              value: s.maxRadiusKm.clamp(1.0, 25.0),
              min: 1.0,
              max: 25.0,
              divisions: 24,
              activeColor: sp.ink,
              inactiveColor: sp.mutedInk.withAlpha(70),
              onChanged: (v) => widget.onChanged(s.copyWith(maxRadiusKm: v)),
            ),
            Text(
              'Applied by Closest and Most Free. Bypassed by Limitless.',
              style: TextStyle(fontSize: 12, color: sp.mutedInk),
            ),
          ],
        ),
        const SizedBox(height: 16),
        _SettingsTray(
          title: 'Connection & Sync',
          children: [
            Text(
              'Refresh Interval',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: sp.ink,
              ),
            ),
            const SizedBox(height: 8),
            SegmentedPill<int>(
              items: const [
                (2, '2s'),
                (5, '5s'),
                (10, '10s'),
              ],
              selected: s.pollIntervalSec,
              onChanged: (v) =>
                  widget.onChanged(s.copyWith(pollIntervalSec: v)),
            ),
            const SizedBox(height: 14),
            _FieldBox(
              controller: _urlCtrl,
              label: 'API Endpoint URL',
              keyboardType: TextInputType.url,
              onSubmitted: (val) => widget.onChanged(
                s.copyWith(apiBaseUrl: val.trim().replaceAll(RegExp(r'/+$'), '')),
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _ActionPill(
                  label: _pinging ? 'Pinging...' : 'Test Ping',
                  onTap: _pinging ? null : _testPing,
                  primary: true,
                ),
                _ActionPill(
                  label: 'Force Refresh Now',
                  onTap: () {
                    final clean =
                        _urlCtrl.text.trim().replaceAll(RegExp(r'/+$'), '');
                    if (clean != s.apiBaseUrl) {
                      widget.onChanged(s.copyWith(apiBaseUrl: clean));
                    }
                    widget.onForceRefresh();
                  },
                ),
              ],
            ),
            if (_pingStatus != null) ...[
              const SizedBox(height: 8),
              Text(
                _pingStatus!,
                style: TextStyle(fontSize: 12.5, color: sp.mutedInk),
              ),
            ],
            const SizedBox(height: 14),
            _ActionPill(
              label: 'Reset All Settings',
              onTap: () => widget.onResetAll(),
            ),
          ],
        ),
        const SizedBox(height: 18),
        Text(
          'SmartPark v$kAppVersion',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12.5, color: sp.mutedInk),
        ),
      ],
    );
  }
}

class _SettingsTray extends StatelessWidget {
  final String title;
  final List<Widget> children;

  const _SettingsTray({required this.title, required this.children});

  @override
  Widget build(BuildContext context) {
    final sp = context.sp;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: sp.tray,
        borderRadius: BorderRadius.circular(22),
        border: sp.cardBorder,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 10),
            child: Text(
              title,
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w700,
                color: sp.ink,
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: sp.card,
              borderRadius: BorderRadius.circular(16),
              boxShadow: sp.cardShadow,
              border: sp.cardBorder,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ],
      ),
    );
  }
}

class _SwitchRow extends StatelessWidget {
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  const _SwitchRow({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final sp = context.sp;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                  color: sp.ink,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: TextStyle(fontSize: 12, color: sp.mutedInk),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Switch.adaptive(
          value: value,
          activeTrackColor: sp.free,
          activeThumbColor: const Color(0xFF111613),
          onChanged: onChanged,
        ),
      ],
    );
  }
}

class _FieldBox extends StatelessWidget {
  final TextEditingController controller;
  final String label;
  final TextInputType keyboardType;
  final ValueChanged<String>? onSubmitted;

  const _FieldBox({
    required this.controller,
    required this.label,
    required this.keyboardType,
    this.onSubmitted,
  });

  @override
  Widget build(BuildContext context) {
    final sp = context.sp;
    return TextField(
      controller: controller,
      keyboardType: keyboardType,
      onSubmitted: onSubmitted,
      style: TextStyle(fontSize: 13.5, color: sp.ink),
      decoration: InputDecoration(
        labelText: label,
        labelStyle: TextStyle(color: sp.mutedInk, fontSize: 12.5),
        filled: true,
        fillColor: sp.tray,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
      ),
    );
  }
}

class _ActionPill extends StatelessWidget {
  final String label;
  final VoidCallback? onTap;
  final bool primary;

  const _ActionPill({
    required this.label,
    required this.onTap,
    this.primary = false,
  });

  @override
  Widget build(BuildContext context) {
    final sp = context.sp;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          color: primary ? sp.free : sp.tray,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: primary ? const Color(0xFF111613) : sp.ink,
          ),
        ),
      ),
    );
  }
}
