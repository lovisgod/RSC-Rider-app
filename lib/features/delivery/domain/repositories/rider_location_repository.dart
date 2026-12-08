import 'package:rsc_rider/features/delivery/domain/entities/rider_location_fix_entity.dart';

abstract interface class RiderLocationRepository {
  /// Subscribes to the live SSE feed of device fixes for the given order.
  /// Never errors out or completes on its own — connection failures are
  /// logged and retried with backoff internally; cancelling the returned
  /// subscription is the only way to stop it. [onConnectionStatusChanged],
  /// if given, is called with `true` when a connection attempt fails and a
  /// reconnect is scheduled, and `false` once a (re)connection succeeds —
  /// purely for UI visibility, callers must not rely on it for correctness.
  Stream<RiderLocationFixEntity> streamLocation(
    String orderId, {
    void Function(bool isReconnecting)? onConnectionStatusChanged,
  });
}
