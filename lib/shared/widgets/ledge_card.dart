import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// The app's standard "toy ledge" surface: a rounded, 2px-outlined container
/// with the downward-offset [ledgeShadow]. Shared by the diet/water section
/// cards, the settings sections, and the auth form cards.
///
/// Colors and the shadow are derived from [Theme] (never hard-coded). The
/// [borderRadius] defaults to 20 (the auth screens pass 22).
class LedgeCard extends StatelessWidget {
  final Widget child;
  final double borderRadius;
  final EdgeInsetsGeometry? padding;

  /// Background fill; defaults to the theme's surface color.
  final Color? color;

  const LedgeCard({super.key, required this.child, this.borderRadius = 20, this.padding, this.color});

  static BoxDecoration decoration(BuildContext context, {Color? color, double borderRadius = 20}) {
    final scheme = Theme.of(context).colorScheme;
    return BoxDecoration(
      color: color ?? scheme.surface,
      borderRadius: BorderRadius.circular(borderRadius),
      border: Border.all(color: scheme.outline, width: 2),
      boxShadow: ledgeShadow(scheme.outline),
    );
  }

  @override
  Widget build(BuildContext context) => Container(
    padding: padding,
    decoration: decoration(context, color: color, borderRadius: borderRadius),
    child: child,
  );
}
