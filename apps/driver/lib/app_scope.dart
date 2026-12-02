import 'package:flutter/widgets.dart';

import 'core/api.dart';
import 'core/clock.dart';
import 'core/image_source.dart';
import 'core/location.dart';

/// Gives every screen the backend, the clock, the photo picker and whether
/// we're in demo mode.
class AppScope extends InheritedWidget {
  const AppScope({
    super.key,
    required this.api,
    required this.clock,
    required this.demoMode,
    this.imageSource,
    this.refreshEvery,
    this.locationSource,
    this.locationEvery,
    this.tickEvery,
    required super.child,
  });

  final DriverApi api;
  final Clock clock;
  final bool demoMode;

  /// Camera and gallery; null: the device's.
  final ImageSource? imageSource;

  static final ImageSource _device = DeviceImageSource();

  /// Where photos come from: [imageSource], else the device's camera and gallery.
  ImageSource get photos => imageSource ?? _device;

  /// How often waiting screens (Verification, Pay) read the driver again.
  /// Null: only when opened, on resume, on pull-down and on a push.
  final Duration? refreshEvery;

  /// Where the phone is, for ride.location while on the way. Null: none
  /// ([NoLocationSource]).
  final LocationSource? locationSource;

  static final LocationSource _noLocation = NoLocationSource();

  LocationSource get location => locationSource ?? _noLocation;

  /// How often the position is sent while on the way (10 s). Null: once,
  /// when the ride screen opens (tests).
  final Duration? locationEvery;

  /// How often the ride screens look at the clock again (On my way opening,
  /// "Rider not here?", the no-show ring). Stopped when the screen closes.
  /// Null: only when something else changes.
  final Duration? tickEvery;

  static AppScope of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'AppScope missing above $context');
    return scope!;
  }

  @override
  bool updateShouldNotify(AppScope oldWidget) =>
      api != oldWidget.api ||
      clock != oldWidget.clock ||
      demoMode != oldWidget.demoMode ||
      imageSource != oldWidget.imageSource ||
      refreshEvery != oldWidget.refreshEvery ||
      locationSource != oldWidget.locationSource ||
      locationEvery != oldWidget.locationEvery ||
      tickEvery != oldWidget.tickEvery;
}
