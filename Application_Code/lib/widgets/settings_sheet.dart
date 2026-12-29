import 'package:flutter/material.dart';
import '../services/settings_store.dart';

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
  late bool _useManual;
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
    _useManual = widget.initialSettings.useManualLocation;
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
    final parsedUri = Uri.tryParse(url);
    if (parsedUri == null ||
        (parsedUri.scheme != 'http' && parsedUri.scheme != 'https') ||
        parsedUri.host.isEmpty) {
      setState(() {
        _validationError = 'Enter a valid http:// or https:// Render URL.';
      });
      return;
    }

    double lat = widget.initialSettings.manualLat;
    double lng = widget.initialSettings.manualLng;
    if (_useManual) {
      final parsedLat = double.tryParse(_latCtrl.text.trim());
      final parsedLng = double.tryParse(_lngCtrl.text.trim());
      if (parsedLat == null || parsedLat < -90 || parsedLat > 90) {
        setState(() => _validationError = 'Latitude must be between -90 and 90.');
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
        baseUrl: url,
        useManualLocation: _useManual,
        manualLat: lat,
        manualLng: lng,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + bottomInset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Connection & Location Settings',
              style: Theme.of(context).textTheme.titleLarge,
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
              title: const Text('Use Manual Test Coordinates'),
              subtitle: const Text('Override device GPS for indoor/emulator testing'),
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
            if (_validationError != null) ...[
              const SizedBox(height: 12),
              Text(
                _validationError!,
                style: const TextStyle(color: Colors.redAccent),
              ),
            ],
            const SizedBox(height: 20),
            FilledButton(
              onPressed: _saveAndClose,
              child: const Text('Save & Apply'),
            ),
          ],
        ),
      ),
    );
  }
}
