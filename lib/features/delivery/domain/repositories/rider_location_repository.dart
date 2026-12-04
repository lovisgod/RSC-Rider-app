import 'package:rsc_rider/features/delivery/domain/entities/rider_location_fix_entity.dart';

abstract interface class RiderLocationRepository {
  Future<void> recordLocation(
    double latitude,
    double longitude, {
    String? masterOrderId,
  });

  /// Returns the rider's last known fix (e.g. from an IoT tracker device)
  /// for the given order, or null if unavailable for any reason — callers
  /// treat null as "fall back to phone GPS", not as an error to surface.
  Future<RiderLocationFixEntity?> getLocation(String orderId);
}

/// Thrown when the location endpoint responds 429. [retryAfter] is parsed
/// from the response's Retry-After header, falling back to a conservative
/// default when the header is absent.
class LocationRateLimitedException implements Exception {
  const LocationRateLimitedException(this.retryAfter);
  final Duration retryAfter;
}

/// Thrown when the server reports the active master order is no longer
/// assigned to this rider.
class LocationOrderNotAssignedException implements Exception {
  const LocationOrderNotAssignedException();
}

/// Thrown for transient failures (network errors, timeouts, 5xx) that are
/// safe to retry with backoff.
class LocationTransientException implements Exception {
  const LocationTransientException();
}

/// Thrown when the server rejects the submitted fix itself (e.g. invalid
/// coordinates) — retrying the same fix would not help.
class LocationRejectedException implements Exception {
  const LocationRejectedException();
}
