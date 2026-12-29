import 'package:flutter/material.dart';
import '../services/settings_store.dart';
import '../theme/app_theme.dart';

class SettingsSheet extends StatefulWidget {
  final AppSettings initialSettings;
  const SettingsSheet({super.key, required this.initialSettings});

  @override
  State<SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsSheetState extends State<SettingsSheet> {
  late final TextEditingController _urlCtrl;
  late final TextEditingController _latCtrl;
  late final TextEditingController _lngCtrl;
  late bool _autoTrack;
  late bool _useManual;
  late bool _demoMode;
  String? _validationError;

  @override
  void initState() {
    super.initState();
    _urlCtrl = TextEditingController(text: widget.initialSettings.baseUrl);
    _latCtrl = TextEditingController(
      text: widget.initialSettings.manualLat.toStringAsFixed(6),
    );
    _lngCtrl = TextEditingController(
      text: widget.initialSettings.manualLng.toStringAsFixed(6),
    );
    _autoTrack = widget.initialSettings.autoTrackEnabled;
    _useManual = widget.initialSettings.useManualLocation;
    _demoMode = widget.initialSettings.demoMode;
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _latCtrl.dispose();
    _lngCtrl.dispose();
    super.dispose();
  }

  void _saveAndClose() {
    final url = _urlCtrl.text.trim().replaceAll(RegExp(r'/+$'), '');
    if (!_demoMode) {
      final parsedUri = Uri.tryParse(url);
      if (parsedUri == null ||
          (parsedUri.scheme != 'http' && parsedUri.scheme != 'https') ||
          parsedUri.host.isEmpty) {
        setState(() {
          _validationError = 'Enter a valid http:// or https:// Render URL.';
        });
        return;
      }
    }

    double lat = widget.initialSettings.manualLat;
    double lng = widget.initialSettings.manualLng;
    if (_useManual) {
      final parsedLat = double.tryParse(_latCtrl.text.trim());
      final parsedLng = double.tryParse(_lngCtrl.text.trim());
      if (parsedLat == null || parsedLat < -90 || parsedLat > 90) {
        setState(
          () => _validationError = 'Latitude must be between -90 and 90.',
        );
        return;
      }
      if (parsedLng == null || parsedLng < -180 || parsedLng > 180) {
        setState(
          () => _validationError = 'Longitude must be between -180 and 180.',
        );
        return;
      }
      lat = parsedLat;
      lng = parsedLng;
    }

    Navigator.of(context).pop(
      AppSettings(
        baseUrl: url.isEmpty ? widget.initialSettings.baseUrl : url,
        autoTrackEnabled: _autoTrack,
        useManualLocation: _useManual,
        manualLat: lat,
        manualLng: lng,
        demoMode: _demoMode,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return Container(
      decoration: const BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      padding: EdgeInsets.fromLTRB(20, 16, 20, 20 + bottomInset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: AppColors.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Text(
              'Settings',
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _urlCtrl,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'Render API Base URL',
                hintText: 'https://your-service.onrender.com',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Auto-Track Location'),
              subtitle: const Text(
                'Auto-refresh nearby spots as you move (falls back to approximate network coordinates if GPS is off)',
              ),
              value: _autoTrack,
              onChanged: (v) => setState(() => _autoTrack = v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Manual Coordinates Override'),
              subtitle: const Text(
                'Pin fixed latitude/longitude for indoor or emulator testing',
              ),
              value: _useManual,
              onChanged: (v) => setState(() => _useManual = v),
            ),
            if (_useManual) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _latCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        signed: true,
                        decimal: true,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Latitude',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _lngCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        signed: true,
                        decimal: true,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Longitude',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ),
            ],
            const Divider(height: 24),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Demo Preview Mode'),
              subtitle: const Text(
                'Show simulated lots around your active coordinates while backend is offline',
              ),
              value: _demoMode,
              onChanged: (v) => setState(() => _demoMode = v),
            ),
            if (_validationError != null) ...[
              const SizedBox(height: 10),
              Text(
                _validationError!,
                style: const TextStyle(color: AppColors.occupied),
              ),
            ],
            const SizedBox(height: 18),
            FilledButton(
              onPressed: _saveAndClose,
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              child: const Text('Save & Apply'),
            ),
          ],
        ),
      ),
    );
  }
}
