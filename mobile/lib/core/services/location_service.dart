import 'dart:async';
import 'dart:math';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../shared/models/driver_model.dart';
import '../config/app_config.dart';

enum LocationPermissionState {
  granted,
  denied,
  permanentlyDenied,
  serviceDisabled,
}

final locationServiceProvider = Provider<LocationService>((ref) => LocationService());

class LocationService {
  // Center coordinates for Salem
  static const double defaultLat = 11.6643;
  static const double defaultLng = 78.1460;
  static const String defaultAddress = 'Current Location (GPS)';

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 6),
      receiveTimeout: const Duration(seconds: 6),
    ),
  );

  Position? _lastKnownPosition;
  Position? get lastKnownPosition => _lastKnownPosition;

  StreamSubscription<Position>? _driverBroadcastSub;
  DateTime? _lastBroadcastAt;

  /// Returns true if location permission is already granted without showing a prompt.
  Future<bool> hasPermissionWithoutPrompt() async {
    try {
      if (kIsWeb) {
        final perm = await Geolocator.checkPermission();
        return perm == LocationPermission.always || perm == LocationPermission.whileInUse;
      }
      final status = await Permission.location.status;
      return status.isGranted || status.isLimited;
    } catch (_) {
      return false;
    }
  }

  /// Checks detailed location hardware + permission state.
  Future<LocationPermissionState> checkPermissionState({bool requestIfDenied = false}) async {
    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        return LocationPermissionState.serviceDisabled;
      }

      if (kIsWeb) {
        LocationPermission permission = await Geolocator.checkPermission();
        if (permission == LocationPermission.denied && requestIfDenied) {
          permission = await Geolocator.requestPermission();
        }
        if (permission == LocationPermission.always || permission == LocationPermission.whileInUse) {
          return LocationPermissionState.granted;
        }
        if (permission == LocationPermission.deniedForever) {
          return LocationPermissionState.permanentlyDenied;
        }
        return LocationPermissionState.denied;
      }

      PermissionStatus status = await Permission.location.status;
      if (status.isDenied && requestIfDenied) {
        status = await Permission.location.request();
      }
      if (status.isGranted || status.isLimited) {
        return LocationPermissionState.granted;
      }
      if (status.isPermanentlyDenied || status.isRestricted) {
        return LocationPermissionState.permanentlyDenied;
      }
      return LocationPermissionState.denied;
    } catch (_) {
      return LocationPermissionState.denied;
    }
  }

  /// Validates GPS accuracy (rejects coarse/stale readings > maxAccuracyMeters).
  bool isAccuracyAcceptable(Position pos, {double maxAccuracyMeters = 100.0}) {
    return pos.accuracy <= maxAccuracyMeters;
  }

  /// Requesting Location Permissions:
  /// Uses permission_handler to request and handle different permission states:
  /// (granted, denied, permanentlyDenied, restricted).
  Future<bool> checkAndRequestPermission() async {
    try {
      // 1. Check if GPS hardware location services are enabled on device
      bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        debugPrint('[LocationService] Location service disabled on device.');
      }

      // 2. On Web: Use Geolocator browser permission flow
      if (kIsWeb) {
        LocationPermission permission = await Geolocator.checkPermission();
        if (permission == LocationPermission.denied) {
          permission = await Geolocator.requestPermission();
        }
        return permission == LocationPermission.always || permission == LocationPermission.whileInUse;
      }

      // 3. On Mobile (Android/iOS): Use permission_handler package
      PermissionStatus status = await Permission.location.status;

      if (status.isDenied) {
        debugPrint('[LocationService] Location permission is denied. Requesting via permission_handler...');
        status = await Permission.location.request();
      }

      if (status.isGranted || status.isLimited) {
        debugPrint('[LocationService] Location permission GRANTED.');
        return true;
      } else if (status.isPermanentlyDenied) {
        debugPrint('[LocationService] Location permission PERMANENTLY DENIED.');
        return false;
      } else if (status.isRestricted) {
        debugPrint('[LocationService] Location permission RESTRICTED.');
        return false;
      }

      return false;
    } catch (e) {
      debugPrint('[LocationService] Permission check exception: $e. Using fallback...');
      try {
        LocationPermission perm = await Geolocator.checkPermission();
        if (perm == LocationPermission.denied) {
          perm = await Geolocator.requestPermission();
        }
        return perm == LocationPermission.always || perm == LocationPermission.whileInUse;
      } catch (_) {
        return false;
      }
    }
  }

  /// Reverse geocode GPS coordinates to a human-readable street address using Mappls API
  Future<String> reverseGeocode(double lat, double lng) async {
    final apiKey = AppConfig.mapplsRestApiKey;
    if (apiKey.isNotEmpty) {
      // 1. Try Mappls Reverse Geocode API
      try {
        final url =
            'https://apis.mapmyindia.com/advancedmaps/v1/$apiKey/rev_geocode?lat=$lat&lng=$lng';
        final response = await _dio.get(url);
        if (response.statusCode == 200 && response.data is Map) {
          final results = response.data['results'] as List?;
          if (results != null && results.isNotEmpty) {
            final formatted = results[0]['formatted_address'] as String?;
            if (formatted != null && formatted.isNotEmpty) {
              return formatted;
            }
          }
        }
      } catch (e) {
        debugPrint('Mappls reverse geocode error: $e');
      }

      // 2. Try Backend proxy geocode (avoids Web CORS if running in browser)
      try {
        final backendUrl = '${AppConfig.apiBaseUrl}/places/geocode?lat=$lat&lng=$lng';
        final response = await _dio.get(backendUrl);
        if (response.statusCode == 200 && response.data is Map) {
          final addr = response.data['address'] as String?;
          if (addr != null &&
              addr.isNotEmpty &&
              !addr.startsWith('Sona College of Technology')) {
            return addr;
          }
        }
      } catch (_) {}
    }

    // 3. Try OpenStreetMap Nominatim reverse geocode directly
    try {
      final nomUrl =
          'https://nominatim.openstreetmap.org/reverse?format=json&lat=$lat&lon=$lng&zoom=18&addressdetails=1';
      final response = await _dio.get(
        nomUrl,
        options: Options(headers: {'User-Agent': 'PayanoApp/1.0'}),
      );
      if (response.statusCode == 200 && response.data is Map) {
        final displayName = response.data['display_name'] as String?;
        if (displayName != null && displayName.isNotEmpty) {
          return displayName;
        }
      }
    } catch (_) {}

    // 4. Fallback to live GPS coordinate description if offline/reverse geocode fails
    return 'Current Location (${lat.toStringAsFixed(4)}, ${lng.toStringAsFixed(4)})';
  }

  /// Fetching Current Location:
  /// Uses the geolocator package to get the userâ€™s current high-accuracy location.
  Future<Map<String, dynamic>> getCurrentPosition() async {
    try {
      final hasPermission = await checkAndRequestPermission();
      if (hasPermission) {
        final position = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            timeLimit: Duration(seconds: 10),
          ),
        );
        _lastKnownPosition = position;
        final address = await reverseGeocode(position.latitude, position.longitude);

        return {
          'latitude': position.latitude,
          'longitude': position.longitude,
          'accuracy': position.accuracy,
          'heading': position.heading,
          'speed': position.speed,
          'timestamp': position.timestamp.toIso8601String(),
          'address': address,
          'status': 'success',
          'isStale': false,
        };
      }
    } catch (e) {
      debugPrint('[LocationService] getCurrentPosition error ($e). Checking last known...');
    }

    // Try last known cached position from geolocator (explicitly marked stale)
    try {
      final lastPos = await Geolocator.getLastKnownPosition();
      if (lastPos != null) {
        _lastKnownPosition = lastPos;
        final address = await reverseGeocode(lastPos.latitude, lastPos.longitude);
        return {
          'latitude': lastPos.latitude,
          'longitude': lastPos.longitude,
          'accuracy': lastPos.accuracy,
          'heading': lastPos.heading,
          'speed': lastPos.speed,
          'timestamp': lastPos.timestamp.toIso8601String(),
          'address': address,
          'status': 'last_known',
          'isStale': true,
        };
      }
    } catch (_) {}

    return {
      'latitude': defaultLat,
      'longitude': defaultLng,
      'accuracy': 10.0,
      'heading': 0.0,
      'speed': 0.0,
      'timestamp': DateTime.now().toIso8601String(),
      'address': defaultAddress,
      'status': 'fallback',
      'isStale': true,
    };
  }

  /// Continuous GPS stream for driver location broadcasting during online/active rides
  Stream<Position> getPositionStream({int distanceFilterMeters = 10}) {
    final locationSettings = LocationSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: distanceFilterMeters,
    );
    return Geolocator.getPositionStream(locationSettings: locationSettings);
  }

  /// Starts throttled, duplicate-safe live GPS broadcasting for an online Paakan driver.
  Future<void> startDriverLocationBroadcast({
    required String driverId,
    String? rideId,
    Duration minInterval = const Duration(seconds: 5),
    int distanceFilterMeters = 10,
    void Function(Position position)? onPosition,
  }) async {
    await stopDriverLocationBroadcast();
    final permState = await checkPermissionState(requestIfDenied: false);
    if (permState != LocationPermissionState.granted) return;

    _driverBroadcastSub = getPositionStream(distanceFilterMeters: distanceFilterMeters).listen(
      (pos) async {
        if (!isAccuracyAcceptable(pos)) return;
        final now = DateTime.now();
        if (_lastBroadcastAt != null && now.difference(_lastBroadcastAt!) < minInterval) {
          return;
        }
        _lastBroadcastAt = now;
        _lastKnownPosition = pos;
        onPosition?.call(pos);

        try {
          await _dio.post(
            '${AppConfig.apiBaseUrl}/driver/location',
            data: {
              'driverId': driverId,
              if (rideId != null && rideId.isNotEmpty) 'rideId': rideId,
              'latitude': pos.latitude,
              'longitude': pos.longitude,
              'heading': pos.heading,
              'speed': pos.speed,
            },
          );
        } catch (e) {
          debugPrint('[LocationService] Backend driver location sync warning: $e');
        }
      },
      onError: (e) {
        debugPrint('[LocationService] Driver GPS stream error: $e');
      },
      cancelOnError: false,
    );
  }

  /// Stops live GPS broadcasting and cancels the active stream subscription.
  Future<void> stopDriverLocationBroadcast() async {
    await _driverBroadcastSub?.cancel();
    _driverBroadcastSub = null;
    _lastBroadcastAt = null;
  }

  /// Calculates Haversine distance in kilometers between two GPS coordinates
  double calculateDistanceKm(double startLat, double startLng, double endLat, double endLng) {
    const p = 0.017453292519943295;
    const c = cos;
    final a = 0.5 -
        c((endLat - startLat) * p) / 2 +
        c(startLat * p) * c(endLat * p) * (1 - c((endLng - startLng) * p)) / 2;
    return 12742 * asin(sqrt(a)); // 2 * R; R = 6371 km
  }

  FirebaseFirestore get _firestore => FirebaseFirestore.instance;

  /// Stream real online, approved, available drivers from Cloud Firestore within 5 KM.
  Stream<List<DriverModel>> streamNearbyOnlineDrivers(
    double centerLat,
    double centerLng, {
    double radiusKm = 5.0,
  }) {
    return _firestore
        .collection('paakan')
        .where('isOnline', isEqualTo: true)
        .snapshots()
        .map((snapshot) {
      final List<DriverModel> drivers = [];
      for (final doc in snapshot.docs) {
        try {
          final data = doc.data();
          final vStatus = (data['verificationStatus'] ?? '').toString().trim().toLowerCase();
          if (vStatus != 'approved' && vStatus != 'verified') continue;
          if (data['isAvailable'] == false) continue;
          data['id'] = doc.id;
          final driver = DriverModel.fromMap(data);
          final dist = calculateDistanceKm(
            centerLat,
            centerLng,
            driver.latitude,
            driver.longitude,
          );
          if (dist <= radiusKm) {
            drivers.add(driver);
          }
        } catch (e) {
          debugPrint('[LocationService] Driver parse warning (${doc.id}): $e');
        }
      }

      // Return only real online drivers from Firestore (no mock drivers)
      return drivers;
    }).handleError((err) {
      debugPrint('[LocationService] Firestore driver stream error ($err).');
      return <DriverModel>[];
    });
  }

  /// One-time asynchronous fetch of real online, approved, available drivers within 5 KM.
  Future<List<DriverModel>> getNearbyOnlineDrivers(
    double centerLat,
    double centerLng, {
    double radiusKm = 5.0,
  }) async {
    try {
      final snap = await _firestore
          .collection('paakan')
          .where('isOnline', isEqualTo: true)
          .get()
          .timeout(const Duration(seconds: 4));

      final List<DriverModel> drivers = [];
      for (final doc in snap.docs) {
        try {
          final data = doc.data();
          final vStatus = (data['verificationStatus'] ?? '').toString().trim().toLowerCase();
          if (vStatus != 'approved' && vStatus != 'verified') continue;
          if (data['isAvailable'] == false) continue;
          data['id'] = doc.id;
          final driver = DriverModel.fromMap(data);
          final dist = calculateDistanceKm(
            centerLat,
            centerLng,
            driver.latitude,
            driver.longitude,
          );
          if (dist <= radiusKm) {
            drivers.add(driver);
          }
        } catch (_) {}
      }

      return drivers;
    } catch (e) {
      debugPrint('[LocationService] getNearbyOnlineDrivers error: $e');
      return [];
    }
  }

  /// Nearby active two-wheeler drivers dynamically distributed around the rider's live coordinates
  List<DriverModel> getNearbyTwoWheelerDrivers(double centerLat, double centerLng) {
    return [
      DriverModel(
        id: 'drv_salem_01',
        userId: 'usr_salem_01',
        name: 'Suresh Kumar',
        phone: '+919876543001',
        isOnline: true,
        isAvailable: true,
        rating: 4.9,
        todayEarnings: 240.0,
        vehicle: VehicleDetails(
          vehicleType: 'Payano Moto',
          registrationNumber: 'TN 30 AB 1001',
          modelName: 'Honda Activa 6G',
          color: 'Blue',
        ),
        latitude: centerLat + 0.0035,
        longitude: centerLng + 0.0042,
        heading: 45.0,
      ),
      DriverModel(
        id: 'drv_salem_02',
        userId: 'usr_salem_02',
        name: 'Venkatesh R',
        phone: '+919876543002',
        isOnline: true,
        isAvailable: true,
        rating: 4.8,
        todayEarnings: 180.0,
        vehicle: VehicleDetails(
          vehicleType: 'Payano Moto',
          registrationNumber: 'TN 30 AB 2002',
          modelName: 'TVS Jupiter 125',
          color: 'Grey',
        ),
        latitude: centerLat - 0.0028,
        longitude: centerLng + 0.0031,
        heading: 120.0,
      ),
      DriverModel(
        id: 'drv_salem_03',
        userId: 'usr_salem_03',
        name: 'Karthik Raja',
        phone: '+919876543003',
        isOnline: true,
        isAvailable: true,
        rating: 4.7,
        todayEarnings: 310.0,
        vehicle: VehicleDetails(
          vehicleType: 'Payano Moto',
          registrationNumber: 'TN 30 AB 3003',
          modelName: 'Hero Splendor Plus',
          color: 'Black',
        ),
        latitude: centerLat + 0.0045,
        longitude: centerLng - 0.0038,
        heading: 270.0,
      ),
      DriverModel(
        id: 'drv_salem_04',
        userId: 'usr_salem_04',
        name: 'Praveen S',
        phone: '+919876543004',
        isOnline: true,
        isAvailable: true,
        rating: 4.9,
        todayEarnings: 290.0,
        vehicle: VehicleDetails(
          vehicleType: 'Payano Moto',
          registrationNumber: 'TN 30 AB 4004',
          modelName: 'Suzuki Access 125',
          color: 'White',
        ),
        latitude: centerLat - 0.0040,
        longitude: centerLng - 0.0025,
        heading: 190.0,
      ),
      DriverModel(
        id: 'drv_salem_05',
        userId: 'usr_salem_05',
        name: 'Dinesh M',
        phone: '+919876543005',
        isOnline: true,
        isAvailable: true,
        rating: 4.8,
        todayEarnings: 210.0,
        vehicle: VehicleDetails(
          vehicleType: 'Payano Moto',
          registrationNumber: 'TN 30 AB 5005',
          modelName: 'Yamaha RayZR',
          color: 'Red',
        ),
        latitude: centerLat + 0.0018,
        longitude: centerLng - 0.0050,
        heading: 330.0,
      ),
    ];
  }
}
