import 'package:flutter_test/flutter_test.dart';
import 'package:rsc_rider/core/utils/rider_location_source_tracker.dart';

void main() {
  test('defaults to phoneGps before any device fix has been recorded', () {
    final tracker = RiderLocationSourceTracker();
    expect(tracker.resolve(DateTime.utc(2026, 12, 2)), RiderLocationSource.phoneGps);
  });

  test('resolves to device right after a fresh fix', () {
    final tracker = RiderLocationSourceTracker(
      staleAfter: const Duration(seconds: 25),
    );
    final fixAt = DateTime.utc(2026, 12, 2, 10, 0, 0);
    tracker.recordDeviceFix(fixAt);

    expect(
      tracker.resolve(fixAt.add(const Duration(seconds: 10))),
      RiderLocationSource.device,
    );
  });

  test('falls back to phoneGps once the device fix goes stale', () {
    final tracker = RiderLocationSourceTracker(
      staleAfter: const Duration(seconds: 25),
    );
    final fixAt = DateTime.utc(2026, 12, 2, 10, 0, 0);
    tracker.recordDeviceFix(fixAt);

    expect(
      tracker.resolve(fixAt.add(const Duration(seconds: 26))),
      RiderLocationSource.phoneGps,
    );
  });

  test('recovers to device after a new fix arrives post-fallback', () {
    final tracker = RiderLocationSourceTracker(
      staleAfter: const Duration(seconds: 25),
    );
    final firstFixAt = DateTime.utc(2026, 12, 2, 10, 0, 0);
    tracker.recordDeviceFix(firstFixAt);
    expect(
      tracker.resolve(firstFixAt.add(const Duration(seconds: 30))),
      RiderLocationSource.phoneGps,
    );

    final secondFixAt = firstFixAt.add(const Duration(seconds: 31));
    tracker.recordDeviceFix(secondFixAt);
    expect(
      tracker.resolve(secondFixAt.add(const Duration(seconds: 5))),
      RiderLocationSource.device,
    );
  });

  test('ignores an out-of-order fix older than the last recorded one', () {
    final tracker = RiderLocationSourceTracker(
      staleAfter: const Duration(seconds: 25),
    );
    final latest = DateTime.utc(2026, 12, 2, 10, 0, 30);
    tracker.recordDeviceFix(latest);
    tracker.recordDeviceFix(latest.subtract(const Duration(seconds: 20)));

    expect(
      tracker.resolve(latest.add(const Duration(seconds: 24))),
      RiderLocationSource.device,
    );
  });

  test('reset clears the tracked fix', () {
    final tracker = RiderLocationSourceTracker();
    tracker.recordDeviceFix(DateTime.utc(2026, 12, 2));
    tracker.reset();

    expect(
      tracker.resolve(DateTime.utc(2026, 12, 2, 0, 0, 1)),
      RiderLocationSource.phoneGps,
    );
  });
}
