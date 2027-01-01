import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/parking_models.dart';
import '../theme/app_theme.dart';
import '../widgets/parking_lot_canvas.dart';

class LotDetailScreen extends StatelessWidget {
  final ParkingLot lot;
  final DistanceUnit distanceUnit;
  final double? userLat;
  final double? userLng;
  final bool showSlotLabels;
  final VoidCallback? onBack;

  const LotDetailScreen({
    super.key,
    required this.lot,
    required this.distanceUnit,
    required this.userLat,
    required this.userLng,
    required this.showSlotLabels,
    this.onBack,
  });

  Future<void> _openDirections() async {
    final uri = Uri.parse(
      'https://www.google.com/maps/dir/?api=1'
      '&destination=${lot.latitude},${lot.longitude}&travelmode=driving',
    );
    var launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched) {
      await launchUrl(uri, mode: LaunchMode.platformDefault);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sp = context.sp;
    final distanceLabel = formatDistance(
      lot.distanceFromMeters(userLat, userLng),
      distanceUnit,
    );

    return ListView(
      padding: EdgeInsets.fromLTRB(20, 20, 20, onBack != null ? 110 : 28),
      children: [
        Row(
          children: [
            if (onBack != null) ...[
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onBack,
                child: Padding(
                  padding: const EdgeInsets.only(right: 10, top: 4, bottom: 4),
                  child: Icon(
                    Icons.arrow_back_ios_new_rounded,
                    size: 20,
                    color: sp.ink,
                  ),
                ),
              ),
            ],
            Expanded(
              child: Text(
                lot.deviceId,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 30,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.6,
                  color: sp.ink,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _openDirections,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                lot.location,
                style: TextStyle(
                  fontSize: 15,
                  color: sp.mutedInk,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                distanceLabel,
                style: TextStyle(
                  fontSize: 14,
                  color: sp.mutedInk,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 22),
        Row(
          children: [
            _SummarySquare(color: sp.occupied, count: lot.occupiedCount),
            const SizedBox(width: 22),
            _SummarySquare(color: sp.free, count: lot.freeCount),
          ],
        ),
        const SizedBox(height: 22),
        ParkingLotCanvas(
          lot: lot,
          showLabels: showSlotLabels,
        ),
      ],
    );
  }
}

class _SummarySquare extends StatelessWidget {
  final Color color;
  final int count;

  const _SummarySquare({required this.color, required this.count});

  @override
  Widget build(BuildContext context) {
    final sp = context.sp;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 24,
          height: 24,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(7),
          ),
        ),
        const SizedBox(width: 10),
        Text(
          '$count',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w800,
            color: sp.ink,
          ),
        ),
      ],
    );
  }
}
