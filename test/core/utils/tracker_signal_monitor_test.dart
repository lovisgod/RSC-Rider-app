import 'package:flutter_test/flutter_test.dart';
import 'package:rsc_rider/core/utils/tracker_signal_monitor.dart';

void main() {
  test('is waiting before any fix has been recorded', () {
    final monitor = TrackerSignalMonitor();
    expect(monitor.resolve(DateTime.utc(2026, 12, 2)), TrackerSignal.waiting);
  });

  test('is live right after a fresh fix', () {
    final monitor = TrackerSignalMonitor(
      staleAfter: const Duration(seconds: 25),
    );
    final fixAt = DateTime.utc(2026, 12, 2, 10, 0, 0);
    monitor.recordFix(fixAt);

    expect(
      monitor.resolve(fixAt.add(const Duration(seconds: 10))),
      TrackerSignal.live,
    );
  });

  test('is lost once the latest fix goes stale', () {
    final monitor = TrackerSignalMonitor(
      staleAfter: const Duration(seconds: 25),
    );
    final fixAt = DateTime.utc(2026, 12, 2, 10, 0, 0);
    monitor.recordFix(fixAt);

    expect(
      monitor.resolve(fixAt.add(const Duration(seconds: 26))),
      TrackerSignal.lost,
    );
  });

  test('recovers to live after a new fix arrives post-loss', () {
    final monitor = TrackerSignalMonitor(
      staleAfter: const Duration(seconds: 25),
    );
    final firstFixAt = DateTime.utc(2026, 12, 2, 10, 0, 0);
    monitor.recordFix(firstFixAt);
    expect(
      monitor.resolve(firstFixAt.add(const Duration(seconds: 30))),
      TrackerSignal.lost,
    );

    final secondFixAt = firstFixAt.add(const Duration(seconds: 31));
    monitor.recordFix(secondFixAt);
    expect(
      monitor.resolve(secondFixAt.add(const Duration(seconds: 5))),
      TrackerSignal.live,
    );
  });

  test('ignores an out-of-order fix older than the last recorded one', () {
    final monitor = TrackerSignalMonitor(
      staleAfter: const Duration(seconds: 25),
    );
    final latest = DateTime.utc(2026, 12, 2, 10, 0, 30);
    monitor.recordFix(latest);
    monitor.recordFix(latest.subtract(const Duration(seconds: 20)));

    expect(
      monitor.resolve(latest.add(const Duration(seconds: 24))),
      TrackerSignal.live,
    );
  });

  test('reset goes back to waiting', () {
    final monitor = TrackerSignalMonitor();
    monitor.recordFix(DateTime.utc(2026, 12, 2));
    monitor.reset();

    expect(
      monitor.resolve(DateTime.utc(2026, 12, 2, 0, 0, 1)),
      TrackerSignal.waiting,
    );
  });
}
