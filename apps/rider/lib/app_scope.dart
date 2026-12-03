import 'package:flutter/widgets.dart';

import 'core/api.dart';
import 'core/clock.dart';
import 'core/push.dart';

/// Gives every screen the backend, the clock and whether we're in demo mode.
class AppScope extends InheritedWidget {
  const AppScope({
    super.key,
    required this.api,
    required this.clock,
    required this.demoMode,
    this.push = const NoPush(),
    this.mapStyleUrl,
    this.livePollEvery = const Duration(seconds: 10),
    this.findingPollEvery = const Duration(seconds: 3),
    required super.child,
  });

  final RiderApi api;
  final Clock clock;
  final bool demoMode;
  final PushService push;

  /// The backend's map style (real mode). Null: draw the simple map.
  final String? mapStyleUrl;

  /// How often Track ride asks for ride.live (10 s). Null: no timer (tests
  /// that want none); the screen still asks when it opens and on a push.
  final Duration? livePollEvery;

  /// How often R6.3 Finding a driver asks for its ride (3 s, so a
  /// 30-second round's result shows at once). Null: no timer.
  final Duration? findingPollEvery;

  static AppScope of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'AppScope missing above $context');
    return scope!;
  }

  @override
  bool updateShouldNotify(AppScope oldWidget) =>
      api != oldWidget.api || clock != oldWidget.clock || demoMode != oldWidget.demoMode || push != oldWidget.push || mapStyleUrl != oldWidget.mapStyleUrl || livePollEvery != oldWidget.livePollEvery || findingPollEvery != oldWidget.findingPollEvery;
}
