import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../models/parking_models.dart';
import '../theme/app_theme.dart';

class ParkingLotCanvas extends StatefulWidget {
  final ParkingLot lot;
  final int? selectedSlotIndex;
  final ValueChanged<ParkingSlot?>? onSlotSelected;

  const ParkingLotCanvas({
    super.key,
    required this.lot,
    this.selectedSlotIndex,
    this.onSlotSelected,
  });

  @override
  State<ParkingLotCanvas> createState() => _ParkingLotCanvasState();
}

class _ParkingLotCanvasState extends State<ParkingLotCanvas> {
  final TransformationController _transformCtrl = TransformationController();
  bool _isZoomed = false;

  @override
  void initState() {
    super.initState();
    _transformCtrl.addListener(_handleZoomChanged);
  }

  @override
  void dispose() {
    _transformCtrl.removeListener(_handleZoomChanged);
    _transformCtrl.dispose();
    super.dispose();
  }

  void _handleZoomChanged() {
    final scale = _transformCtrl.value.getMaxScaleOnAxis();
    final zoomed = scale > 1.05;
    if (zoomed != _isZoomed && mounted) {
      setState(() => _isZoomed = zoomed);
    }
  }

  void _resetZoom() {
    _transformCtrl.value = Matrix4.identity();
  }

  ParkingSlot? _hitTestSlot(Offset tapPos, Size size) {
    const touchPad = 6.0;
    for (final slot in widget.lot.slots.reversed) {
      final cx = slot.posX * size.width;
      final cy = slot.posY * size.height;
      final halfW = (slot.slotW * size.width) / 2.0 + touchPad;
      final halfH = (slot.slotH * size.width) / 2.0 + touchPad;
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
    final aspect = widget.lot.boardAspect > 0 ? widget.lot.boardAspect : 1.5;

    return Stack(
      children: [
        AspectRatio(
          aspectRatio: aspect,
          child: Container(
            decoration: BoxDecoration(
              color: const Color(0xFF11161D),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.border, width: 1.2),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(15),
              child: InteractiveViewer(
                transformationController: _transformCtrl,
                minScale: 1.0,
                maxScale: 3.5,
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final canvasSize = Size(
                      constraints.maxWidth,
                      constraints.maxHeight,
                    );
                    return GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapUp: widget.onSlotSelected == null
                          ? null
                          : (details) {
                              final hit = _hitTestSlot(
                                details.localPosition,
                                canvasSize,
                              );
                              widget.onSlotSelected!(hit);
                            },
                      child: CustomPaint(
                        size: canvasSize,
                        painter: _ParkingLotPainter(
                          lot: widget.lot,
                          selectedSlotIndex: widget.selectedSlotIndex,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
        if (_isZoomed)
          Positioned(
            right: 10,
            bottom: 10,
            child: Material(
              color: const Color.fromRGBO(13, 17, 23, 0.85),
              borderRadius: BorderRadius.circular(20),
              child: InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: _resetZoom,
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.zoom_out_map, size: 14, color: Colors.white),
                      SizedBox(width: 4),
                      Text(
                        'Reset',
                        style: TextStyle(fontSize: 11, color: Colors.white),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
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
    // Subtle reference grid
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

    // Center drive-lane dashed hint
    final lanePaint = Paint()
      ..color = const Color.fromRGBO(255, 255, 255, 0.09)
      ..strokeWidth = 1.5;
    final midY = size.height * 0.5;
    for (double x = 16; x < size.width - 16; x += 22) {
      canvas.drawLine(
        Offset(x, midY),
        Offset(math.min(x + 12, size.width - 16), midY),
        lanePaint,
      );
    }

    final dim = lot.camOnline ? 1.0 : 0.4;

    for (final slot in lot.slots) {
      final cx = slot.posX * size.width;
      final cy = slot.posY * size.height;
      final bayW = math.max(18.0, slot.slotW * size.width);
      final bayH = math.max(18.0, slot.slotH * size.width);
      final rad = slot.angleDeg * math.pi / 180.0;
      final isSelected = selectedSlotIndex == slot.slotIndex;

      final fillColor = slot.isOccupied
          ? Color.fromRGBO(255, 82, 82, (isSelected ? 0.36 : 0.22) * dim)
          : Color.fromRGBO(0, 200, 83, (isSelected ? 0.36 : 0.22) * dim);

      final strokeColor = isSelected
          ? Color.fromRGBO(255, 255, 255, dim)
          : (slot.isOccupied
              ? Color.fromRGBO(255, 82, 82, 0.92 * dim)
              : Color.fromRGBO(0, 200, 83, 0.92 * dim));

      final rrect = RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset.zero, width: bayW, height: bayH),
        const Radius.circular(7),
      );

      canvas.save();
      canvas.translate(cx, cy);
      canvas.rotate(rad);

      canvas.drawRRect(
        rrect,
        Paint()
          ..color = fillColor
          ..style = PaintingStyle.fill,
      );
      canvas.drawRRect(
        rrect,
        Paint()
          ..color = strokeColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = isSelected ? 2.8 : 1.8,
      );

      // Minimalist top-down car silhouette inside occupied bays
      if (slot.isOccupied) {
        final carW = bayW * 0.62;
        final carH = bayH * 0.70;
        final carBody = RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset.zero, width: carW, height: carH),
          Radius.circular(math.min(carW, carH) * 0.28),
        );
        canvas.drawRRect(
          carBody,
          Paint()
            ..color = Color.fromRGBO(255, 82, 82, 0.32 * dim)
            ..style = PaintingStyle.fill,
        );
        final windshield = RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(0, -carH * 0.16),
            width: carW * 0.74,
            height: carH * 0.18,
          ),
          const Radius.circular(3),
        );
        canvas.drawRRect(
          windshield,
          Paint()
            ..color = Color.fromRGBO(255, 255, 255, 0.22 * dim)
            ..style = PaintingStyle.fill,
        );
      }

      // Upright slot label pill
      canvas.rotate(-rad);
      final tp = TextPainter(
        text: TextSpan(
          text: slot.label,
          style: TextStyle(
            color: Color.fromRGBO(255, 255, 255, dim),
            fontSize: math.max(10.0, math.min(bayW, bayH) * 0.28),
            fontWeight: FontWeight.w700,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();

      final pill = RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset.zero,
          width: tp.width + 8,
          height: tp.height + 4,
        ),
        const Radius.circular(5),
      );
      canvas.drawRRect(
        pill,
        Paint()..color = Color.fromRGBO(13, 17, 23, 0.72 * dim),
      );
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
