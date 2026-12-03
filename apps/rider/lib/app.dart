import 'package:flutter/material.dart';

import 'app_scope.dart';
import 'core/api.dart';
import 'core/clock.dart';
import 'core/push.dart';
import 'features/auth/start_screen.dart';
import 'ui/tokens.dart';

class RiderApp extends StatelessWidget {
  const RiderApp({super.key, required this.api, this.clock = const SystemClock(), this.demoMode = true, this.push = const NoPush(), this.mapStyleUrl, this.livePollEvery = const Duration(seconds: 10), this.findingPollEvery = const Duration(seconds: 3)});

  final RiderApi api;
  final Clock clock;
  final bool demoMode;
  final PushService push;
  final String? mapStyleUrl;

  /// How often Track ride polls ride.live; null: never on a timer.
  final Duration? livePollEvery;

  /// How often Finding a driver (R6.3) asks for the ride; null: never on a timer.
  final Duration? findingPollEvery;

  @override
  Widget build(BuildContext context) {
    return AppScope(
      api: api,
      clock: clock,
      demoMode: demoMode,
      push: push,
      mapStyleUrl: mapStyleUrl,
      livePollEvery: livePollEvery,
      findingPollEvery: findingPollEvery,
      child: MaterialApp(
        title: 'Commute',
        debugShowCheckedModeBanner: false,
        theme: buildRiderTheme(),
        home: const StartScreen(),
      ),
    );
  }
}
