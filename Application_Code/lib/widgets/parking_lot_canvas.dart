import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../models/parking_models.dart';
import '../services/demo_data.dart';
import '../theme/app_theme.dart';

class ParkingLotCanvas extends StatelessWidget {
  final ParkingLot lot;
  final bool showLabels;

  const ParkingLotCanvas({
    super.key,
    required this.lot,
    required this.showLabels,
  });

  List<ParkingSlot> _effectiveSlots() {
    if (lot.slots.isEmpty) {
      return DemoData.buildMockupLayout(occupiedIndices: {});
    }
    return lot.slots;
  }

  @override
  Widget build(BuildContext context) {
    final sp = context.sp;
    final slots = _effectiveSlots();
    final hasCustomAspect = lot.slots.isNotEmpty && lot.boardAspect > 0;
    final aspect = hasCustomAspect ? lot.boardAspect : 0.78;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: sp.tray,
        borderRadius: BorderRadius.circular(24),
        border: sp.cardBorder,
        boxShadow: sp.cardShadow,
      ),
      child: AspectRatio(
        aspectRatio: aspect,
        child: CustomPaint(
          painter: _BayMapPainter(
            slots: slots,
            freeColor: sp.free,
            occupiedColor: sp.occupied,
            inkColor: const Color(0xFF111613),
            showLabels: showLabels,
            isSquareGrid: !hasCustomAspect || lot.boardAspect < 1.0,
          ),
        ),
      ),
    );
  }
}

class _BayMapPainter extends CustomPainter {
  final List<ParkingSlot> slots;
  final Color freeColor;
  final Color occupiedColor;
  final Color inkColor;
  final bool showLabels;
  final bool isSquareGrid;

  const _BayMapPainter({
    required this.slots,
    required this.freeColor,
    required this.occupiedColor,
    required this.inkColor,
    required this.showLabels,
    required this.isSquareGrid,
  });

  @override
  void paint(Canvas canvas, Size size) {
    for (final slot in slots) {
      final cx = slot.posX * size.width;
      final cy = slot.posY * size.height;
      final bayW = math.max(18.0, slot.slotW * size.width);
      // Backend normalizes both w and h to board width (for landscape boards);
      // mockup fallback uses relative height so vertical & horizontal bays match cleanly.
      final bayH = math.max(
        18.0,
        slot.slotH * (isSquareGrid ? size.height : size.width),
      );
      final rad = slot.angleDeg * math.pi / 180.0;

      final paint = Paint()
        ..color = slot.isOccupied ? occupiedColor : freeColor
        ..style = PaintingStyle.fill;

      final rrect = RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset.zero, width: bayW, height: bayH),
        const Radius.circular(10),
      );

      canvas.save();
      canvas.translate(cx, cy);
      canvas.rotate(rad);
      canvas.drawRRect(rrect, paint);

      if (showLabels) {
        canvas.rotate(-rad);
        final tp = TextPainter(
          text: TextSpan(
            text: slot.label,
            style: TextStyle(
              color: inkColor,
              fontSize: math.max(10.0, math.min(bayW, bayH) * 0.30),
              fontWeight: FontWeight.w700,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, Offset(-tp.width / 2, -tp.height / 2));
      }

      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant _BayMapPainter old) {
    if (old.showLabels != showLabels ||
        old.freeColor != freeColor ||
        old.occupiedColor != occupiedColor ||
        old.slots.length != slots.length) {
      return true;
    }
    for (int i = 0; i < slots.length; i++) {
      if (old.slots[i].isOccupied != slots[i].isOccupied ||
          old.slots[i].posX != slots[i].posX ||
          old.slots[i].posY != slots[i].posY ||
          old.slots[i].angleDeg != slots[i].angleDeg) {
        return true;
      }
    }
    return false;
  }
}
