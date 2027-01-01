import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/ascend_palette.dart';

/// Faint topographic contour lines, drawn from sine curves. Used behind
/// headers and empty states as the Ascend "map" texture.
/// Purely decorative: wrap it in IgnorePointer where it overlaps content.
class TopoBackdrop extends StatelessWidget {
  const TopoBackdrop({
    super.key,
    this.lineCount = 8,
    this.color = AscendPalette.line,
    this.strokeWidth = 1.2,
  });

  final int lineCount;
  final Color color;
  final double strokeWidth;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _TopoPainter(
        lineCount: lineCount,
        color: color,
        strokeWidth: strokeWidth,
      ),
      size: Size.infinite,
    );
  }
}

class _TopoPainter extends CustomPainter {
  const _TopoPainter({
    required this.lineCount,
    required this.color,
    required this.strokeWidth,
  });

  final int lineCount;
  final Color color;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0 || lineCount < 1) return;
    final Paint paint = Paint()
      ..color = color.withAlpha(150)
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;

    const int segments = 48;
    for (int i = 0; i < lineCount; i++) {
      final double t = lineCount == 1 ? 0.5 : i / (lineCount - 1);
      final double baseY = size.height * (0.16 + 0.68 * t);
      final double amp = 5 + 9 * t;
      final Path path = Path();
      for (int s = 0; s <= segments; s++) {
        final double u = s / segments;
        final double x = size.width * u;
        final double phase = t * 4.6 + u * math.pi * 2 * (1.1 + t * 0.6);
        final double y =
            baseY +
            math.sin(phase) * amp +
            math.sin(phase * 0.53 + 1.3) * (amp * 0.45);
        if (s == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(_TopoPainter oldDelegate) {
    return oldDelegate.color != color ||
        oldDelegate.lineCount != lineCount ||
        oldDelegate.strokeWidth != strokeWidth;
  }
}
