import 'package:flutter/material.dart';
import '../models/parking_models.dart';
import '../theme/app_theme.dart';
import '../widgets/segmented_pill.dart';

class HomeScreen extends StatelessWidget {
  final List<ParkingLot> lots;
  final LotFilterMode filterMode;
  final DistanceUnit distanceUnit;
  final double? userLat;
  final double? userLng;
  final bool loading;
  final String? error;
  final String? selectedDeviceId;
  final ValueChanged<LotFilterMode> onFilterChanged;
  final ValueChanged<ParkingLot> onLotSelected;
  final Future<void> Function() onRefresh;

  const HomeScreen({
    super.key,
    required this.lots,
    required this.filterMode,
    required this.distanceUnit,
    required this.userLat,
    required this.userLng,
    required this.loading,
    required this.error,
    required this.selectedDeviceId,
    required this.onFilterChanged,
    required this.onLotSelected,
    required this.onRefresh,
  });

  @override
  Widget build(BuildContext context) {
    final sp = context.sp;

    return RefreshIndicator(
      onRefresh: onRefresh,
      color: sp.ink,
      backgroundColor: sp.card,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 110),
        children: [
          Text(
            'Smartpark',
            style: TextStyle(
              fontSize: 32,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.8,
              color: sp.ink,
            ),
          ),
          const SizedBox(height: 18),
          SegmentedPill<LotFilterMode>(
            items: const [
              (LotFilterMode.closest, 'Closest'),
              (LotFilterMode.mostFree, 'Most Free'),
              (LotFilterMode.limitless, 'Limitless'),
            ],
            selected: filterMode,
            onChanged: onFilterChanged,
          ),
          const SizedBox(height: 22),
          Text(
            'Parking Lots',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: sp.ink,
            ),
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: sp.tray,
              borderRadius: BorderRadius.circular(22),
              border: sp.cardBorder,
            ),
            child: _buildTrayBody(context),
          ),
        ],
      ),
    );
  }

  Widget _buildTrayBody(BuildContext context) {
    final sp = context.sp;

    if (loading && lots.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 36),
        child: Center(
          child: CircularProgressIndicator(
            color: sp.mutedInk,
            strokeWidth: 2.5,
          ),
        ),
      );
    }

    if (error != null && lots.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 8),
        child: Text(
          error!,
          textAlign: TextAlign.center,
          style: TextStyle(color: sp.mutedInk, fontSize: 14),
        ),
      );
    }

    if (lots.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 8),
        child: Text(
          'No parking lots in range.',
          textAlign: TextAlign.center,
          style: TextStyle(color: sp.mutedInk, fontSize: 14),
        ),
      );
    }

    return Column(
      children: [
        for (int i = 0; i < lots.length; i++) ...[
          if (i > 0) const SizedBox(height: 12),
          _LotCard(
            lot: lots[i],
            distanceLabel: formatDistance(
              lots[i].distanceFromMeters(userLat, userLng),
              distanceUnit,
            ),
            selected: selectedDeviceId == lots[i].deviceId,
            onTap: () => onLotSelected(lots[i]),
          ),
        ],
      ],
    );
  }
}

class _LotCard extends StatelessWidget {
  final ParkingLot lot;
  final String distanceLabel;
  final bool selected;
  final VoidCallback onTap;

  const _LotCard({
    required this.lot,
    required this.distanceLabel,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final sp = context.sp;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: sp.card,
          borderRadius: BorderRadius.circular(16),
          boxShadow: sp.cardShadow,
          border: selected
              ? Border.all(color: sp.ink.withAlpha(80), width: 1.4)
              : sp.cardBorder,
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    lot.deviceId,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: sp.ink,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${lot.location} \u2022 $distanceLabel',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      color: sp.mutedInk,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                _CountDot(color: sp.free, count: lot.freeCount),
                const SizedBox(height: 6),
                _CountDot(color: sp.occupied, count: lot.occupiedCount),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _CountDot extends StatelessWidget {
  final Color color;
  final int count;

  const _CountDot({required this.color, required this.count});

  @override
  Widget build(BuildContext context) {
    final sp = context.sp;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 6),
        SizedBox(
          width: 18,
          child: Text(
            '$count',
            textAlign: TextAlign.right,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: sp.ink,
            ),
          ),
        ),
      ],
    );
  }
}
