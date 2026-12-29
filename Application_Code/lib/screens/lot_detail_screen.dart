import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/parking_models.dart';
import '../services/parking_api.dart';
import '../theme/app_theme.dart';
import '../widgets/parking_lot_canvas.dart';

class LotDetailScreen extends StatefulWidget {
  final ParkingLot initialLot;
  final ParkingApi api;
  final bool isDemoMode;
  final ValueChanged<ParkingLot>? onLotUpdated;

  const LotDetailScreen({
    super.key,
    required this.initialLot,
    required this.api,
    this.isDemoMode = false,
    this.onLotUpdated,
  });

  @override
  State<LotDetailScreen> createState() => _LotDetailScreenState();
}

class _LotDetailScreenState extends State<LotDetailScreen> {
  late ParkingLot _lot;
  ParkingSlot? _selectedSlot;
  bool _refreshing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // Renders immediately from slots bundled in the nearby search payload
    _lot = widget.initialLot;
  }

  Future<void> _manualRefresh() async {
    if (widget.isDemoMode) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Demo mode active — disable Demo Mode in Settings for live refresh.'),
        ),
      );
      return;
    }

    setState(() {
      _refreshing = true;
      _error = null;
    });

    try {
      final fresh = await widget.api.fetchLotSnapshot(_lot.deviceId);
      if (!mounted) return;
      final updated = _lot.copyWithSnapshot(fresh);
      ParkingSlot? refreshedSelection;
      if (_selectedSlot != null) {
        for (final s in updated.slots) {
          if (s.slotIndex == _selectedSlot!.slotIndex) {
            refreshedSelection = s;
            break;
          }
        }
      }
      setState(() {
        _lot = updated;
        _selectedSlot = refreshedSelection;
      });
      widget.onLotUpdated?.call(updated);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _openNavigation() async {
    final uri = Uri.parse(
      'https://www.google.com/maps/dir/?api=1'
      '&destination=${_lot.latitude},${_lot.longitude}&travelmode=driving',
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

  String _formatDistance() {
    final m = _lot.bestDistanceM;
    if (m == null) return 'Distance unavailable';
    final distStr = m >= 1000 ? '${(m / 1000).toStringAsFixed(2)} km' : '$m m';
    if (_lot.etaSeconds != null) {
      final mins = (_lot.etaSeconds! / 60).ceil();
      return '$distStr • ~$mins min drive';
    }
    return '$distStr (approx.)';
  }

  String _formatUpdatedAgo() {
    final diff = DateTime.now().difference(_lot.updatedAt.toLocal());
    if (diff.inSeconds < 60) return 'Updated just now';
    if (diff.inMinutes < 60) return 'Updated ${diff.inMinutes}m ago';
    if (diff.inHours < 24) return 'Updated ${diff.inHours}h ago';
    return 'Updated ${diff.inDays}d ago';
  }

  @override
  Widget build(BuildContext context) {
    final freeSlots = _lot.freeSlots;

    return Scaffold(
      appBar: AppBar(
        title: Text(_lot.location),
        actions: [
          IconButton(
            tooltip: 'Refresh slot status',
            onPressed: _refreshing ? null : _manualRefresh,
            icon: _refreshing
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
        children: [
          // Top stat cards
          Row(
            children: [
              Expanded(
                child: _StatTile(
                  label: 'Available',
                  value: '${_lot.freeCount}',
                  valueColor: AppColors.free,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _StatTile(
                  label: 'Occupied',
                  value: '${_lot.occupiedCount}',
                  valueColor: AppColors.occupied,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _StatTile(
                  label: 'Camera',
                  value: _lot.camOnline ? 'ONLINE' : 'OFFLINE',
                  valueColor:
                      _lot.camOnline ? AppColors.free : AppColors.textMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            '${_formatDistance()} • ${_formatUpdatedAgo()}',
            style: const TextStyle(color: AppColors.textMuted, fontSize: 13),
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color.fromRGBO(255, 82, 82, 0.12),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppColors.occupied),
              ),
              child: Text(
                _error!,
                style: const TextStyle(color: AppColors.occupied, fontSize: 13),
              ),
            ),
          ],
          const SizedBox(height: 16),
          ParkingLotCanvas(
            lot: _lot,
            selectedSlotIndex: _selectedSlot?.slotIndex,
            onSlotSelected: (slot) => setState(() => _selectedSlot = slot),
          ),
          const SizedBox(height: 12),
          const Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _LegendDot(color: AppColors.free, label: 'Empty'),
              SizedBox(width: 24),
              _LegendDot(color: AppColors.occupied, label: 'Occupied'),
            ],
          ),
          const SizedBox(height: 6),
          const Text(
            'Tap any bay to inspect • Pinch to zoom',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.textMuted, fontSize: 12),
          ),
          if (_selectedSlot != null) ...[
            const SizedBox(height: 14),
            Card(
              child: ListTile(
                leading: CircleAvatar(
                  backgroundColor: _selectedSlot!.isOccupied
                      ? AppColors.occupied
                      : AppColors.free,
                  foregroundColor: Colors.black,
                  child: Text(
                    _selectedSlot!.label,
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
                title: Text(
                  _selectedSlot!.isOccupied
                      ? 'Slot ${_selectedSlot!.label} — Occupied'
                      : 'Slot ${_selectedSlot!.label} — Available',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Text(
                  'Board pos (${_selectedSlot!.posX.toStringAsFixed(2)}, '
                  '${_selectedSlot!.posY.toStringAsFixed(2)}) • '
                  'Angle ${_selectedSlot!.angleDeg.round()}°',
                  style: const TextStyle(color: AppColors.textMuted),
                ),
                trailing: IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => setState(() => _selectedSlot = null),
                ),
              ),
            ),
          ],
          if (freeSlots.isNotEmpty) ...[
            const SizedBox(height: 18),
            const Text(
              'Available Bays',
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: freeSlots.map((slot) {
                final isSelected = _selectedSlot?.slotIndex == slot.slotIndex;
                return ActionChip(
                  avatar: const Icon(
                    Icons.local_parking,
                    size: 16,
                    color: AppColors.free,
                  ),
                  label: Text(slot.label),
                  side: isSelected
                      ? const BorderSide(color: Colors.white, width: 1.5)
                      : const BorderSide(color: AppColors.border),
                  onPressed: () => setState(() => _selectedSlot = slot),
                );
              }).toList(),
            ),
          ],
          const SizedBox(height: 22),
          FilledButton.icon(
            onPressed: _openNavigation,
            icon: const Icon(Icons.directions),
            label: const Text('Navigate to Parking Lot'),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 15),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            'Node ${_lot.deviceId} • '
            '${_lot.latitude.toStringAsFixed(5)}, '
            '${_lot.longitude.toStringAsFixed(5)}',
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.textMuted, fontSize: 12),
          ),
        ],
      ),
    );
  }
}

class _StatTile extends StatelessWidget {
  final String label;
  final String value;
  final Color valueColor;

  const _StatTile({
    required this.label,
    required this.value,
    required this.valueColor,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        children: [
          Text(
            value,
            style: TextStyle(
              color: valueColor,
              fontSize: 18,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: const TextStyle(color: AppColors.textMuted, fontSize: 12),
          ),
        ],
      ),
    );
  }
}

class _LegendDot extends StatelessWidget {
  final Color color;
  final String label;
  const _LegendDot({required this.color, required this.label});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 12,
          height: 12,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(3),
          ),
        ),
        const SizedBox(width: 6),
        Text(label, style: const TextStyle(fontSize: 13)),
      ],
    );
  }
}
