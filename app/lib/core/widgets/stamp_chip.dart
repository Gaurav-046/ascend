import 'package:flutter/material.dart';

import '../theme/ascend_palette.dart';

/// Selectable stamp chip: paper with ink border and 2 px shadow; selected
/// flips to ink with a pressed 1 px shadow and an orange icon.
/// [caption] is optional small text after the label (e.g. "×1.3", "min").
class StampChip extends StatelessWidget {
  const StampChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
    this.caption,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;
  final String? caption;

  @override
  Widget build(BuildContext context) {
    final Color fg = selected ? AscendPalette.paper : AscendPalette.ink;
    final Color soft = selected
        ? AscendPalette.paper.withAlpha(190)
        : AscendPalette.inkSoft;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        decoration: BoxDecoration(
          color: selected ? AscendPalette.ink : AscendPalette.paper,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AscendPalette.ink, width: 1.4),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: AscendPalette.ink,
              offset: selected ? const Offset(1, 1) : const Offset(2, 2),
              blurRadius: 0,
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (icon != null) ...<Widget>[
                    Icon(
                      icon,
                      size: 16,
                      color: selected ? AscendPalette.summitBright : AscendPalette.ink,
                    ),
                    const SizedBox(width: 6),
                  ],
                  Text(
                    label,
                    style: TextStyle(
                      color: fg,
                      fontWeight: FontWeight.w800,
                      fontSize: 13.5,
                    ),
                  ),
                  if (caption != null) ...<Widget>[
                    const SizedBox(width: 5),
                    Text(
                      caption!,
                      style: TextStyle(
                        color: soft,
                        fontWeight: FontWeight.w700,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
