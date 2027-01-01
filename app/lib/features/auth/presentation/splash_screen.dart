import 'package:flutter/material.dart';

import '../../../core/theme/ascend_palette.dart';

/// Shown while AuthController bootstrap reads tokens / refreshes the session.
class SplashScreen extends StatelessWidget {
  const SplashScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.terrain_outlined, size: 56, color: AscendPalette.summit),
            SizedBox(height: 16),
            Text(
              'ASCEND',
              style: TextStyle(fontSize: 28, letterSpacing: 6, fontWeight: FontWeight.w900),
            ),
            SizedBox(height: 24),
            CircularProgressIndicator(),
          ],
        ),
      ),
    );
  }
}
