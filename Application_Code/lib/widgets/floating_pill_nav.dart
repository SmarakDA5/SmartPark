import 'package:flutter/material.dart';
import '../theme/app_theme.dart';

class FloatingPillNav extends StatelessWidget {
  final int currentIndex; // 0 = Home, 1 = Settings
  final ValueChanged<int> onChanged;

  const FloatingPillNav({
    super.key,
    required this.currentIndex,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final sp = context.sp;
    return Container(
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        color: sp.tray,
        borderRadius: BorderRadius.circular(999),
        border: sp.cardBorder,
        boxShadow: sp.cardShadow,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _NavTab(
            label: 'Home',
            selected: currentIndex == 0,
            onTap: () => onChanged(0),
          ),
          const SizedBox(width: 4),
          _NavTab(
            label: 'Settings',
            selected: currentIndex == 1,
            onTap: () => onChanged(1),
          ),
        ],
      ),
    );
  }
}

class _NavTab extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _NavTab({
    required this.label,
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
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 11),
        decoration: BoxDecoration(
          color: selected ? sp.card : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
          boxShadow: selected ? sp.cardShadow : const [],
          border: selected ? sp.cardBorder : null,
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 14,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? sp.ink : sp.mutedInk,
          ),
        ),
      ),
    );
  }
}
