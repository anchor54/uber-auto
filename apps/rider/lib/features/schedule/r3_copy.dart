/// Copy shared by the R3 screens (spec "R3: Skip, Change and Pause"). Times
/// are shown as the rest of the app shows them ("8:30 AM"), dates as
/// "Wed 18 Nov".
library;

import 'package:flutter/material.dart';

import '../../core/models.dart';
import '../../core/schedule.dart';

String driverFirst(Driver? d) => d?.firstName ?? 'Your driver';

/// R3.1 / R3.2: a ride past the 1-hour cutoff.
const tooCloseText = 'Too close to pickup';

/// The toast after a skip.
String skippedToast(Driver? d) => d == null ? 'Skipped.' : 'Skipped. ${d.firstName} has been told.';

/// "Wednesdays"
String weekdayPlural(int isoWeekday) => '${weekdayLong(isoWeekday)}s';

/// An error as the rider should read it.
String errorText(Object e) {
  if (e is ApiException) {
    if (e.code == 'too_close_to_pickup') return '$tooCloseText. Changes are allowed until 1 hour before pickup.';
    return e.message;
  }
  return 'Something went wrong. Try again.';
}

/// Shows [message] as a toast on [messenger] (kept across routes).
void toast(ScaffoldMessengerState messenger, String message) {
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message), duration: const Duration(seconds: 3)));
}
