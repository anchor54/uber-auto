import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'models.dart';

/// Opens a link (the dialer, the maps app). Tests replace this to record
/// what was opened instead.
Future<bool> Function(Uri uri) openUri = (uri) => launchUrl(uri, mode: LaunchMode.externalApplication);

/// India's single emergency number.
const emergencyNumber = '112';

/// Dials [number]; tells the driver if this device can't make calls.
Future<void> callNumber(BuildContext context, String number) async {
  final messenger = ScaffoldMessenger.of(context);
  var ok = false;
  try {
    ok = await openUri(Uri(scheme: 'tel', path: number));
  } catch (_) {
    ok = false;
  }
  if (!ok) messenger.showSnackBar(SnackBar(content: Text("Couldn't start a call. Dial $number from your phone.")));
}

/// Start navigation: the phone's maps app, with directions to [to].
Future<void> navigateTo(BuildContext context, OfferPlace to) async {
  final messenger = ScaffoldMessenger.of(context);
  final uri = Uri.https('www.google.com', '/maps/dir/', {
    'api': '1',
    'destination': '${to.lat},${to.lng}',
    'travelmode': 'driving',
  });
  var ok = false;
  try {
    ok = await openUri(uri);
  } catch (_) {
    ok = false;
  }
  if (!ok) messenger.showSnackBar(SnackBar(content: Text("Couldn't open maps. Head to ${to.label}.")));
}
