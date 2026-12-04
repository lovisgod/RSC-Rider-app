enum RiderLocationSource { device, phoneGps }

/// Decides whether the active-delivery map should be driven by the IoT
/// tracker device's reported fixes or fall back to the phone's own GPS,
/// based on how long it's been since a device fix last arrived.
// TODO(confirm): Default staleAfter assumes the device reports at least
// every ~10-12s; tighten or relax once the backend confirms the IoT
// tracker's actual reporting interval.
class RiderLocationSourceTracker {
  RiderLocationSourceTracker({
    this.staleAfter = const Duration(seconds: 25),
  });

  final Duration staleAfter;

  DateTime? _lastDeviceFixAt;

  void recordDeviceFix(DateTime recordedAt) {
    if (_lastDeviceFixAt == null || recordedAt.isAfter(_lastDeviceFixAt!)) {
      _lastDeviceFixAt = recordedAt;
    }
  }

  RiderLocationSource resolve(DateTime now) {
    final lastDeviceFixAt = _lastDeviceFixAt;
    if (lastDeviceFixAt == null) return RiderLocationSource.phoneGps;
    return now.difference(lastDeviceFixAt) > staleAfter
        ? RiderLocationSource.phoneGps
        : RiderLocationSource.device;
  }

  void reset() {
    _lastDeviceFixAt = null;
  }
}
