/// Health of the IoT tracker feed that drives the active-delivery map.
/// The tracker is the only source of the rider's position — the phone's own
/// GPS is never read — so this is surfaced on-screen rather than silently
/// leaving a frozen marker.
enum TrackerSignal {
  /// No fix has arrived yet for this delivery.
  waiting,

  /// The latest fix is recent enough to trust.
  live,

  /// Fixes were arriving but have gone quiet for longer than [staleAfter].
  lost,
}

// TODO(confirm): Default staleAfter assumes the device reports at least
// every ~10-12s; tighten or relax once the backend confirms the IoT
// tracker's actual reporting interval.
class TrackerSignalMonitor {
  TrackerSignalMonitor({this.staleAfter = const Duration(seconds: 25)});

  final Duration staleAfter;

  DateTime? _lastFixAt;

  void recordFix(DateTime recordedAt) {
    if (_lastFixAt == null || recordedAt.isAfter(_lastFixAt!)) {
      _lastFixAt = recordedAt;
    }
  }

  TrackerSignal resolve(DateTime now) {
    final lastFixAt = _lastFixAt;
    if (lastFixAt == null) return TrackerSignal.waiting;
    return now.difference(lastFixAt) > staleAfter
        ? TrackerSignal.lost
        : TrackerSignal.live;
  }

  void reset() {
    _lastFixAt = null;
  }
}
