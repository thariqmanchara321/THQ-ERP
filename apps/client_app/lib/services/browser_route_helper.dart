import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class BrowserRouteTarget {
  final String? moduleKey;
  final int? tabIndex;

  const BrowserRouteTarget({this.moduleKey, this.tabIndex});
}

/// Pure-Dart URL deep-link helper for Chrome / Edge browser refresh & module routing.
/// Uses fragment routing (`/#/attendance?tab=1`) or query parameters (`?module=attendance`)
/// so static hosting servers never 404 on browser refresh (F5).
class BrowserRouteHelper {
  const BrowserRouteHelper._();

  static BrowserRouteTarget? _capturedInitialRoute;

  /// Captures the browser URL (`Uri.base`) before Flutter's root `MaterialApp`
  /// normalizes `window.location` during initial boot.
  static void captureInitialRoute([Uri? baseUri]) {
    final parsed = parseInitialRoute(baseUri);
    if (parsed.moduleKey != null) {
      _capturedInitialRoute = parsed;
    }
  }

  static BrowserRouteTarget consumeOrParseInitialRoute([Uri? baseUri]) {
    final captured = _capturedInitialRoute;
    if (captured != null) {
      _capturedInitialRoute = null;
      return captured;
    }
    return parseInitialRoute(baseUri);
  }

  static BrowserRouteTarget parseInitialRoute([Uri? baseUri]) {
    final uri = baseUri ?? Uri.base;
    String? moduleKey;
    int? tabIndex;

    final queryModule = uri.queryParameters['module']?.trim();
    if (queryModule != null && queryModule.isNotEmpty) {
      moduleKey = queryModule.toLowerCase();
    }
    final queryTab = int.tryParse(uri.queryParameters['tab'] ?? '');
    if (queryTab != null && queryTab >= 0) {
      tabIndex = queryTab;
    }

    if (uri.fragment.isNotEmpty) {
      final cleanFrag = uri.fragment.startsWith('/')
          ? uri.fragment
          : '/${uri.fragment}';
      final fragUri = Uri.tryParse('https://local$cleanFrag');
      if (fragUri != null) {
        if (moduleKey == null && fragUri.pathSegments.isNotEmpty) {
          final seg = fragUri.pathSegments.first.trim();
          if (seg.isNotEmpty) moduleKey = seg.toLowerCase();
        }
        final fragTab = int.tryParse(fragUri.queryParameters['tab'] ?? '');
        if (tabIndex == null && fragTab != null && fragTab >= 0) {
          tabIndex = fragTab;
        }
        final fragModule = fragUri.queryParameters['module']?.trim();
        if (moduleKey == null && fragModule != null && fragModule.isNotEmpty) {
          moduleKey = fragModule.toLowerCase();
        }
      }
    }

    if (moduleKey == null && uri.pathSegments.isNotEmpty) {
      final last = uri.pathSegments.last.trim().toLowerCase();
      if (last.isNotEmpty && last != 'index.html') {
        moduleKey = last;
      }
    }

    return BrowserRouteTarget(moduleKey: moduleKey, tabIndex: tabIndex);
  }

  static void syncBrowserUrl(String moduleKey, {int? tabIndex}) {
    if (!kIsWeb) return;
    final cleanKey = moduleKey.trim().toLowerCase();
    if (cleanKey.isEmpty) return;
    try {
      SystemNavigator.routeInformationUpdated(
        uri: Uri(
          path: '/',
          queryParameters: {
            'module': cleanKey,
            if (tabIndex != null) 'tab': '$tabIndex',
          },
        ),
        replace: true,
      );
    } catch (_) {
      // Safe no-op in non-browser or headless test environments.
    }
  }
}
