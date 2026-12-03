import 'package:driver/core/fake_api.dart';
import 'package:driver/core/models.dart';
import 'package:flutter_test/flutter_test.dart';

/// The demo backend follows backend/API.md's D6 rules ("One-time rides",
/// driver side) on an injected clock: Ravi's run on Wed 18 Nov 2026 (Priya
/// 08:30), 7:00 AM.
void main() {
  late DateTime now;
  late FakeDriverApi api;

  Matcher code(String c) => throwsA(isA<ApiException>().having((e) => e.code, 'code', c));

  setUp(() async {
    now = DateTime(2026, 11, 18, 7);
    api = FakeDriverApi(now: () => now, seed: false, seedRun: true);
    await api.sendOtp(FakeDriverApi.demoPhone);
    await api.verifyOtp(FakeDriverApi.demoPhone, FakeDriverApi.demoOtp);
  });

  Future<Offer> latest() async {
    final list = (await api.offers()).offers.where((o) => o.kind == OfferKind.ride).toList()
      ..sort((a, b) => a.openedAt.compareTo(b.openedAt));
    return list.last;
  }

  Future<DriverRide> priya() async => (await api.run()).rides.firstWhere((r) => r.riderFirstName == 'Priya');

  group('switch', () {
    test('off at first; on: requests stop before Priya\'s pickup less travel and 20 minutes', () async {
      expect((await api.oneTimeRequests()).open, isFalse);
      final s = await api.setOneTimeRequests(true);
      expect(s.open, isTrue);
      final stop = s.requestsStopAt as DateTime;
      expect(stop.isAfter(now), isTrue);
      expect(stop.isAfter(DateTime(2026, 11, 18, 8, 10)), isFalse);
      expect((await api.oneTimeRequests()).open, isTrue);
      final off = await api.setOneTimeRequests(false);
      expect(off.open, isFalse);
    });

    test('no regular ride left today: requests_stop_at null', () async {
      now = DateTime(2026, 11, 18, 21);
      final s = await api.setOneTimeRequests(true);
      expect(s.requestsStopAt, isNull);
    });

    test('On my way for a regular ride turns it off', () async {
      await api.setOneTimeRequests(true);
      now = DateTime(2026, 11, 18, 8, 9);
      await api.onMyWay((await priya()).id);
      expect((await api.oneTimeRequests()).open, isFalse);
    });

    test('location without a ride: accepted while on, 409 not_on_the_way while off', () async {
      expect(() => api.sendLocationIdle(12.899, 77.6389, 10), code('not_on_the_way'));
      await api.setOneTimeRequests(true);
      await api.sendLocationIdle(12.899, 77.6389, 10);
    });
  });

  group('now-requests', () {
    test('a 30-second window; interest in it; after the window 409 offer_closed', () async {
      await api.setOneTimeRequests(true);
      api.addOneTimeRequest();
      final o = await latest();
      expect(o.kind, OfferKind.ride);
      expect(o.rideId, isNotNull);
      expect(o.expiresAt.difference(o.openedAt), const Duration(seconds: 30));
      expect(o.canRespond, isTrue);
      await api.markInterested(o.id);
      expect((await api.offer(o.id)).interested, isTrue);

      api.addOneTimeRequest();
      final closing = await latest();
      now = now.add(const Duration(seconds: 31));
      expect(() => api.markInterested(closing.id), code('offer_closed'));
    });

    test('Not for me dismisses it', () async {
      await api.setOneTimeRequests(true);
      api.addOneTimeRequest();
      final o = await latest();
      await api.dismissOffer(o.id);
      final left = (await api.offers()).offers.where((x) => x.id == o.id);
      expect(left.isEmpty || left.single.dismissed, isTrue);
    });

    test('picked: the ride is Ravi\'s, on the way, no series; no PIN; end → payment marks', () async {
      await api.setOneTimeRequests(true);
      api.addOneTimeRequest();
      final o = await latest();
      await api.markInterested(o.id);
      now = now.add(const Duration(seconds: 31));
      api.oneTimePicked(o.id);
      final ride = (await api.run()).rides.firstWhere((r) => r.seriesId == null);
      expect(ride.id, o.rideId);
      expect(ride.status, RideStatus.onTheWay);
      expect(ride.fare, greaterThan(0));
      expect((await api.offer(o.id)).result, 'picked');

      now = now.add(const Duration(minutes: 6));
      await api.arrived(ride.id);
      final started = await api.start(ride.id);
      expect(started.pickedUpAt, isNotNull);
      now = now.add(const Duration(minutes: 22));
      expect((await api.end(ride.id)).status, RideStatus.completed);
      expect((await api.markPayment(ride.id, PaymentMark.upi)).driverPaidMark, PaymentMark.upi);

      final s = await api.oneTimeRequests();
      expect(s.today.count, 1);
      expect(s.today.received, ride.fare);
      expect(s.open, isTrue, reason: 'the switch stays as it was');
    });

    test('lost: no ride; the result says it went to another driver', () async {
      await api.setOneTimeRequests(true);
      api.addOneTimeRequest();
      final o = await latest();
      await api.markInterested(o.id);
      now = now.add(const Duration(seconds: 31));
      api.oneTimeLost(o.id);
      expect((await api.run()).rides.where((r) => r.seriesId == null), isEmpty);
      final list = await api.offers();
      final result = list.results.where((x) => x.offerId == o.id);
      if (result.isNotEmpty) expect(result.single.message, 'This one went to another driver.');
    });
  });

  group('later requests', () {
    test('a 5-minute window, even with the switch off; picked: assigned', () async {
      api.addOneTimeRequest(later: true);
      final o = await latest();
      expect(o.expiresAt.difference(o.openedAt), const Duration(minutes: 5));
      await api.markInterested(o.id);
      now = now.add(const Duration(minutes: 5, seconds: 1));
      api.oneTimePicked(o.id);
      final ride = (await api.run(days: 8)).rides.firstWhere((r) => r.seriesId == null);
      expect(ride.status, RideStatus.assigned);
    });
  });
}
