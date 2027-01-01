import 'package:flutter/material.dart';

import '../theme/ascend_palette.dart';

/// Chunky summit-orange action button with ink border and hard drop shadow.
/// Disabled state turns to hill + soft text. [busy] shows a spinner.
class PrimaryButton extends StatelessWidget {
  const PrimaryButton({
    super.key,
    required this.label,
    this.onPressed,
    this.icon,
    this.busy = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final bool active = onPressed != null;
    final Color fg = active ? AscendPalette.paper : AscendPalette.inkSoft;
    return Semantics(
      button: true,
      enabled: active && !busy,
      label: label,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        height: 56,
        decoration: BoxDecoration(
          color: active ? AscendPalette.summit : AscendPalette.hill,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AscendPalette.ink, width: 1.6),
          boxShadow: active
              ? const <BoxShadow>[
                  BoxShadow(
                    color: AscendPalette.ink,
                    offset: Offset(0, 4),
                    blurRadius: 0,
                  ),
                ]
              : const <BoxShadow>[],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: (active && !busy) ? onPressed : null,
            child: Center(
              child: busy
                  ? SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.4,
                        color: fg,
                      ),
                    )
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          label,
                          style: TextStyle(
                            color: fg,
                            fontWeight: FontWeight.w800,
                            fontSize: 16,
                            letterSpacing: 0.3,
                          ),
                        ),
                        if (icon != null) ...<Widget>[
                          const SizedBox(width: 8),
                          Icon(icon, color: fg, size: 20),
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
