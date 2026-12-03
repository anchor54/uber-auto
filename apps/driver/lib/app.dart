import 'package:flutter/material.dart';

import 'app_scope.dart';
import 'core/api.dart';
import 'core/clock.dart';
import 'core/image_source.dart';
import 'core/location.dart';
import 'features/auth/start_screen.dart';
import 'ui/tokens.dart';

class DriverApp extends StatelessWidget {
  const DriverApp({
    super.key,
    required this.api,
    this.clock = const SystemClock(),
    this.demoMode = true,
    this.imageSource,
    this.refreshEvery,
    this.locationSource,
    this.locationEvery,
    this.tickEvery = const Duration(seconds: 1),
    this.oneTimeLocationEvery = const Duration(seconds: 30),
    this.oneTimeRequestsEvery = const Duration(seconds: 5),
  });

  /// D6: how often the position is sent while one-time rides are on (30 s).
  final Duration? oneTimeLocationEvery;

  /// D6: how often to look for a ringing request while one-time rides are on.
  final Duration? oneTimeRequestsEvery;

  final DriverApi api;
  final Clock clock;
  final bool demoMode;

  /// Camera and gallery for documents and vehicle photos; null: the
  /// device's ([DeviceImageSource]). Tests pass their own.
  final ImageSource? imageSource;

  /// How often the verification and payment screens read the driver again
  /// while waiting on the admin. Null (tests): no timers.
  final Duration? refreshEvery;

  /// The phone's position while a ride is on the way; null: none sent.
  final LocationSource? locationSource;

  /// How often the position is sent (10 s). Null (tests): once per screen.
  final Duration? locationEvery;

  /// How often the ride screens look at the clock again (1 s), so On my
  /// way, "Rider not here?" and the no-show ring change on time. Null: never.
  final Duration? tickEvery;

  @override
  Widget build(BuildContext context) {
    return AppScope(
      api: api,
      clock: clock,
      demoMode: demoMode,
      imageSource: imageSource,
      refreshEvery: refreshEvery,
      locationSource: locationSource,
      locationEvery: locationEvery,
      tickEvery: tickEvery,
      oneTimeLocationEvery: oneTimeLocationEvery,
      oneTimeRequestsEvery: oneTimeRequestsEvery,
      child: MaterialApp(
        title: 'Commute Driver',
        debugShowCheckedModeBanner: false,
        theme: buildDriverTheme(),
        home: const StartScreen(),
      ),
    );
  }
}
