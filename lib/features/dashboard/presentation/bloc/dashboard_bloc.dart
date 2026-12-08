import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:rsc_rider/core/constants/app_strings.dart';
import 'package:rsc_rider/core/mock/mock_dashboard.dart';
import 'package:rsc_rider/core/storage/local_storage.dart';
import 'package:rsc_rider/features/dashboard/domain/usecases/set_availability_use_case.dart';
import 'package:rsc_rider/features/dashboard/presentation/bloc/dashboard_event.dart';
import 'package:rsc_rider/features/dashboard/presentation/bloc/dashboard_state.dart';
import 'package:rsc_rider/features/delivery/presentation/cubit/active_orders_cubit.dart';
import 'package:rsc_rider/features/profile/domain/usecases/get_rider_profile_usecase.dart';

class DashboardBloc extends Bloc<DashboardEvent, DashboardState> {
  DashboardBloc({
    required this._localStorage,
    required this._getRiderProfile,
    required this._setAvailability,
    required this._activeOrdersCubit,
  }) : super(const DashboardInitial()) {
    on<DashboardStarted>(_onStarted);
    on<DashboardAvailabilityToggled>(_onAvailabilityToggled);
  }

  final LocalStorage _localStorage;
  final GetRiderProfileUsecase _getRiderProfile;
  final SetAvailabilityUseCase _setAvailability;
  final ActiveOrdersCubit _activeOrdersCubit;

  Future<void> _onStarted(
    DashboardStarted event,
    Emitter<DashboardState> emit,
  ) async {
    emit(const DashboardLoading());
    try {
      final riderName = await _resolveRiderName();
      // Restore the rider's last availability choice — like a regular
      // ride-hailing driver app, it persists across restarts until they
      // explicitly toggle it, instead of resetting to offline every launch.
      final wasOnline = await _localStorage.getOnlineStatus();
      emit(
        DashboardLoaded(
          riderName: riderName,
          riderInitials: _initialsOf(riderName),
          isOnline: wasOnline,
          nearbyKitchens: wasOnline ? MockDashboard.nearbyKitchens : const [],
        ),
      );
      if (wasOnline) {
        await _reconcileAvailabilityOnStartup(emit);
      }
    } catch (e) {
      emit(DashboardError(e.toString()));
    }
  }

  // Re-confirms the restored "online" state with the backend so local and
  // server state never silently drift (e.g. if the backend expired it while
  // the app was closed). Runs quietly — a failure here just leaves the
  // rider showing online locally until their next toggle or app restart.
  Future<void> _reconcileAvailabilityOnStartup(
    Emitter<DashboardState> emit,
  ) async {
    try {
      final isAvailable = await _setAvailability(isAvailable: true);
      await _localStorage.saveOnlineStatus(isAvailable);

      final latest = state;
      if (latest is! DashboardLoaded) return;
      emit(
        latest.copyWith(
          isOnline: isAvailable,
          nearbyKitchens: isAvailable ? MockDashboard.nearbyKitchens : const [],
        ),
      );
      if (isAvailable) {
        unawaited(_activeOrdersCubit.loadAssignedOrders());
      }
    } catch (_) {
      // Offline/flaky network at launch — keep the locally-persisted state.
    }
  }

  Future<void> _onAvailabilityToggled(
    DashboardAvailabilityToggled event,
    Emitter<DashboardState> emit,
  ) async {
    final current = state;
    if (current is! DashboardLoaded) return;
    // A previous toggle is still confirming with the backend — ignore.
    if (current.isTogglingAvailability) return;

    final wasOnline = current.isOnline;
    final goingOnline = event.isOnline;

    // Optimistic: flip the switch immediately, confirm with the API after.
    emit(
      current.copyWith(
        isOnline: goingOnline,
        isTogglingAvailability: true,
        nearbyKitchens: goingOnline ? MockDashboard.nearbyKitchens : const [],
        clearAvailabilityError: true,
      ),
    );

    try {
      // The backend's isAvailable is the source of truth for the final state.
      final isAvailable = await _setAvailability(isAvailable: goingOnline);
      await _localStorage.saveOnlineStatus(isAvailable);

      if (isAvailable) {
        // Seed the assigned-orders list the moment the rider comes online;
        // socket events keep it fresh from here (there is no polling loop).
        unawaited(_activeOrdersCubit.loadAssignedOrders());
      }

      final latest = state;
      if (latest is! DashboardLoaded) return;
      emit(
        latest.copyWith(
          isOnline: isAvailable,
          isTogglingAvailability: false,
          nearbyKitchens: isAvailable ? MockDashboard.nearbyKitchens : const [],
        ),
      );
    } catch (_) {
      // Revert the optimistic flip; the screen shows availabilityError as a
      // snackbar.
      final latest = state;
      if (latest is! DashboardLoaded) return;
      emit(
        latest.copyWith(
          isOnline: wasOnline,
          isTogglingAvailability: false,
          nearbyKitchens: wasOnline ? MockDashboard.nearbyKitchens : const [],
          availabilityError: AppStrings.couldNotUpdateAvailability,
        ),
      );
    }
  }

  // Fetches the rider's real name from the profile endpoint and caches it
  // locally so the greeting still has something to show if a later refetch
  // (e.g. after an app restart with a flaky connection) fails.
  Future<String> _resolveRiderName() async {
    try {
      final profile = await _getRiderProfile();
      await _localStorage.saveRiderName(profile.name);
      return profile.name;
    } catch (_) {
      return await _localStorage.getRiderName() ?? 'Rider';
    }
  }

  // First letter of each word in the name, max 2 characters.
  String _initialsOf(String name) {
    final words = name.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
    return words.take(2).map((w) => w[0].toUpperCase()).join();
  }
}
