import 'package:flutter_test/flutter_test.dart';
import 'package:rider/core/fake_api.dart';
import 'package:rider/core/fares.dart';
import 'package:rider/core/models.dart';

/// The demo backend follows backend/API.md's one-time rules ("One-time
/// rides (R6 rider, D6 driver)"): quote, book, retry, cancel and the feature
/// switch, on an injected clock (Wed 21 Oct 2026 9:00 AM).
void main() {
  late DateTime now;
  late FakeRiderApi api;
  late Place home;
  late Place forum;

  Matcher code(String c) => throwsA(isA<ApiException>().having((e) => e.code, 'code', c));

  setUp(() async {
    now = DateTime(2026, 10, 21, 9);
    api = FakeRiderApi(now: () => now, noDriverTypes: {RideType.cabSuv});
    await api.sendOtp('9886054321');
    await api.verifyOtp('9886054321', FakeRiderApi.demoOtp);
    home = (await api.searchPlaces('HSR')).firstWhere((p) => p.id == 'home');
    forum = (await api.searchPlaces('Forum')).firstWhere((p) => p.id == 'forum');
  });

  Future<Ride> bookNow([RideType t = RideType.auto]) => api.bookOneTime(pickup: home, drop: forum, rideType: t);

  group('quote', () {
    test('now: every type, fares from the fare rules on the road distance, min away or none nearby', () async {
      final q = await api.oneTimeQuote(pickup: home, drop: forum);
      expect(q.rideTypes.map((o) => o.type), containsAll([RideType.auto, RideType.cabSuv]));
      final km = roadKm(home, forum);
      for (final o in q.rideTypes) {
        expect(o.fare, closeTo(suggestedFare(o.type, km), 2), reason: '${o.type} fare = base + per km × road km');
      }
      final auto = q.rideTypes.firstWhere((o) => o.type == RideType.auto);
      expect(auto.noneNearby, isFalse);
      expect(auto.minAway, isNotNull);
      expect(auto.minAway, greaterThan(0));
      final suv = q.rideTypes.firstWhere((o) => o.type == RideType.cabSuv);
      expect(suv.noneNearby, isTrue);
      expect(suv.minAway, isNull);
      expect(q.distanceKm, closeTo(km, 0.15));
      expect(q.tripMinutes, greaterThan(0));
    });

    test('later: no min away, never none nearby', () async {
      final q = await api.oneTimeQuote(pickup: home, drop: forum, pickupAt: DateTime(2026, 10, 22, 9));
      for (final o in q.rideTypes) {
        expect(o.minAway, isNull);
        expect(o.noneNearby, isFalse);
      }
    });

    test('later: 422 bad_time under 1 hour, over 7 days, or off a 5-minute step', () async {
      expect(() => api.oneTimeQuote(pickup: home, drop: forum, pickupAt: now.add(const Duration(minutes: 40))), code('bad_time'));
      expect(() => api.oneTimeQuote(pickup: home, drop: forum, pickupAt: now.add(const Duration(days: 8))), code('bad_time'));
      expect(() => api.oneTimeQuote(pickup: home, drop: forum, pickupAt: DateTime(2026, 10, 22, 9, 3)), code('bad_time'));
      await api.oneTimeQuote(pickup: home, drop: forum, pickupAt: now.add(const Duration(hours: 1)));
      await api.oneTimeQuote(pickup: home, drop: forum, pickupAt: now.add(const Duration(days: 7)));
    });
  });

  group('book', () {
    test('now: a one-time ride (no series), needs_driver, the type and fare of the quote', () async {
      final q = await api.oneTimeQuote(pickup: home, drop: forum);
      final r = await bookNow();
      expect(r.seriesId, isNull);
      expect(r.status, RideStatus.needsDriver);
      expect(r.rideType, RideType.auto);
      expect(r.fare, q.rideTypes.firstWhere((o) => o.type == RideType.auto).fare);
      expect(r.pickup.title, isNotEmpty);
      expect(r.drop.title, forum.title);
      expect(r.driver, isNull);
      expect((await api.ride(r.id)).status, RideStatus.needsDriver);
      expect((await api.nextRides()).map((x) => x.id), contains(r.id), reason: 'rides.next lists searching one-time rides');
    });

    test('now: 409 none_nearby for a type with nobody near', () async {
      expect(() => bookNow(RideType.cabSuv), code('none_nearby'));
    });

    test('now: one now-ride at a time: 409 active_one_time_exists (searching or on the way)', () async {
      final r = await bookNow();
      expect(() => bookNow(), code('active_one_time_exists'));
      api.oneTimeDriverFound(r.id, 'Imran');
      expect(() => bookNow(RideType.bike), code('active_one_time_exists'));
    });

    test('a cancelled or failed now-ride doesn\'t block the next', () async {
      final a = await bookNow();
      await api.cancelRide(a.id);
      final b = await bookNow();
      api.noneNearby();
      expect((await api.ride(b.id)).status, RideStatus.failed);
      await bookNow();
    });

    test('later: needs_driver at the chosen time; 422 bad_time out of the window', () async {
      final at = DateTime(2026, 10, 22, 9);
      final r = await api.bookOneTime(pickup: home, drop: forum, rideType: RideType.auto, pickupAt: at);
      expect(r.status, RideStatus.needsDriver);
      expect(r.pickupAt, at);
      expect(() => api.bookOneTime(pickup: home, drop: forum, rideType: RideType.auto, pickupAt: now.add(const Duration(minutes: 30))),
          code('bad_time'));
    });

    test('a later ride doesn\'t count as the active now-ride', () async {
      await api.bookOneTime(pickup: home, drop: forum, rideType: RideType.auto, pickupAt: DateTime(2026, 10, 22, 9));
      await bookNow();
    });

    test('payment method is kept on the ride', () async {
      final r = await api.bookOneTime(pickup: home, drop: forum, rideType: RideType.auto, payment: PaymentMethod.cash);
      expect(r.usualPayment, PaymentMethod.cash);
    });
  });

  group('the pick and the ride', () {
    test('oneTimeDriverFound: now-ride straight to on_the_way with the driver; then R2\'s ride and pay/rate', () async {
      final r = await bookNow();
      api.oneTimeDriverFound(r.id, 'Imran');
      var x = await api.ride(r.id);
      expect(x.status, RideStatus.onTheWay);
      expect(x.driver?.name, startsWith('Imran'));
      expect(x.driver!.plate, isNotEmpty);
      expect(x.pickupAt.isAfter(now), isTrue, reason: 'pickup_at = now + the driver\'s travel');
      final live = await api.live(r.id);
      expect(live.pin, isNull, reason: 'HLD: no PIN');
      expect(live.etaMinutes, isNotNull);
      api.arrive(rideId: r.id);
      api.start(rideId: r.id);
      api.end(rideId: r.id);
      x = await api.ride(r.id);
      expect(x.status, RideStatus.completed);
      x = await api.markPaid(r.id, PaymentMethod.upi);
      expect(x.riderPaidMark, PaymentMethod.upi);
      x = await api.rate(r.id, stars: 5);
      expect(x.riderStars, 5);
    });

    test('a later ride is assigned at the pick', () async {
      final r = await api.bookOneTime(pickup: home, drop: forum, rideType: RideType.auto, pickupAt: DateTime(2026, 10, 22, 9));
      api.oneTimeDriverFound(r.id, 'Farhan');
      final x = await api.ride(r.id);
      expect(x.status, RideStatus.assigned);
      expect(x.driver?.name, startsWith('Farhan'));
      expect(x.pickupAt, DateTime(2026, 10, 22, 9));
    });

    test('noneNearby: failed, no_driver', () async {
      final r = await bookNow();
      api.noneNearby();
      final x = await api.ride(r.id);
      expect(x.status, RideStatus.failed);
      expect(x.failReason, 'no_driver');
    });
  });

  group('cancel', () {
    test('free while searching: cancelled', () async {
      final r = await bookNow();
      final x = await api.cancelRide(r.id);
      expect(x.status, RideStatus.cancelled);
      expect((await api.ride(r.id)).status, RideStatus.cancelled);
    });

    test('free on the way until arrival; after arrival 422 reason_required, then with a reason', () async {
      final a = await bookNow();
      api.oneTimeDriverFound(a.id, 'Imran');
      expect((await api.cancelRide(a.id)).status, RideStatus.cancelled);

      final b = await bookNow();
      api.oneTimeDriverFound(b.id, 'Imran');
      api.arrive(rideId: b.id);
      expect(() => api.cancelRide(b.id), code('reason_required'));
      expect((await api.cancelRide(b.id, reason: 'Driver asked me to cancel')).status, RideStatus.cancelled);
    });

    test('later: 409 too_close_to_pickup under 1 hour before', () async {
      final at = DateTime(2026, 10, 22, 9);
      final r = await api.bookOneTime(pickup: home, drop: forum, rideType: RideType.auto, pickupAt: at);
      api.oneTimeDriverFound(r.id, 'Farhan');
      now = at.subtract(const Duration(minutes: 50));
      expect(() => api.cancelRide(r.id), code('too_close_to_pickup'));
      expect((await api.ride(r.id)).status, RideStatus.assigned);
    });

    test('409 wrong_status once the ride is over', () async {
      final r = await bookNow();
      api.oneTimeDriverFound(r.id, 'Imran');
      api.arrive(rideId: r.id);
      api.start(rideId: r.id);
      api.end(rideId: r.id);
      expect(() => api.cancelRide(r.id, reason: 'x'), code('wrong_status'));
    });
  });

  group('retry', () {
    test('a failed ride: a new ride with the same details; the failed one stays', () async {
      final r = await bookNow();
      api.noneNearby();
      final again = await api.retryOneTime(r.id);
      expect(again.id, isNot(r.id));
      expect(again.status, RideStatus.needsDriver);
      expect(again.rideType, r.rideType);
      expect(again.drop.title, r.drop.title);
      expect(again.fare, r.fare);
      expect((await api.ride(r.id)).status, RideStatus.failed);
    });

    test('409 not_failed otherwise', () async {
      final r = await bookNow();
      expect(() => api.retryOneTime(r.id), code('not_failed'));
    });
  });

  group('feature switch', () {
    test('me() reads it; off: every one-time call answers one_time_off', () async {
      expect((await api.me()).oneTimeRidesEnabled, isTrue);
      final r = await bookNow();
      api.setOneTimeEnabled(false);
      expect((await api.me()).oneTimeRidesEnabled, isFalse);
      expect(() => api.oneTimeQuote(pickup: home, drop: forum), code('one_time_off'));
      expect(() => bookNow(RideType.bike), code('one_time_off'));
      expect(() => api.retryOneTime(r.id), code('one_time_off'));
      api.setOneTimeEnabled(true);
      expect((await api.me()).oneTimeRidesEnabled, isTrue);
    });
  });
}
