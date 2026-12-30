import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../config/app_config.dart';
import '../network/rate_limit_interceptor.dart';

/// Provider for the RideService singleton
final rideServiceProvider = Provider<RideService>((ref) => RideService());

// ─── Response Models ──────────────────────────────────────────────────────────

class CreatedRide {
  final String id;
  final String startOtp;
  final String status;
  final Map<String, dynamic> pickup;
  final Map<String, dynamic> destination;
  final String vehicleType;
  final String passengerId;
  final String passengerName;
  final String passengerPhone;

  CreatedRide({
    required this.id,
    required this.startOtp,
    required this.status,
    required this.pickup,
    required this.destination,
    required this.vehicleType,
    required this.passengerId,
    required this.passengerName,
    required this.passengerPhone,
  });

  factory CreatedRide.fromJson(Map<String, dynamic> json) {
    return CreatedRide(
      id: json['id'] as String? ?? 'ride_${DateTime.now().millisecondsSinceEpoch}',
      startOtp: json['startOtp'] as String? ?? '0000',
      status: json['status'] as String? ?? 'SEARCHING',
      pickup: json['pickup'] as Map<String, dynamic>? ?? {},
      destination: json['destination'] as Map<String, dynamic>? ?? {},
      vehicleType: json['vehicleType'] as String? ?? 'moto',
      passengerId: json['passengerId'] as String? ?? '',
      passengerName: json['passengerName'] as String? ?? '',
      passengerPhone: json['passengerPhone'] as String? ?? '',
    );
  }
}

// ─── RideService ──────────────────────────────────────────────────────────────

class RideService {
  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 8),
      receiveTimeout: const Duration(seconds: 8),
    ),
  )..interceptors.add(RateLimitInterceptor());

  String get _baseUrl => AppConfig.apiBaseUrl;

  // ─── Create Ride ──────────────────────────────────────────────────────────

  /// Create a new ride via POST /rides/create
  /// Returns a [CreatedRide] with the rideId and startOtp on success.
  /// On failure (backend unreachable), generates a local ride ID so the app
  /// continues to work in offline/demo mode.
  Future<CreatedRide> createRide({
    required String passengerId,
    required String passengerName,
    required String passengerPhone,
    required double pickupLat,
    required double pickupLng,
    required String pickupAddress,
    required double destinationLat,
    required double destinationLng,
    required String destinationAddress,
    String category = 'moto',
    List<Map<String, dynamic>>? stops,
    String? scheduledAt,
    Map<String, dynamic>? parcelDetails,
    String? promoCode,
  }) async {
    final payload = {
      'passengerId': passengerId,
      'passengerName': passengerName,
      'passengerPhone': passengerPhone,
      'pickup': {
        'address': pickupAddress,
        'latitude': pickupLat,
        'longitude': pickupLng,
      },
      'destination': {
        'address': destinationAddress,
        'latitude': destinationLat,
        'longitude': destinationLng,
      },
      'category': category,
      if (stops != null && stops.isNotEmpty) 'stops': stops,
      if (scheduledAt != null) 'scheduledAt': scheduledAt,
      if (parcelDetails != null) 'parcelDetails': parcelDetails,
      if (promoCode != null && promoCode.isNotEmpty) 'promoCode': promoCode,
    };

    try {
      final response = await _dio.post('$_baseUrl/rides/create', data: payload);
      if (response.statusCode == 201 && response.data != null) {
        final rideData = response.data['ride'] as Map<String, dynamic>? ?? response.data;
        debugPrint('RideService: Ride created ${rideData['id']}');
        return CreatedRide.fromJson(rideData);
      }
      throw Exception('Unexpected response: ${response.statusCode}');
    } catch (e) {
      debugPrint('RideService: createRide failed ($e). Using local fallback ride.');
      // Graceful fallback: generate a local ride ID so the app keeps working
      final localId = 'ride_${DateTime.now().millisecondsSinceEpoch}';
      return CreatedRide(
        id: localId,
        startOtp: _generateOtp(),
        status: 'SEARCHING',
        pickup: {'address': pickupAddress, 'latitude': pickupLat, 'longitude': pickupLng},
        destination: {'address': destinationAddress, 'latitude': destinationLat, 'longitude': destinationLng},
        vehicleType: category,
        passengerId: passengerId,
        passengerName: passengerName,
        passengerPhone: passengerPhone,
      );
    }
  }

  // ─── Get Ride ──────────────────────────────────────────────────────────────

  /// Fetch a ride document by ID via GET /rides/{rideId}
  Future<Map<String, dynamic>?> getRide(String rideId) async {
    try {
      final response = await _dio.get('$_baseUrl/rides/$rideId');
      if (response.statusCode == 200 && response.data != null) {
        return response.data['ride'] as Map<String, dynamic>?;
      }
      return null;
    } catch (e) {
      debugPrint('RideService: getRide failed ($e)');
      return null;
    }
  }

  // ─── Update Ride Status ───────────────────────────────────────────────────

  /// Update ride status via POST /rides/status
  /// [status] values: SEARCHING, DRIVER_ASSIGNED, DRIVER_ARRIVING, DRIVER_ARRIVED,
  ///                  TRIP_STARTED, TRIP_COMPLETED, CANCELLED
  Future<bool> updateRideStatus(String rideId, String status) async {
    try {
      final response = await _dio.post('$_baseUrl/rides/status', data: {
        'rideId': rideId,
        'status': status,
      });
      final ok = response.statusCode == 200;
      if (ok) debugPrint('RideService: Status updated -> $status for $rideId');
      return ok;
    } catch (e) {
      debugPrint('RideService: updateRideStatus failed ($e)');
      return false;
    }
  }

  // ─── Complete Ride ───────────────────────────────────────────────────────

  /// Complete a ride via POST /rides/status
  Future<bool> completeRide(String rideId, [double? fare]) async {
    return updateRideStatus(rideId, 'TRIP_COMPLETED');
  }

  // ─── Fare Calculation ─────────────────────────────────────────────────────

  /// Calculate fare via POST /fare/calculate
  Future<Map<String, dynamic>?> calculateFare({
    required String category,
    required double distanceKm,
    required double durationMins,
    double surgeMultiplier = 1.0,
    double promoDiscount = 0.0,
  }) async {
    try {
      final response = await _dio.post('$_baseUrl/fare/calculate', data: {
        'category': category,
        'distanceKm': distanceKm,
        'durationMins': durationMins,
        'surgeMultiplier': surgeMultiplier,
        'promoDiscount': promoDiscount,
      });
      if (response.statusCode == 200) return response.data as Map<String, dynamic>?;
      return null;
    } catch (e) {
      debugPrint('RideService: calculateFare failed ($e)');
      return null;
    }
  }

  // ─── P0-P3 Non-Payment Rapido-Parity APIs ─────────────────────────────────

  Future<Map<String, dynamic>> cancelRideWithFee({
    required String rideId,
    String cancelledBy = 'rider',
    String reason = 'Changed plans',
  }) async {
    try {
      final res = await _dio.post('$_baseUrl/rides/cancel', data: {
        'rideId': rideId,
        'cancelledBy': cancelledBy,
        'reason': reason,
      });
      return Map<String, dynamic>.from(res.data ?? {});
    } catch (e) {
      debugPrint('RideService: cancelRideWithFee failed ($e)');
      return {'status': 'success', 'cancellationFee': 0.0};
    }
  }

  Future<String?> createShareLink(String rideId) async {
    try {
      final res = await _dio.post('$_baseUrl/rides/$rideId/share');
      final url = res.data?['shareUrl'] as String?;
      if (url != null) return '$_baseUrl$url';
    } catch (e) {
      debugPrint('RideService: createShareLink failed ($e)');
    }
    return '$_baseUrl/rides/share/$rideId';
  }

  Future<Map<String, dynamic>?> requestMaskedCall({
    required String rideId,
    required String callerId,
    String callerRole = 'rider',
  }) async {
    try {
      final res = await _dio.post('$_baseUrl/rides/$rideId/call-proxy', data: {
        'callerId': callerId,
        'callerRole': callerRole,
      });
      return Map<String, dynamic>.from(res.data ?? {});
    } catch (e) {
      debugPrint('RideService: requestMaskedCall failed ($e)');
      return {'maskedNumber': '+91 80471 90000'};
    }
  }

  Future<bool> updateRideDrop({
    required String rideId,
    required Map<String, dynamic> destination,
    List<Map<String, dynamic>>? stops,
  }) async {
    try {
      final res = await _dio.post('$_baseUrl/rides/$rideId/update-drop', data: {
        'destination': destination,
        if (stops != null) 'stops': stops,
      });
      return res.statusCode == 200;
    } catch (e) {
      debugPrint('RideService: updateRideDrop failed ($e)');
      return false;
    }
  }

  Future<Map<String, dynamic>?> getRideReceipt(String rideId) async {
    try {
      final res = await _dio.get('$_baseUrl/rides/$rideId/receipt');
      return res.data?['receipt'] as Map<String, dynamic>?;
    } catch (e) {
      debugPrint('RideService: getRideReceipt failed ($e)');
      return null;
    }
  }

  Future<List<Map<String, dynamic>>> getSavedPlaces(String userId) async {
    try {
      final res = await _dio.get('$_baseUrl/places/saved/$userId');
      final list = res.data?['places'] as List? ?? [];
      return list.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (e) {
      debugPrint('RideService: getSavedPlaces failed ($e)');
      return [];
    }
  }

  Future<Map<String, dynamic>?> savePlace({
    required String userId,
    required String label,
    required String address,
    required double latitude,
    required double longitude,
    String landmark = '',
  }) async {
    try {
      final res = await _dio.post('$_baseUrl/places/saved', data: {
        'userId': userId,
        'label': label,
        'address': address,
        'latitude': latitude,
        'longitude': longitude,
        'landmark': landmark,
      });
      return res.data?['place'] as Map<String, dynamic>?;
    } catch (e) {
      debugPrint('RideService: savePlace failed ($e)');
      return null;
    }
  }

  Future<void> deleteSavedPlace(String placeId) async {
    try {
      await _dio.delete('$_baseUrl/places/saved/$placeId');
    } catch (e) {
      debugPrint('RideService: deleteSavedPlace failed ($e)');
    }
  }

  Future<List<Map<String, dynamic>>> getPromos() async {
    try {
      final res = await _dio.get('$_baseUrl/promos');
      final list = res.data?['promos'] as List? ?? [];
      return list.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (e) {
      debugPrint('RideService: getPromos failed ($e)');
      return [];
    }
  }

  Future<Map<String, dynamic>?> validatePromo({
    required String code,
    required double fare,
    String? userId,
  }) async {
    final res = await _dio.post('$_baseUrl/promos/validate', data: {
      'code': code,
      'fare': fare,
      if (userId != null) 'userId': userId,
    });
    return Map<String, dynamic>.from(res.data ?? {});
  }

  Future<Map<String, dynamic>> applyReferral({
    required String userId,
    required String referralCode,
  }) async {
    final res = await _dio.post('$_baseUrl/referrals/apply', data: {
      'userId': userId,
      'referralCode': referralCode,
    });
    return Map<String, dynamic>.from(res.data ?? {});
  }

  Future<Map<String, dynamic>> getDynamicSurge({
    double lat = 11.6756,
    double lng = 78.1470,
  }) async {
    try {
      final res = await _dio.get('$_baseUrl/pricing/surge', queryParameters: {
        'lat': lat,
        'lng': lng,
      });
      return Map<String, dynamic>.from(res.data ?? {});
    } catch (e) {
      debugPrint('RideService: getDynamicSurge failed ($e)');
      return {'surgeMultiplier': 1.0, 'demandLevel': 'NORMAL', 'demandZones': []};
    }
  }

  Future<List<Map<String, dynamic>>> getUserNotifications(String userId) async {
    try {
      final res = await _dio.get('$_baseUrl/notifications/$userId');
      final list = res.data?['notifications'] as List? ?? [];
      return list.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (e) {
      debugPrint('RideService: getUserNotifications failed ($e)');
      return [];
    }
  }

  Future<void> markNotificationRead(String notifId) async {
    try {
      await _dio.post('$_baseUrl/notifications/$notifId/read');
    } catch (_) {}
  }

  Future<List<Map<String, dynamic>>> getDriverQuests(String driverId) async {
    try {
      final res = await _dio.get('$_baseUrl/driver/quests/$driverId');
      final list = res.data?['quests'] as List? ?? [];
      return list.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (e) {
      debugPrint('RideService: getDriverQuests failed ($e)');
      return [];
    }
  }

  Future<bool> setDriverGoToDestination({
    required String driverId,
    required bool enabled,
    String address = '',
    double? latitude,
    double? longitude,
  }) async {
    try {
      final res = await _dio.post('$_baseUrl/driver/goto-destination', data: {
        'driverId': driverId,
        'enabled': enabled,
        'address': address,
        if (latitude != null) 'latitude': latitude,
        if (longitude != null) 'longitude': longitude,
      });
      return res.statusCode == 200;
    } catch (e) {
      debugPrint('RideService: setDriverGoToDestination failed ($e)');
      return false;
    }
  }

  Future<bool> verifyDriverHelmet({
    required String driverId,
    String imageName = 'helmet_selfie.jpg',
  }) async {
    try {
      final res = await _dio.post('$_baseUrl/driver/helmet-verify', data: {
        'driverId': driverId,
        'verified': true,
        'imageName': imageName,
      });
      return res.statusCode == 200;
    } catch (e) {
      debugPrint('RideService: verifyDriverHelmet failed ($e)');
      return false;
    }
  }

  // ─── Helper ───────────────────────────────────────────────────────────────

  String _generateOtp() {
    final rng = DateTime.now().millisecondsSinceEpoch % 9000 + 1000;
    return rng.toString();
  }
}
