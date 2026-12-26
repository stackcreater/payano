import 'package:dio/dio.dart';
import '../../../../core/config/app_config.dart';
import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';

enum DriverTripState {
  offline,
  onlineSearching,
  rideOffered,
  navigatingToPickup,
  arrivedAtPickup,
  pinVerification,
  inTrip,
  rideCompleted,
}

class DriverRideRecord {
  final String id;
  final String riderName;
  final String riderPhoto;
  final String pickupName;
  final String pickupAddress;
  final String dropName;
  final String dropAddress;
  final String startTime;
  final String endTime;
  final double distanceKm;
  final int durationMin;
  final double totalFare;
  final double driverEarnings;
  final String status; // Completed, Cancelled
  final String dateText;

  const DriverRideRecord({
    required this.id,
    required this.riderName,
    required this.riderPhoto,
    required this.pickupName,
    required this.pickupAddress,
    required this.dropName,
    required this.dropAddress,
    required this.startTime,
    required this.endTime,
    required this.distanceKm,
    required this.durationMin,
    required this.totalFare,
    required this.driverEarnings,
    this.status = 'Completed',
    required this.dateText,
  });
}

class DriverActiveRide {
  final String id;
  final String riderName;
  final String riderPhoto;
  final int passengerCount;
  final String pickupName;
  final String pickupAddress;
  final String dropName;
  final String dropAddress;
  final double pickupKm;
  final int pickupMin;
  final double dropKm;
  final int dropMin;
  final double totalFare;
  final double driverEarnings;
  final String pin;
  final String pickupNote;
  final int speedKmh;

  const DriverActiveRide({
    required this.id,
    required this.riderName,
    required this.riderPhoto,
    required this.passengerCount,
    required this.pickupName,
    required this.pickupAddress,
    required this.dropName,
    required this.dropAddress,
    required this.pickupKm,
    required this.pickupMin,
    required this.dropKm,
    required this.dropMin,
    required this.totalFare,
    required this.driverEarnings,
    required this.pin,
    required this.pickupNote,
    this.speedKmh = 21,
  });
}

class DriverProfileData {
  final String name;
  final String driverId;
  final double rating;
  final int reviewCount;
  final int ridesCompleted;
  final String collegeName;
  final String vehicleType;
  final String vehicleModel;
  final String vehicleRegNo;
  final String vehicleColor;
  final double monthlyEarnings;
  final int monthlyRides;
  final String monthlyOnlineTime;
  final String profileImage;

  const DriverProfileData({
    required this.name,
    required this.driverId,
    required this.rating,
    this.reviewCount = 0,
    required this.ridesCompleted,
    required this.collegeName,
    this.vehicleType = '',
    required this.vehicleModel,
    required this.vehicleRegNo,
    required this.vehicleColor,
    required this.monthlyEarnings,
    required this.monthlyRides,
    required this.monthlyOnlineTime,
    this.profileImage = '',
  });

  DriverProfileData copyWith({
    String? name,
    String? driverId,
    double? rating,
    int? reviewCount,
    int? ridesCompleted,
    String? collegeName,
    String? vehicleType,
    String? vehicleModel,
    String? vehicleRegNo,
    String? vehicleColor,
    double? monthlyEarnings,
    int? monthlyRides,
    String? monthlyOnlineTime,
    String? profileImage,
  }) {
    return DriverProfileData(
      name: name ?? this.name,
      driverId: driverId ?? this.driverId,
      rating: rating ?? this.rating,
      reviewCount: reviewCount ?? this.reviewCount,
      ridesCompleted: ridesCompleted ?? this.ridesCompleted,
      collegeName: collegeName ?? this.collegeName,
      vehicleType: vehicleType ?? this.vehicleType,
      vehicleModel: vehicleModel ?? this.vehicleModel,
      vehicleRegNo: vehicleRegNo ?? this.vehicleRegNo,
      vehicleColor: vehicleColor ?? this.vehicleColor,
      monthlyEarnings: monthlyEarnings ?? this.monthlyEarnings,
      monthlyRides: monthlyRides ?? this.monthlyRides,
      monthlyOnlineTime: monthlyOnlineTime ?? this.monthlyOnlineTime,
      profileImage: profileImage ?? this.profileImage,
    );
  }
}

class DriverFlowState {
  final DriverTripState tripState;
  final bool isOnline;
  final int offerTimerSeconds;
  final double todayEarnings;
  final int todayRides;
  final String onlineHours;
  final DriverActiveRide activeRide;
  final List<DriverRideRecord> ridesHistory;
  final DriverProfileData profile;

  const DriverFlowState({
    required this.tripState,
    required this.isOnline,
    required this.offerTimerSeconds,
    required this.todayEarnings,
    required this.todayRides,
    required this.onlineHours,
    required this.activeRide,
    required this.ridesHistory,
    required this.profile,
  });

  DriverFlowState copyWith({
    DriverTripState? tripState,
    bool? isOnline,
    int? offerTimerSeconds,
    double? todayEarnings,
    int? todayRides,
    String? onlineHours,
    DriverActiveRide? activeRide,
    List<DriverRideRecord>? ridesHistory,
    DriverProfileData? profile,
  }) {
    return DriverFlowState(
      tripState: tripState ?? this.tripState,
      isOnline: isOnline ?? this.isOnline,
      offerTimerSeconds: offerTimerSeconds ?? this.offerTimerSeconds,
      todayEarnings: todayEarnings ?? this.todayEarnings,
      todayRides: todayRides ?? this.todayRides,
      onlineHours: onlineHours ?? this.onlineHours,
      activeRide: activeRide ?? this.activeRide,
      ridesHistory: ridesHistory ?? this.ridesHistory,
      profile: profile ?? this.profile,
    );
  }
}

class DriverFlowNotifier extends StateNotifier<DriverFlowState> {
  Timer? _countdownTimer;

  DriverFlowNotifier()
      : super(
          const DriverFlowState(
            tripState: DriverTripState.offline,
            isOnline: false,
            offerTimerSeconds: 15,
            todayEarnings: 0.0,
            todayRides: 0,
            onlineHours: '0h 0m',
            activeRide: DriverActiveRide(
              id: '',
              riderName: '',
              riderPhoto: '',
              passengerCount: 1,
              pickupName: '',
              pickupAddress: '',
              dropName: '',
              dropAddress: '',
              pickupKm: 0.0,
              pickupMin: 0,
              dropKm: 0.0,
              dropMin: 0,
              totalFare: 0.0,
              driverEarnings: 0.0,
              pin: '',
              pickupNote: '',
              speedKmh: 0,
            ),
            ridesHistory: [],
            profile: DriverProfileData(
              name: '',
              driverId: '',
              rating: 0.0,
              reviewCount: 0,
              ridesCompleted: 0,
              collegeName: '',
              vehicleType: '',
              vehicleModel: '',
              vehicleRegNo: '',
              vehicleColor: '',
              monthlyEarnings: 0.0,
              monthlyRides: 0,
              monthlyOnlineTime: '',
              profileImage: '',
            ),
          ),
        );

  void goOnline() {
    state = state.copyWith(
      isOnline: true,
      tripState: DriverTripState.onlineSearching,
    );
    _checkForIncomingLiveRide();
  }

  Future<void> _checkForIncomingLiveRide() async {
    // 1. Check backend REST API /rides/latest for passenger's live request
    try {
      final dio = Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 3),
        receiveTimeout: const Duration(seconds: 3),
      ));
      final resp = await dio.get('${AppConfig.apiBaseUrl}/rides/latest');
      if (resp.statusCode == 200 && resp.data is Map && resp.data['status'] == 'success') {
        final ride = resp.data['ride'];
        if (ride != null && mounted && state.isOnline && state.tripState == DriverTripState.onlineSearching) {
          final pickupMap = ride['pickup'] is Map ? ride['pickup'] : {};
          final destMap = ride['destination'] is Map ? ride['destination'] : {};

          final pickupAddr = (pickupMap['address'] as String?)?.isNotEmpty == true
              ? pickupMap['address'] as String
              : 'Sona College Campus Area, Salem';
          final destAddr = (destMap['address'] as String?)?.isNotEmpty == true
              ? destMap['address'] as String
              : 'Sona College of Technology, Junction Main Road, Salem';
          final riderName = (ride['passengerName'] as String?)?.isNotEmpty == true
              ? ride['passengerName'] as String
              : 'Student Rider';
          final otp = (ride['startOtp'] as String?)?.isNotEmpty == true
              ? ride['startOtp'] as String
              : '4582';

          triggerRideOfferWithDetails(
            riderName: riderName,
            pickupName: 'Passenger Live GPS',
            pickupAddress: pickupAddr,
            dropName: 'Sona College of Technology',
            dropAddress: destAddr,
            pickupKm: 0.8,
            dropKm: 3.5,
            totalFare: 38.0,
            driverEarnings: 30.0,
            pin: otp,
          );
          return;
        }
      }
    } catch (_) {}

    // 2. Interactive simulated offer fallback after 3.5s
    Future.delayed(const Duration(milliseconds: 3500), () {
      if (mounted && state.isOnline && state.tripState == DriverTripState.onlineSearching) {
        triggerRideOffer();
      }
    });
  }

  void triggerRideOfferWithDetails({
    required String riderName,
    required String pickupName,
    required String pickupAddress,
    required String dropName,
    required String dropAddress,
    required double pickupKm,
    required double dropKm,
    required double totalFare,
    required double driverEarnings,
    required String pin,
  }) {
    _countdownTimer?.cancel();
    final updatedRide = DriverActiveRide(
      id: 'ride_${DateTime.now().millisecondsSinceEpoch}',
      riderName: riderName,
      riderPhoto: 'https://images.unsplash.com/photo-1534528741775-53994a69daeb?w=400',
      passengerCount: 1,
      pickupName: pickupName,
      pickupAddress: pickupAddress,
      dropName: dropName,
      dropAddress: dropAddress,
      pickupKm: pickupKm,
      pickupMin: (pickupKm * 3.5).round().clamp(1, 30),
      dropKm: dropKm,
      dropMin: (dropKm * 3.0).round().clamp(1, 60),
      totalFare: totalFare,
      driverEarnings: driverEarnings,
      pin: pin,
      pickupNote: "Passenger live GPS location automatically connected.",
      speedKmh: 24,
    );

    state = state.copyWith(
      activeRide: updatedRide,
      tripState: DriverTripState.rideOffered,
      offerTimerSeconds: 15,
    );

    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (state.offerTimerSeconds > 1) {
        state = state.copyWith(offerTimerSeconds: state.offerTimerSeconds - 1);
      } else {
        declineRide();
      }
    });
  }

  void goOffline() {
    _countdownTimer?.cancel();
    state = state.copyWith(
      isOnline: false,
      tripState: DriverTripState.offline,
    );
  }

  void triggerRideOffer() {
    _countdownTimer?.cancel();
    state = state.copyWith(
      tripState: DriverTripState.rideOffered,
      offerTimerSeconds: 15,
    );
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (state.offerTimerSeconds > 1) {
        state = state.copyWith(offerTimerSeconds: state.offerTimerSeconds - 1);
      } else {
        declineRide();
      }
    });
  }

  void acceptRide() {
    _countdownTimer?.cancel();
    state = state.copyWith(
      tripState: DriverTripState.navigatingToPickup,
    );
  }

  void declineRide() {
    _countdownTimer?.cancel();
    state = state.copyWith(
      tripState: DriverTripState.onlineSearching,
    );
  }

  void arrivedAtPickup() {
    state = state.copyWith(
      tripState: DriverTripState.arrivedAtPickup,
    );
  }

  void openPinModal() {
    state = state.copyWith(
      tripState: DriverTripState.pinVerification,
    );
  }

  void closePinModal() {
    state = state.copyWith(
      tripState: DriverTripState.arrivedAtPickup,
    );
  }

  bool verifyPinAndStartRide(String enteredPin) {
    if (enteredPin.trim() == state.activeRide.pin) {
      state = state.copyWith(
        tripState: DriverTripState.inTrip,
      );
      return true;
    }
    return false;
  }

  void endRide() {
    state = state.copyWith(
      tripState: DriverTripState.rideCompleted,
    );
  }

  void finishTripAndReturnHome() {
    final earned = state.activeRide.driverEarnings;
    final newTodayEarnings = state.todayEarnings + earned;
    final newTodayRides = state.todayRides + 1;

    final newRideRecord = DriverRideRecord(
      id: 'R${DateTime.now().millisecondsSinceEpoch % 10000}',
      riderName: state.activeRide.riderName,
      riderPhoto: state.activeRide.riderPhoto,
      pickupName: state.activeRide.pickupName,
      pickupAddress: state.activeRide.pickupAddress.replaceAll('\n', ', '),
      dropName: state.activeRide.dropName,
      dropAddress: state.activeRide.dropAddress,
      startTime: '10:24 AM',
      endTime: '10:36 AM',
      distanceKm: state.activeRide.dropKm,
      durationMin: state.activeRide.dropMin,
      totalFare: state.activeRide.totalFare,
      driverEarnings: state.activeRide.driverEarnings,
      dateText: 'Today, 12 Aug 2026',
    );

    final updatedHistory = [newRideRecord, ...state.ridesHistory];
    final updatedProfile = state.profile.copyWith(
      ridesCompleted: state.profile.ridesCompleted + 1,
      monthlyRides: state.profile.monthlyRides + 1,
      monthlyEarnings: state.profile.monthlyEarnings + earned,
    );

    state = state.copyWith(
      todayEarnings: newTodayEarnings,
      todayRides: newTodayRides,
      ridesHistory: updatedHistory,
      profile: updatedProfile,
      tripState: DriverTripState.onlineSearching,
    );
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    super.dispose();
  }
}

final driverFlowProvider = StateNotifierProvider<DriverFlowNotifier, DriverFlowState>((ref) {
  return DriverFlowNotifier();
});
