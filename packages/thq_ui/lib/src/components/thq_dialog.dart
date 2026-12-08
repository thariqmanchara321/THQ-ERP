import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Responsive dialog container that clamps requested desktop bounds to the
/// active viewport so modals never overflow or clip on mobile/tablet screens.
class ThqResponsiveDialogFrame extends StatelessWidget {
  const ThqResponsiveDialogFrame({
    super.key,
    required this.child,
    this.maxWidth = 760,
    this.maxHeight = 680,
    this.horizontalMargin = 24,
    this.verticalMargin = 32,
  });

  final Widget child;
  final double maxWidth;
  final double maxHeight;
  final double horizontalMargin;
  final double verticalMargin;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final allowedW = math.max(240.0, size.width - horizontalMargin);
    final allowedH = math.max(240.0, size.height - verticalMargin);
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: math.min(maxWidth, allowedW),
        maxHeight: math.min(maxHeight, allowedH),
      ),
      child: child,
    );
  }
}

/// Uses Flutter's dialog route, focus loop, theme capture and dismissal rules.
/// Only the finite entrance timing changes; system reduced motion wins.
Future<T?> showThqDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  Color? barrierColor,
  String? barrierLabel,
  bool useSafeArea = true,
  bool useRootNavigator = true,
  RouteSettings? routeSettings,
  Offset? anchorPoint,
  TraversalEdgeBehavior? traversalEdgeBehavior,
  bool fullscreenDialog = false,
  bool? requestFocus,
  AnimationStyle? animationStyle,
}) => showDialog<T>(
  context: context,
  builder: (dialogContext) {
    final width = MediaQuery.sizeOf(dialogContext).width;
    final theme = Theme.of(dialogContext);
    final responsiveInset = width < 600
        ? const EdgeInsets.symmetric(horizontal: 14, vertical: 18)
        : const EdgeInsets.symmetric(horizontal: 28, vertical: 24);
    return Theme(
      data: theme.copyWith(
        dialogTheme: theme.dialogTheme.copyWith(insetPadding: responsiveInset),
      ),
      child: Builder(builder: builder),
    );
  },
  barrierDismissible: barrierDismissible,
  barrierColor: barrierColor,
  barrierLabel: barrierLabel,
  useSafeArea: useSafeArea,
  useRootNavigator: useRootNavigator,
  routeSettings: routeSettings,
  anchorPoint: anchorPoint,
  traversalEdgeBehavior: traversalEdgeBehavior,
  fullscreenDialog: fullscreenDialog,
  requestFocus: requestFocus,
  animationStyle: (MediaQuery.maybeDisableAnimationsOf(context) ?? false)
      ? AnimationStyle.noAnimation
      : animationStyle ??
            const AnimationStyle(
              duration: Duration(milliseconds: 300),
              curve: Curves.easeOutCubic,
              reverseCurve: Curves.easeInCubic,
            ),
);
