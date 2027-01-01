import 'package:flutter/material.dart';

import '../theme/ascend_palette.dart';

/// Field-guide card: paper surface, ink border, hard offset shadow.
/// When [selected] the card flips to ink with a pressed (small) shadow.
class RidgeCard extends StatelessWidget {
  const RidgeCard({
    super.key,
    required this.child,
    this.onTap,
    this.selected = false,
    this.padding = const EdgeInsets.all(16),
    this.margin = EdgeInsets.zero,
  });

  final Widget child;
  final VoidCallback? onTap;
  final bool selected;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) {
    final BorderRadius radius = BorderRadius.circular(18);
    return Padding(
      padding: margin,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
        decoration: BoxDecoration(
          color: selected ? AscendPalette.ink : AscendPalette.paper,
          borderRadius: radius,
          border: Border.all(color: AscendPalette.ink, width: 1.6),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: AscendPalette.ink,
              offset: selected ? const Offset(1, 1) : const Offset(3, 3),
              blurRadius: 0,
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: radius,
            onTap: onTap,
            child: Padding(padding: padding, child: child),
          ),
        ),
      ),
    );
  }
}
