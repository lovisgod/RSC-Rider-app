import 'package:rsc_rider/features/delivery/domain/entities/rider_location_fix_entity.dart';
import 'package:rsc_rider/features/delivery/domain/repositories/rider_location_repository.dart';

class GetRiderLocationUsecase {
  const GetRiderLocationUsecase(this._repository);

  final RiderLocationRepository _repository;

  Future<RiderLocationFixEntity?> call(String orderId) =>
      _repository.getLocation(orderId);
}
