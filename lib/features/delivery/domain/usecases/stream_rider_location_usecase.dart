import 'package:rsc_rider/features/delivery/domain/entities/rider_location_fix_entity.dart';
import 'package:rsc_rider/features/delivery/domain/repositories/rider_location_repository.dart';

class StreamRiderLocationUsecase {
  const StreamRiderLocationUsecase(this._repository);

  final RiderLocationRepository _repository;

  Stream<RiderLocationFixEntity> call(
    String orderId, {
    void Function(bool isReconnecting)? onConnectionStatusChanged,
  }) =>
      _repository.streamLocation(
        orderId,
        onConnectionStatusChanged: onConnectionStatusChanged,
      );
}
