import 'dart:async';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../../shared/models/ride_model.dart';
import '../../../shared/models/driver_model.dart';
import '../../../shared/models/two_wheeler_category.dart';
import '../../../core/services/location_service.dart';
import '../../../core/services/ride_service.dart';

class RideState {
  final LocationPoint? pickup;
  final LocationPoint? destination;
  final TwoWheelerCategory selectedCategory;
  final RideModel? currentRide;
  final DriverModel? assignedDriver;
  final String activePromoCode;
  final double discountAmount;
  final bool isLoading;
  final String? errorMessage;

  RideState({
    this.pickup,
    this.destination,
    required this.selectedCategory,
    this.currentRide,
    this.assignedDriver,
    this.activePromoCode = '',
    this.discountAmount = 0.0,
    this.isLoading = false,
    this.errorMessage,
  });

  RideState copyWith({
    LocationPoint? pickup,
    LocationPoint? destination,
    TwoWheelerCategory? selectedCategory,
    RideModel? currentRide,
    DriverModel? assignedDriver,
    String? activePromoCode,
    double? discountAmount,
    bool? isLoading,
    String? errorMessage,
    bool clearRide = false,
  }) {
    return RideState(
      pickup: pickup ?? this.pickup,
      destination: destination ?? this.destination,
      selectedCategory: selectedCategory ?? this.selectedCategory,
      currentRide: clearRide ? null : (currentRide ?? this.currentRide),
      assignedDriver: clearRide ? null : (assignedDriver ?? this.assignedDriver),
      activePromoCode: activePromoCode ?? this.activePromoCode,
      discountAmount: discountAmount ?? this.discountAmount,
      isLoading: isLoading ?? this.isLoading,
      errorMessage: errorMessage,
    );
  }
}

final rideNotifierProvider = StateNotifierProvider<RideNotifier, RideState>((ref) {
  final locationService = ref.watch(locationServiceProvider);
  final rideService = ref.watch(rideServiceProvider);
  return RideNotifier(locationService, rideService);
});

class RideNotifier extends StateNotifier<RideState> {
  final LocationService _locationService;
  final RideService _rideService;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _rideSub;
  Timer? _pollTimer;

  RideNotifier(this._locationService, this._rideService)
      : super(
          RideState(
            pickup: LocationPoint(
              address: 'Fetching current location...',
              latitude: 11.6643,
              longitude: 78.1460,
              landmark: 'Live Mobile Location',
            ),
            destination: null,
            selectedCategory: TwoWheelerCategory.categories[1], // Payano Moto default
          ),
        );

  void updateLiveLocation({required double latitude, required double longitude, required String address}) {
    state = state.copyWith(
      pickup: LocationPoint(
        address: address,
        latitude: latitude,
        longitude: longitude,
        landmark: 'Live GPS Location',
      ),
    );
  }

  void setPickup(LocationPoint point) {
    state = state.copyWith(pickup: point);
  }

  void setDestination(LocationPoint point) {
    state = state.copyWith(destination: point);
  }

  void selectCategory(TwoWheelerCategory category) {
    state = state.copyWith(selectedCategory: category);
  }

  void applyPromoCode(String code) {
    if (code.toUpperCase() == 'PAYANO50') {
      state = state.copyWith(activePromoCode: 'PAYANO50', discountAmount: 25.0);
    } else if (code.toUpperCase() == 'FIRSTBIKE') {
      state = state.copyWith(activePromoCode: 'FIRSTBIKE', discountAmount: 30.0);
    } else {
      state = state.copyWith(errorMessage: 'Invalid promo code');
    }
  }

  Future<void> requestRide({required String passengerName, required String passengerPhone}) async {
    if (state.pickup == null || state.destination == null) return;

    state = state.copyWith(isLoading: true);

    final distanceKm = _locationService.calculateDistanceKm(
      state.pickup!.latitude,
      state.pickup!.longitude,
      state.destination!.latitude,
      state.destination!.longitude,
    );

    final durationMins = (distanceKm * 2.8).clamp(3.0, 90.0);
    final rawFare = state.selectedCategory.calculateFare(
      distanceKm: distanceKm,
      durationMins: durationMins,
    );

    final finalFare = (rawFare - state.discountAmount).clamp(20.0, 5000.0);

    String realUid = FirebaseAuth.instance.currentUser?.uid ?? '';
    if (realUid.isEmpty) {
      try {
        const storage = FlutterSecureStorage();
        realUid = (await storage.read(key: 'user_uid')) ?? '';
      } catch (_) {}
    }
    if (realUid.isEmpty) {
      state = state.copyWith(isLoading: false, errorMessage: 'Please log in to book a ride.');
      return;
    }

    try {
      // Call REST backend POST /rides/create
      final createdRide = await _rideService.createRide(
        passengerId: realUid,
        passengerName: passengerName,
        passengerPhone: passengerPhone,
        pickupLat: state.pickup!.latitude,
        pickupLng: state.pickup!.longitude,
        pickupAddress: state.pickup!.address,
        destinationLat: state.destination!.latitude,
        destinationLng: state.destination!.longitude,
        destinationAddress: state.destination!.address,
        category: state.selectedCategory.id,
      );

      final newRide = RideModel(
        id: createdRide.id,
        passengerId: createdRide.passengerId.isNotEmpty ? createdRide.passengerId : realUid,
        passengerName: passengerName,
        passengerPhone: passengerPhone,
        vehicleType: state.selectedCategory.type,
        pickup: state.pickup!,
        destination: state.destination!,
        distanceKm: double.parse(distanceKm.toStringAsFixed(1)),
        durationMinutes: double.parse(durationMins.toStringAsFixed(0)),
        estimatedFare: double.parse(finalFare.toStringAsFixed(0)),
        finalFare: double.parse(finalFare.toStringAsFixed(0)),
        status: RideStatus.searching,
        startOtp: createdRide.startOtp,
      );

      state = state.copyWith(
        currentRide: newRide,
        isLoading: false,
      );

      // Listen for real Paakan driver acceptance (no simulated/automatic acceptance)
      _listenForRealDriverAcceptance(createdRide.id);
    } catch (e) {
      state = state.copyWith(
        isLoading: false,
        errorMessage: 'Unable to create ride request: $e',
      );
    }
  }

  void _listenForRealDriverAcceptance(String rideId) {
    _rideSub?.cancel();
    _pollTimer?.cancel();

    void handleRideSnapshot(Map<String, dynamic> data) {
      if (state.currentRide == null) return;
      final statusStr = (data['status'] ?? '').toString().trim().toUpperCase();
      final driverId = (data['driverId'] ?? '').toString().trim();

      if (statusStr == 'CANCELLED') {
        cancelRide('Ride cancelled');
        return;
      }

      if (driverId.isNotEmpty &&
          (statusStr == 'DRIVER_ASSIGNED' ||
              statusStr == 'ACCEPTED' ||
              statusStr == 'DRIVER_ARRIVING' ||
              statusStr == 'DRIVER_ARRIVED' ||
              statusStr == 'TRIP_STARTED' ||
              statusStr == 'TRIP_COMPLETED')) {
        final vMap = data['driverVehicle'] is Map
            ? Map<String, dynamic>.from(data['driverVehicle'] as Map)
            : <String, dynamic>{};
        final driver = DriverModel(
          id: driverId,
          userId: driverId,
          name: (data['driverName'] ?? 'Payano Paakan').toString(),
          phone: (data['driverPhone'] ?? '').toString(),
          profileImage: (data['driverPhoto'] ?? '').toString(),
          isOnline: true,
          isAvailable: false,
          vehicle: VehicleDetails.fromMap(vMap),
          rating: (vMap['rating'] as num?)?.toDouble() ?? 5.0,
        );

        final mappedStatus = switch (statusStr) {
          'DRIVER_ARRIVED' => RideStatus.driverArrived,
          'TRIP_STARTED' => RideStatus.tripStarted,
          'TRIP_COMPLETED' => RideStatus.tripCompleted,
          _ => RideStatus.driverArriving,
        };

        final updatedRide = RideModel(
          id: state.currentRide!.id,
          passengerId: state.currentRide!.passengerId,
          driverId: driver.id,
          passengerName: state.currentRide!.passengerName,
          passengerPhone: state.currentRide!.passengerPhone,
          driverName: driver.name,
          driverPhone: driver.phone,
          driverProfileImage: driver.profileImage,
          driverVehicle: driver.vehicle,
          vehicleType: state.currentRide!.vehicleType,
          pickup: state.currentRide!.pickup,
          destination: state.currentRide!.destination,
          distanceKm: state.currentRide!.distanceKm,
          durationMinutes: state.currentRide!.durationMinutes,
          estimatedFare: state.currentRide!.estimatedFare,
          finalFare: (data['finalFare'] as num?)?.toDouble() ?? state.currentRide!.finalFare,
          status: mappedStatus,
          startOtp: (data['startOtp'] ?? state.currentRide!.startOtp).toString(),
        );

        state = state.copyWith(
          currentRide: updatedRide,
          assignedDriver: driver,
        );
      }
    }

    _rideSub = FirebaseFirestore.instance
        .collection('rides')
        .doc(rideId)
        .snapshots()
        .listen((snap) {
      if (snap.exists && snap.data() != null) {
        handleRideSnapshot(snap.data()!);
      }
    }, onError: (e) {
      debugPrint('RideNotifier: Firestore ride listener warning: $e');
    });

    // Backend REST polling fallback in case Firestore listener is delayed
    _pollTimer = Timer.periodic(const Duration(seconds: 4), (_) async {
      final rideData = await _rideService.getRide(rideId);
      if (rideData != null) {
        handleRideSnapshot(rideData);
      }
    });
  }

  void updateRideStatus(RideStatus newStatus) {
    if (state.currentRide == null) return;

    final updatedRide = RideModel(
      id: state.currentRide!.id,
      passengerId: state.currentRide!.passengerId,
      driverId: state.currentRide!.driverId,
      passengerName: state.currentRide!.passengerName,
      passengerPhone: state.currentRide!.passengerPhone,
      driverName: state.currentRide!.driverName,
      driverPhone: state.currentRide!.driverPhone,
      driverProfileImage: state.currentRide!.driverProfileImage,
      driverVehicle: state.currentRide!.driverVehicle,
      vehicleType: state.currentRide!.vehicleType,
      pickup: state.currentRide!.pickup,
      destination: state.currentRide!.destination,
      distanceKm: state.currentRide!.distanceKm,
      durationMinutes: state.currentRide!.durationMinutes,
      estimatedFare: state.currentRide!.estimatedFare,
      finalFare: state.currentRide!.finalFare,
      status: newStatus,
      startOtp: state.currentRide!.startOtp,
      paymentMethod: state.currentRide!.paymentMethod,
      isPaid: newStatus == RideStatus.tripCompleted ? true : state.currentRide!.isPaid,
      startedAt: newStatus == RideStatus.tripStarted ? DateTime.now() : state.currentRide!.startedAt,
      completedAt: newStatus == RideStatus.tripCompleted ? DateTime.now() : state.currentRide!.completedAt,
    );

    state = state.copyWith(currentRide: updatedRide);
  }

  void cancelRide(String reason) {
    _rideSub?.cancel();
    _pollTimer?.cancel();
    if (state.currentRide != null) {
      _rideService.updateRideStatus(state.currentRide!.id, 'CANCELLED');
      updateRideStatus(RideStatus.cancelled);
    }
    state = state.copyWith(clearRide: true);
  }

  void resetRide() {
    _rideSub?.cancel();
    _pollTimer?.cancel();
    state = state.copyWith(clearRide: true, destination: null);
  }

  @override
  void dispose() {
    _rideSub?.cancel();
    _pollTimer?.cancel();
    super.dispose();
  }
}
