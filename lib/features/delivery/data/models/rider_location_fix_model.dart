import 'package:rsc_rider/features/delivery/domain/entities/rider_location_fix_entity.dart';

class RiderLocationFixModel {
  const RiderLocationFixModel({
    required this.riderId,
    required this.masterOrderId,
    required this.latitude,
    required this.longitude,
    required this.recordedAt,
    this.etaMinutes,
    this.distanceKm,
    this.etaProvider,
  });

  factory RiderLocationFixModel.fromJson(
    Map<String, dynamic> json,
  ) => RiderLocationFixModel(
    riderId: json['riderId'] as String? ?? '',
    masterOrderId: json['masterOrderId'] as String? ?? '',
    latitude: (json['latitude'] as num).toDouble(),
    longitude: (json['longitude'] as num).toDouble(),
    recordedAt: DateTime.parse(json['recordedAt'] as String),
    etaMinutes: (json['etaMinutes'] as num?)?.toInt(),
    distanceKm: (json['distanceKm'] as num?)?.toDouble(),
    etaProvider: json['etaProvider'] as String?,
  );

  final String riderId;
  final String masterOrderId;
  final double latitude;
  final double longitude;
  final DateTime recordedAt;
  final int? etaMinutes;
  final double? distanceKm;
  final String? etaProvider;

  RiderLocationFixEntity toEntity() => RiderLocationFixEntity(
    riderId: riderId,
    masterOrderId: masterOrderId,
    latitude: latitude,
    longitude: longitude,
    recordedAt: recordedAt,
    etaMinutes: etaMinutes,
    distanceKm: distanceKm,
    etaProvider: etaProvider,
  );
}
