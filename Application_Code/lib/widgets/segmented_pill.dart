import 'package:flutter/material.dart';
import '../theme/app_theme.dart';

class SegmentedPill<T> extends StatelessWidget {
  final List<(T, String)> items;
  final T selected;
  final ValueChanged<T> onChanged;

  const SegmentedPill({
    super.key,
    required this.items,
    required this.selected,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final sp = context.sp;
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: sp.tray,
        borderRadius: BorderRadius.circular(999),
        border: sp.cardBorder,
      ),
      child: Row(
        children: [
          for (final item in items)
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onChanged(item.$1),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOut,
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  decoration: BoxDecoration(
                    color: item.$1 == selected ? sp.card : Colors.transparent,
                    borderRadius: BorderRadius.circular(999),
                    boxShadow: item.$1 == selected ? sp.cardShadow : const [],
                  ),
                  child: Text(
                    item.$2,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: item.$1 == selected
                          ? FontWeight.w700
                          : FontWeight.w500,
                      color: item.$1 == selected ? sp.ink : sp.mutedInk,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
