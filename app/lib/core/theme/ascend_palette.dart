import 'package:flutter/material.dart';

/// Ascend "Trailhead" palette.
///
/// The look is a field-guide / climbing route-card system: warm limestone
/// paper, charcoal ink, hard offset shadows, one signal colour for action
/// (summit orange) and map colours for data (moss, slate, ember).
abstract final class AscendPalette {
  /// Page background: warm limestone paper.
  static const Color limestone = Color(0xFFF3EFE6);

  /// Raised surfaces: clean paper.
  static const Color paper = Color(0xFFFFFDF8);

  /// Primary text and all card borders.
  static const Color ink = Color(0xFF1D1B17);

  /// Secondary text.
  static const Color inkSoft = Color(0xFF57524A);

  /// Primary action and "current step".
  static const Color summit = Color(0xFFC24A1E);

  /// Brighter orange, only on dark ink surfaces.
  static const Color summitBright = Color(0xFFFF7A45);

  /// Growth, check marks, positive labels.
  static const Color moss = Color(0xFF2E6B4F);

  /// XP, rank and numeric data.
  static const Color slate = Color(0xFF31506B);

  /// Streaks and warnings.
  static const Color ember = Color(0xFFB7791F);

  /// Hairlines and inactive tracks.
  static const Color line = Color(0xFFD6CDBC);

  /// Inactive fills and contour shading.
  static const Color hill = Color(0xFFE7E0D2);

  /// Hard offset shadow used on cards and buttons.
  static const List<BoxShadow> hardShadow = <BoxShadow>[
    BoxShadow(color: ink, offset: Offset(3, 3), blurRadius: 0),
  ];
}
