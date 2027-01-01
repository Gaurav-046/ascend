import 'package:flutter/material.dart';

import '../theme/ascend_palette.dart';

/// Small stamped label (e.g. WAITING, SYNCED, +150 XP).
/// Outline by default; [filled] uses [color] as the fill with paper text.
class StampTag extends StatelessWidget {
  const StampTag({
    super.key,
    required this.label,
    this.color = AscendPalette.ink,
    this.icon,
    this.filled = false,
  });

  final String label;
  final Color color;
  final IconData? icon;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: filled ? color : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color, width: 1.3),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (icon != null) ...<Widget>[
            Icon(icon, size: 12, color: filled ? AscendPalette.paper : color),
            const SizedBox(width: 4),
          ],
          Text(
            label.toUpperCase(),
            style: TextStyle(
              color: filled ? AscendPalette.paper : color,
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.2,
              height: 1.1,
            ),
          ),
        ],
      ),
    );
  }
}
