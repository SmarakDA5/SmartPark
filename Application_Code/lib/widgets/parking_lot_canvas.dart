import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../models/parking_models.dart';

class ParkingLotCanvas extends StatelessWidget {
  final ParkingLot lot;
  final int? selectedSlotIndex;
  final ValueChanged<ParkingSlot?>? onSlotSelected;

  const ParkingLotCanvas({
    super.key,
    required this.lot,
    this.selectedSlotIndex,
    this.onSlotSelected,
  });

  ParkingSlot? _hitTestSlot(Offset tapPos, Size size) {
    for (final slot in lot.slots.reversed) {
      final cx = slot.posX * size.width;
      final cy = slot.posY * size.height;
      final halfW = (slot.slotW * size.width) / 2.0;
      final halfH = (slot.slotH * size.width) / 2.0;
      final rad = slot.angleDeg * math.pi / 180.0;

      final dx = tapPos.dx - cx;
      final dy = tapPos.dy - cy;
      final cosA = math.cos(-rad);
      final sinA = math.sin(-rad);
      final localX = dx * cosA - dy * sinA;
      final localY = dx * sinA + dy * cosA;

      if (localX.abs() <= halfW && localY.abs() <= halfH) {
        return slot;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return InteractiveViewer(
      minScale: 1.0,
      maxScale: 3.5,
      child: AspectRatio(
        aspectRatio: lot.boardAspect > 0 ? lot.boardAspect : 1.5,
        child: Container(
          decoration: BoxDecoration(
            color: const Color(0xFF161B22),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.white24),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(13),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final canvasSize = Size(
                  constraints.maxWidth,
                  constraints.maxHeight,
                );
                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: onSlotSelected == null
                      ? null
                      : (details) {
                          final hit = _hitTestSlot(
                            details.localPosition,
                            canvasSize,
                          );
                          onSlotSelected!(hit);
                        },
                  child: CustomPaint(
                    size: canvasSize,
                    painter: _ParkingLotPainter(
                      lot: lot,
                      selectedSlotIndex: selectedSlotIndex,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _ParkingLotPainter extends CustomPainter {
  final ParkingLot lot;
  final int? selectedSlotIndex;

  _ParkingLotPainter({
    required this.lot,
    required this.selectedSlotIndex,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // Subtle road/lot grid reference lines
    final gridPaint = Paint()
      ..color = const Color.fromRGBO(255, 255, 255, 0.04)
      ..strokeWidth = 1.0;
    for (int i = 1; i < 6; i++) {
      final x = size.width * (i / 6.0);
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), gridPaint);
    }
    for (int j = 1; j < 4; j++) {
      final y = size.height * (j / 4.0);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    final dim = lot.camOnline ? 1.0 : 0.4;

    for (final slot in lot.slots) {
      final cx = slot.posX * size.width;
      final cy = slot.posY * size.height;
      final bayW = slot.slotW * size.width;
      final bayH = slot.slotH * size.width; // Normalized to board width
      final rad = slot.angleDeg * math.pi / 180.0;
      final isSelected = selectedSlotIndex == slot.slotIndex;

      final fillColor = slot.isOccupied
          ? Color.fromRGBO(229, 57, 53, (isSelected ? 0.45 : 0.28) * dim)
          : Color.fromRGBO(67, 160, 71, (isSelected ? 0.45 : 0.28) * dim);

      final strokeColor = isSelected
          ? Color.fromRGBO(255, 255, 255, dim)
          : (slot.isOccupied
              ? Color.fromRGBO(229, 57, 53, 0.95 * dim)
              : Color.fromRGBO(67, 160, 71, 0.95 * dim));

      final fillPaint = Paint()
        ..color = fillColor
        ..style = PaintingStyle.fill;

      final strokePaint = Paint()
        ..color = strokeColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = isSelected ? 3.0 : 2.0;

      final rrect = RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset.zero, width: bayW, height: bayH),
        const Radius.circular(6),
      );

      canvas.save();
      canvas.translate(cx, cy);
      canvas.rotate(rad);

      canvas.drawRRect(rrect, fillPaint);
      canvas.drawRRect(rrect, strokePaint);

      // Keep bay label upright regardless of bay rotation
      canvas.rotate(-rad);
      final tp = TextPainter(
        text: TextSpan(
          text: slot.label,
          style: TextStyle(
            color: Color.fromRGBO(255, 255, 255, dim),
            fontSize: math.max(10.0, math.min(bayW, bayH) * 0.30),
            fontWeight: FontWeight.w700,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(-tp.width / 2, -tp.height / 2));

      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant _ParkingLotPainter old) =>
      old.lot.updatedAt != lot.updatedAt ||
      old.lot.camOnline != lot.camOnline ||
      old.lot.occupiedCount != lot.occupiedCount ||
      old.lot.slots.length != lot.slots.length ||
      old.selectedSlotIndex != selectedSlotIndex;
}
