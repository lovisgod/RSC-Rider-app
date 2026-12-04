import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:geolocator/geolocator.dart';
import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:rsc_rider/core/constants/app_colors.dart';
import 'package:rsc_rider/core/constants/app_spacing.dart';
import 'package:rsc_rider/core/constants/app_strings.dart';
import 'package:rsc_rider/core/constants/app_text_styles.dart';
import 'package:rsc_rider/core/models/route_result.dart';
import 'package:rsc_rider/core/services/location_service.dart';
import 'package:rsc_rider/core/services/location_broadcasting_service.dart';
import 'package:rsc_rider/core/utils/map_style.dart';
import 'package:rsc_rider/core/utils/map_utils.dart';
import 'package:rsc_rider/core/utils/rider_location_source_tracker.dart';
import 'package:rsc_rider/core/utils/rider_marker_icon.dart';
import 'package:rsc_rider/core/services/routing_service.dart';
import 'package:rsc_rider/core/services/socket_service.dart';
import 'package:rsc_rider/core/widgets/app_button.dart';
import 'package:rsc_rider/core/widgets/app_snackbar.dart';
import 'package:rsc_rider/features/delivery/domain/entities/assigned_order_entity.dart';
import 'package:rsc_rider/features/delivery/domain/entities/assigned_outlet_entity.dart';
import 'package:rsc_rider/features/delivery/domain/entities/rider_location_fix_entity.dart';
import 'package:rsc_rider/features/delivery/domain/usecases/get_rider_location_usecase.dart';
import 'package:rsc_rider/features/delivery/presentation/cubit/active_orders_cubit.dart';
import 'package:rsc_rider/features/delivery/presentation/cubit/active_orders_state.dart';
import 'package:rsc_rider/features/delivery/presentation/cubit/delivery_cubit.dart';
import 'package:rsc_rider/features/delivery/presentation/cubit/delivery_state.dart';
import 'package:rsc_rider/features/delivery/presentation/widgets/delivery_code_sheet.dart';
import 'package:rsc_rider/features/delivery/presentation/widgets/delivery_success_sheet.dart';

class ActiveDeliveryScreen extends StatelessWidget {
  const ActiveDeliveryScreen({super.key, this.order});

  final AssignedOrderEntity? order;

  @override
  Widget build(BuildContext context) {
    final resolvedOrder =
        order ?? GetIt.instance<ActiveOrdersCubit>().state.activeDeliveryOrder;

    if (resolvedOrder == null) {
      return Scaffold(
        appBar: AppBar(title: const Text(AppStrings.activeDelivery)),
        body: const Center(child: Text(AppStrings.noAssignedOrders)),
      );
    }

    return BlocProvider(
      create: (_) => GetIt.instance<DeliveryCubit>(),
      child: _ActiveDeliveryView(order: resolvedOrder),
    );
  }
}

class _ActiveDeliveryView extends StatefulWidget {
  const _ActiveDeliveryView({required this.order});

  final AssignedOrderEntity order;

  @override
  State<_ActiveDeliveryView> createState() => _ActiveDeliveryViewState();
}

class _ActiveDeliveryViewState extends State<_ActiveDeliveryView>
    with SingleTickerProviderStateMixin {
  GoogleMapController? _mapController;
  final LocationService _locationService = GetIt.instance<LocationService>();
  final RoutingService _routingService = GetIt.instance<RoutingService>();
  final SocketService _socketService = GetIt.instance<SocketService>();
  final GetRiderLocationUsecase _getRiderLocation =
      GetIt.instance<GetRiderLocationUsecase>();

  StreamSubscription<Position>? _positionSubscription;
  StreamSubscription<ActiveOrdersState>? _activeOrdersSubscription;
  Timer? _routeRefreshTimer;
  Timer? _sourceWatchdog;
  AnimationController? _riderAnimController;
  List<LatLng> _routePoints = [];
  RouteResult? _routeResult;
  LatLng? _riderPosition;
  double _riderBearing = 0;
  bool _routeStale = false;
  bool _isRefreshingRoute = false;
  BitmapDescriptor? _riderIcon;
  String? _mapStyle;
  late AssignedOrderEntity _order;

  // Prefers the IoT tracker device's reported fix; falls back to the
  // phone's own GPS once the device feed goes stale (see
  // RiderLocationSourceTracker). _TopOverlayBar surfaces whichever is
  // currently active so the fallback is never silent.
  final RiderLocationSourceTracker _sourceTracker =
      RiderLocationSourceTracker();
  RiderLocationSource _locationSource = RiderLocationSource.phoneGps;
  RiderLocationFixEntity? _latestDeviceFix;

  String get _orderRoom => 'order:${widget.order.orderId}';

  LatLng get _destination =>
      LatLng(_order.deliveryLatitude, _order.deliveryLongitude);

  @override
  void initState() {
    super.initState();
    _order = widget.order;
    unawaited(_loadRiderIcon());
    unawaited(_loadMapStyle());
    _socketService.subscribeToRoom(_orderRoom);
    _socketService.on('order:status_update', _onOrderStatusUpdate);
    // TODO(confirm): Event name is a placeholder for the IoT tracker's
    // continuous feed — confirm the real event with the backend once the
    // device-location stream is live.
    _socketService.on('rider:location_update', _onDeviceLocationUpdate);
    debugPrint('[DineOut NG Rider Socket] Tracking order: ${widget.order.orderId}');
    // Device fixes don't need phone location permission, so this starts
    // immediately instead of waiting on _requestTrackingPermissionAndStart.
    unawaited(_fetchInitialDeviceLocation());
    _sourceWatchdog = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _reevaluateSource(),
    );
    // Mirrors the home screen's live-update behaviour: ActiveOrdersCubit is
    // the single source of truth for this order's status, refreshed by
    // _onOrderStatusUpdate below — so the pickup cards/header update here
    // too, without the rider needing to leave and reopen this screen.
    _activeOrdersSubscription =
        GetIt.instance<ActiveOrdersCubit>().stream.listen((state) {
      final updated = state.activeDeliveryOrder;
      if (mounted && updated != null && updated.orderId == widget.order.orderId) {
        setState(() => _order = updated);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_requestTrackingPermissionAndStart());
    });
  }

  Future<void> _requestTrackingPermissionAndStart() async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Location for delivery progress'),
        content: const Text(
          'Your location is used during this active delivery to update delivery '
          'progress for the customer. It is not shared when you are not '
          'delivering.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Not now'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Continue'),
          ),
        ],
      ),
    );
    if (!mounted || accepted != true) return;

    final permission = await _locationService.checkAndRequestPermission();
    if (!mounted) return;
    if (permission != LocationPermissionStatus.granted &&
        permission != LocationPermissionStatus.grantedWhileInUse) {
      final isAppSettings = permission == LocationPermissionStatus.deniedForever;
      final isLocationSettings =
          permission == LocationPermissionStatus.serviceDisabled;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            isAppSettings
                ? 'Allow location access in Settings to share delivery progress.'
                : isLocationSettings
                    ? 'Turn on location services to share delivery progress.'
                    : 'Location is unavailable. Delivery tracking will not update.',
          ),
          action: isAppSettings || isLocationSettings
              ? SnackBarAction(
                  label: 'Settings',
                  onPressed: () {
                    if (isAppSettings) {
                      _locationService.openAppSettings();
                    } else {
                      _locationService.openSettings();
                    }
                  },
                )
              : null,
        ),
      );
      return;
    }
    if (permission == LocationPermissionStatus.grantedWhileInUse) {
      AppSnackbar.showWarning(
        context,
        'Background updates may pause because location is allowed only while the app is open.',
      );
    }

    // TODO(confirm): Verify this screen's order state matches the backend's
    // definition of an active delivery before enabling location updates.
    GetIt.instance<LocationBroadcastingService>()
        .updateMasterOrderId(widget.order.orderId);
    await _initRouteAndTracking();
  }

  void _onOrderStatusUpdate(dynamic data) {
    try {
      final payload = data as Map<String, dynamic>;
      // The rider room delivers this same event for the rider's *other*
      // orders too — without this guard, cancelling order B would pop
      // order A's delivery screen.
      final masterOrderId =
          (payload['masterOrderId'] ?? payload['orderId']) as String?;
      if (masterOrderId != null && masterOrderId != widget.order.orderId) {
        return;
      }
      final status = (payload['status'] as String?)?.toUpperCase();

      if (status == 'CANCELLED') {
        GetIt.instance<LocationBroadcastingService>().stopBroadcasting();
        GetIt.instance<ActiveOrdersCubit>().clearActiveDelivery();
        if (mounted) {
          AppSnackbar.showError(context, AppStrings.orderCancelledAlert);
        }
        Future.delayed(const Duration(seconds: 2), () {
          if (mounted) Navigator.of(context).pop();
        });
        debugPrint(
          '[DineOut NG Rider Socket] Active order cancelled — returning to '
          'dashboard',
        );
      } else if (status == 'DELIVERED') {
        GetIt.instance<LocationBroadcastingService>().stopBroadcasting();
        GetIt.instance<ActiveOrdersCubit>().clearActiveDelivery();
        // Should not happen mid-delivery, but handle gracefully.
        debugPrint(
          '[DineOut NG Rider Socket] Order marked delivered: '
          '${payload['masterOrderId']}',
        );
      } else {
        // An outlet moving to COLLECTED, the order moving to
        // OUT_FOR_DELIVERY, etc. — refresh so the pickup cards and header
        // reflect it immediately instead of only after the rider reopens
        // this screen.
        unawaited(GetIt.instance<ActiveOrdersCubit>().refreshActiveDeliveryOrder());
        debugPrint(
          '[DineOut NG Rider Socket] Refreshing active delivery order for '
          'status: $status',
        );
      }
    } catch (e) {
      debugPrint('[DineOut NG Rider Socket] Error handling status update: $e');
    }
  }

  Future<void> _fetchInitialDeviceLocation() async {
    final fix = await _getRiderLocation(widget.order.orderId);
    if (fix != null) _applyDeviceFix(fix);
  }

  void _onDeviceLocationUpdate(dynamic data) {
    try {
      final payload = data as Map<String, dynamic>;
      final masterOrderId = payload['masterOrderId'] as String?;
      if (masterOrderId != null && masterOrderId != widget.order.orderId) {
        return;
      }
      _applyDeviceFix(
        RiderLocationFixEntity(
          riderId: payload['riderId'] as String? ?? '',
          masterOrderId: masterOrderId ?? widget.order.orderId,
          latitude: (payload['latitude'] as num).toDouble(),
          longitude: (payload['longitude'] as num).toDouble(),
          recordedAt: DateTime.parse(payload['recordedAt'] as String),
          etaMinutes: (payload['etaMinutes'] as num?)?.toInt(),
          distanceKm: (payload['distanceKm'] as num?)?.toDouble(),
          etaProvider: payload['etaProvider'] as String?,
        ),
      );
    } catch (e) {
      debugPrint(
        '[DineOut NG Rider Socket] Error handling rider location update: $e',
      );
    }
  }

  void _applyDeviceFix(RiderLocationFixEntity fix) {
    if (!mounted) return;
    _sourceTracker.recordDeviceFix(fix.recordedAt);
    setState(() {
      _locationSource = RiderLocationSource.device;
      _latestDeviceFix = fix;
    });
    _animateRiderTo(LatLng(fix.latitude, fix.longitude));
  }

  void _reevaluateSource() {
    if (!mounted) return;
    final resolved = _sourceTracker.resolve(DateTime.now());
    if (resolved != _locationSource) {
      setState(() => _locationSource = resolved);
      debugPrint('[RiderLocation] Source switched to ${resolved.name}');
    }
  }

  Future<void> _initRouteAndTracking() async {
    try {
      final position = await _locationService.getCurrentPosition();
      if (!mounted) return;
      final riderPoint = LatLng(position.latitude, position.longitude);
      setState(() => _riderPosition = riderPoint);
      await _fetchRoute(riderPoint);
      _fitMapToRoute();
    } catch (_) {
      // Rider position unavailable — map still renders without a route.
    }

    _positionSubscription = _locationService.positionStream.listen((position) {
      if (!mounted) return;
      // The device feed takes priority — phone GPS only moves the marker
      // once that feed has gone stale (see RiderLocationSourceTracker).
      if (_locationSource != RiderLocationSource.phoneGps) return;
      _animateRiderTo(LatLng(position.latitude, position.longitude));
    });

    // Directions are re-fetched periodically so the polyline keeps following
    // the rider instead of staying frozen at the route drawn on screen-open.
    _routeRefreshTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => _refreshRoute(),
    );
  }

  Future<void> _fetchRoute(LatLng from) async {
    final route = await _routingService.getRoute(
      from.latitude,
      from.longitude,
      _order.deliveryLatitude,
      _order.deliveryLongitude,
    );
    if (!mounted) return;
    setState(() {
      if (route != null) {
        _routeResult = route;
        _routePoints = route.points;
        _routeStale = false;
      } else if (_routePoints.isEmpty) {
        // Only fall back to a straight line if there's no route to show at
        // all yet — never discard a good polyline just because one refresh
        // attempt failed.
        _routePoints = [from, _destination];
        _routeStale = true;
      } else {
        _routeStale = true;
      }
    });
  }

  Future<void> _refreshRoute() async {
    final rider = _riderPosition;
    if (rider == null || _isRefreshingRoute) return;
    _isRefreshingRoute = true;
    await _fetchRoute(rider);
    _isRefreshingRoute = false;
  }

  // Glides the marker between GPS fixes instead of snapping, and rotates it
  // to face the direction of travel.
  void _animateRiderTo(LatLng next) {
    final start = _riderPosition;
    if (start == null) {
      setState(() => _riderPosition = next);
      return;
    }
    if (start.latitude == next.latitude && start.longitude == next.longitude) {
      return;
    }

    final bearing = MapUtils.calculateBearing(start, next);
    _riderAnimController?.dispose();
    final controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
    final animation = LatLngTween(begin: start, end: next).animate(controller);
    animation.addListener(() {
      if (!mounted) return;
      setState(() {
        _riderPosition = animation.value;
        _riderBearing = bearing;
      });
    });
    _riderAnimController = controller;
    unawaited(controller.forward());
  }

  Future<void> _loadRiderIcon() async {
    final icon = await RiderMarkerIcon.get();
    if (mounted) setState(() => _riderIcon = icon);
  }

  Future<void> _loadMapStyle() async {
    final style = await MapStyle.dark();
    if (mounted) setState(() => _mapStyle = style);
  }

  @override
  void dispose() {
    _positionSubscription?.cancel();
    _activeOrdersSubscription?.cancel();
    _routeRefreshTimer?.cancel();
    _sourceWatchdog?.cancel();
    _riderAnimController?.dispose();
    _socketService.off('order:status_update', _onOrderStatusUpdate);
    _socketService.off('rider:location_update', _onDeviceLocationUpdate);
    _socketService.unsubscribeFromRoom(_orderRoom);
    _mapController?.dispose();
    super.dispose();
  }

  void _onMapCreated(GoogleMapController controller) {
    _mapController = controller;
    // The route may have resolved before the map finished creating.
    _fitMapToRoute();
  }

  // 80px padding keeps the endpoint markers fully visible.
  void _fitMapToRoute() {
    if (_routePoints.isEmpty) return;
    _mapController?.animateCamera(
      CameraUpdate.newLatLngBounds(
        MapUtils.boundsFromPoints(_routePoints),
        80.0,
      ),
    );
  }

  void _centerOnRider() {
    if (_riderPosition != null) {
      _mapController?.animateCamera(CameraUpdate.newLatLng(_riderPosition!));
    }
  }

  Future<void> _confirmLeave() async {
    final shouldLeave = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        content: const Text(AppStrings.leaveDeliveryWarning),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text(AppStrings.stayOnDelivery),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text(AppStrings.goBack),
          ),
        ],
      ),
    );
    if (shouldLeave == true && mounted) context.pop();
  }

  @override
  Widget build(BuildContext context) => BlocListener<DeliveryCubit, DeliveryState>(
        // Owns closing the (already-open) DeliveryCodeSheet and showing the
        // success sheet — kept in one place so only one listener ever pops
        // the Navigator for this event.
        listenWhen: (previous, current) =>
            previous.status != current.status &&
            current.status == DeliveryStatus.completed,
        listener: (context, state) {
          final cubit = context.read<DeliveryCubit>();
          Navigator.of(context).pop();
          showModalBottomSheet<void>(
            context: context,
            isDismissible: false,
            enableDrag: false,
            isScrollControlled: true,
            backgroundColor: Colors.transparent,
            builder: (_) => DeliverySuccessSheet(
              delivery: state.completedDelivery!,
              onBackToDashboard: cubit.reset,
            ),
          );
        },
        child: Scaffold(
          body: Stack(
            children: [
              _buildMap(),
              _TopOverlayBar(
                order: _order,
                onBack: _confirmLeave,
                onCenter: _centerOnRider,
                locationSource: _locationSource,
              ),
              _BottomDeliveryPanel(
                order: _order,
                routeResult: _routeResult,
                routeStale: _routeStale,
                deviceFix: _locationSource == RiderLocationSource.device
                    ? _latestDeviceFix
                    : null,
              ),
            ],
          ),
        ),
      );

  Set<Marker> _buildDeliveryMarkers() => {
        for (final outlet in _order.outlets)
          Marker(
            markerId: MarkerId('outlet_${outlet.outletId}'),
            position: LatLng(outlet.pickupLatitude, outlet.pickupLongitude),
            icon: BitmapDescriptor.defaultMarkerWithHue(
              BitmapDescriptor.hueOrange,
            ),
            infoWindow: InfoWindow(
              title: '🏪 ${outlet.outletName}',
              snippet: 'Code: ${outlet.pickupCode}',
            ),
          ),
        Marker(
          markerId: const MarkerId('destination'),
          position: _destination,
          icon: BitmapDescriptor.defaultMarkerWithHue(
            BitmapDescriptor.hueRed,
          ),
          infoWindow: InfoWindow(
            title: '📍 Delivery',
            snippet: _order.deliveryAddress,
          ),
        ),
        if (_riderPosition != null)
          Marker(
            markerId: const MarkerId('rider'),
            position: _riderPosition!,
            rotation: _riderBearing,
            anchor: const Offset(0.5, 0.5),
            flat: true,
            icon: _riderIcon ??
                BitmapDescriptor.defaultMarkerWithHue(
                  BitmapDescriptor.hueBlue,
                ),
            infoWindow: const InfoWindow(title: '🏍️ You'),
          ),
      };

  Widget _buildMap() => GoogleMap(
        mapType: MapType.normal,
        style: _mapStyle,
        initialCameraPosition: CameraPosition(
          target: _riderPosition ?? _destination,
          zoom: 13.0,
        ),
        // The custom rotating rider marker above replaces the native blue
        // dot — showing both at the same spot would be a duplicate.
        myLocationEnabled: false,
        myLocationButtonEnabled: false,
        zoomControlsEnabled: false,
        compassEnabled: true,
        onMapCreated: _onMapCreated,
        markers: _buildDeliveryMarkers(),
        polylines: {
          if (_routePoints.isNotEmpty)
            Polyline(
              polylineId: const PolylineId('route'),
              points: _routePoints,
              color: _routeStale
                  ? AppColors.primary.withValues(alpha: 0.5)
                  : AppColors.primary,
              width: 4,
              patterns: _routeStale
                  ? [PatternItem.dash(16), PatternItem.gap(8)]
                  : [],
            ),
        },
      );
}

class _CircleIconButton extends StatelessWidget {
  const _CircleIconButton({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
        color: AppColors.surface,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: 40,
            height: 40,
            child: Icon(icon, color: AppColors.navy, size: 20),
          ),
        ),
      );
}

class _TopOverlayBar extends StatelessWidget {
  const _TopOverlayBar({
    required this.order,
    required this.onBack,
    required this.onCenter,
    required this.locationSource,
  });

  final AssignedOrderEntity order;
  final VoidCallback onBack;
  final VoidCallback onCenter;
  final RiderLocationSource locationSource;

  @override
  Widget build(BuildContext context) => Positioned(
        top: 0,
        left: 0,
        right: 0,
        child: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                AppColors.navyDark.withValues(alpha: 0.85),
                Colors.transparent,
              ],
            ),
          ),
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.md,
              ),
              child: Row(
                children: [
                  _CircleIconButton(icon: Icons.arrow_back, onTap: onBack),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          AppStrings.activeDelivery,
                          style: AppTextStyles.headlineSmall.copyWith(
                            color: AppColors.textOnDark,
                          ),
                        ),
                        Text(
                          order.shortOrderId,
                          style: AppTextStyles.labelSmall.copyWith(
                            color: AppColors.textOnDark,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        _LocationSourceBadge(source: locationSource),
                      ],
                    ),
                  ),
                  _CircleIconButton(
                    icon: Icons.my_location_rounded,
                    onTap: onCenter,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
}

class _LocationSourceBadge extends StatelessWidget {
  const _LocationSourceBadge({required this.source});

  final RiderLocationSource source;

  @override
  Widget build(BuildContext context) {
    final isDevice = source == RiderLocationSource.device;
    final color = isDevice ? AppColors.success : AppColors.warning;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 6,
          height: 6,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: AppSpacing.xs),
        Text(
          isDevice
              ? AppStrings.trackingViaDevice
              : AppStrings.trackingViaPhoneGps,
          style: AppTextStyles.labelSmall.copyWith(color: color),
        ),
      ],
    );
  }
}

class _BottomDeliveryPanel extends StatelessWidget {
  const _BottomDeliveryPanel({
    required this.order,
    required this.routeResult,
    required this.routeStale,
    this.deviceFix,
  });

  final AssignedOrderEntity order;
  final RouteResult? routeResult;
  final bool routeStale;
  // Backend/OSRM-calculated ETA from the IoT tracker feed — preferred over
  // the client-side Google Directions estimate when the device is the
  // active location source.
  final RiderLocationFixEntity? deviceFix;

  @override
  Widget build(BuildContext context) => Positioned(
        bottom: 0,
        left: 0,
        right: 0,
        child: Container(
          decoration: const BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            boxShadow: [
              BoxShadow(
                color: Color(0x1A000000),
                blurRadius: 12,
                offset: Offset(0, -4),
              ),
            ],
          ),
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  AppStrings.pickupFrom,
                  style: AppTextStyles.labelSmall.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                ConstrainedBox(
                  // Keeps the panel usable when an order has several outlets
                  // with long item lists — the map stays visible above.
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(context).height * 0.32,
                  ),
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (var i = 0; i < order.outlets.length; i++) ...[
                          _OutletPickupCard(outlet: order.outlets[i]),
                          if (i < order.outlets.length - 1)
                            const Divider(
                              height: AppSpacing.sm,
                              thickness: 0.5,
                              color: AppColors.divider,
                            ),
                        ],
                      ],
                    ),
                  ),
                ),
                const Divider(height: AppSpacing.lg, color: AppColors.divider),
                Text(
                  AppStrings.deliverTo,
                  style: AppTextStyles.labelSmall.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  '📍 ${order.deliveryAddress}',
                  style: AppTextStyles.bodyMedium,
                ),
                if (deviceFix?.etaMinutes != null &&
                    deviceFix?.distanceKm != null) ...[
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    '~${deviceFix!.distanceKm!.toStringAsFixed(1)}km · ~${deviceFix!.etaMinutes} mins',
                    style: AppTextStyles.bodySmall.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                ] else if (routeResult != null) ...[
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    '~${routeResult!.displayDistance} · ~${routeResult!.displayDuration}',
                    style: AppTextStyles.bodySmall.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
                if (routeStale) ...[
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    AppStrings.routeMayBeOutdated,
                    style: AppTextStyles.labelSmall.copyWith(
                      color: AppColors.warning,
                    ),
                  ),
                ],
                const SizedBox(height: AppSpacing.lg),
                AppButton(
                  label: AppStrings.iVeArrived,
                  onPressed: () => showDeliveryCodeSheet(context, order: order),
                ),
              ],
            ),
          ),
        ),
      );
}

class _OutletPickupCard extends StatelessWidget {
  const _OutletPickupCard({required this.outlet});

  final AssignedOutletEntity outlet;

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
        padding: const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
          border: Border.all(color: AppColors.divider),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Text('🏪', style: TextStyle(fontSize: 14)),
                const SizedBox(width: AppSpacing.xs),
                Expanded(
                  child: Text(
                    outlet.outletName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.bodyMedium.copyWith(
                      fontWeight: FontWeight.bold,
                      color: AppColors.navy,
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                _OutletStatusBadge(status: outlet.status),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  AppStrings.pickupCodeLabel,
                  style: AppTextStyles.bodySmall.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                // Large on purpose — the rider shows this to kitchen staff.
                Text(
                  outlet.pickupCode,
                  style: AppTextStyles.headlineSmall.copyWith(
                    color: AppColors.primary,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 2,
                  ),
                ),
              ],
            ),
            if (outlet.hasPreparationNote) ...[
              const SizedBox(height: AppSpacing.xs),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('📝', style: TextStyle(fontSize: 12)),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: Text(
                      '${AppStrings.preparationNote}${outlet.preparationNote}',
                      style: AppTextStyles.bodySmall.copyWith(
                        color: AppColors.textSecondary,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            if (outlet.items.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.sm),
              for (final item in outlet.items) ...[
                Text(
                  item.displayName,
                  style: AppTextStyles.bodySmall.copyWith(
                    color: AppColors.textPrimary,
                  ),
                ),
                if (item.modifiers.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: AppSpacing.sm),
                    child: Text(
                      '+ ${item.modifiersSummary}',
                      style: AppTextStyles.labelSmall.copyWith(
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
              ],
            ],
          ],
        ),
      );
}

class _OutletStatusBadge extends StatelessWidget {
  const _OutletStatusBadge({required this.status});

  final String status;

  Color get _color {
    switch (status.toUpperCase()) {
      case 'ACCEPTED':
        return AppColors.info;
      case 'PREPARING':
        return AppColors.warning;
      case 'READY':
        return AppColors.success;
      case 'COLLECTED':
        return AppColors.navy;
      default:
        // PENDING and any unknown status.
        return AppColors.neutralGray;
    }
  }

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm,
          vertical: AppSpacing.xs,
        ),
        decoration: BoxDecoration(
          color: _color,
          borderRadius: BorderRadius.circular(AppSpacing.radiusFull),
        ),
        child: Text(
          status.toUpperCase(),
          style: AppTextStyles.labelSmall.copyWith(
            color: AppColors.textOnDark,
            fontWeight: FontWeight.bold,
          ),
        ),
      );
}
