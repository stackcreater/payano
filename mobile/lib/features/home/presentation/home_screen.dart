import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../../../core/services/auth_service.dart';
import '../../../core/services/location_service.dart';
import '../../../core/services/map_service.dart';
import '../../../core/services/ride_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/payano_avatar.dart';
import '../../../shared/models/driver_model.dart';
import '../../../shared/models/ride_model.dart';
import '../../../shared/models/user_model.dart';
import '../../ride/domain/ride_notifier.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  int _currentNavIndex = 0;
  final MapController _mapController = MapController();
  final MapService _mapService = MapService();
  final DraggableScrollableController _sheetController = DraggableScrollableController();

  // Fare Calculation Constants: 3 km is ₹25, then each additional km adds ₹5 (PER_CURRENCY = ₹5)
  static const double baseKm = 3.0;
  static const double baseFare = 25.0;
  static const double perKmRate = 5.0;

  // Live GPS Coordinates & Real-time Location State (Salem, Tamil Nadu)
  double _currentLat = 11.6643;
  double _currentLng = 78.1460;
  String _currentAddress = 'Suramangalam, Salem, Tamil Nadu 636005, India';
  bool _isGpsLoading = false;
  List<DriverModel> _nearbyDrivers = [];
  StreamSubscription<List<DriverModel>>? _driverSub;

  // Draggable sheet position extent (0.18 to 0.85)
  double _sheetExtent = 0.40;

  // Selected Destination State
  String? _selectedDestTitle;
  String? _selectedDestAddress;
  double? _destLat;
  double? _destLng;
  double? _calculatedDistanceKm;
  double? _calculatedFare;
  String? _appliedPromoCode;
  double _promoDiscount = 0.0;
  DateTime? _scheduledAt;
  bool _isParcelMode = false;
  final List<String> _extraStops = [];
  List<LatLng> _routePoints = [];

  // Curated Popular Destinations in Salem, Tamil Nadu
  static final List<Map<String, dynamic>> _recentDestinations = [
    {
      'title': 'Salem Junction Railway Station',
      'subtitle': 'Suramangalam Main Road, Salem, Tamil Nadu, India',
      'lat': 11.6648,
      'lng': 78.1460,
      'isFavorite': false,
    },
    {
      'title': 'Salem New Bus Stand',
      'subtitle': 'Meyyanur Bypass Road, Salem, Tamil Nadu, India',
      'lat': 11.6620,
      'lng': 78.1570,
      'isFavorite': false,
    },
    {
      'title': 'Five Roads Junction',
      'subtitle': 'Fairlands, Salem Central, Tamil Nadu, India',
      'lat': 11.6730,
      'lng': 78.1610,
      'isFavorite': false,
    },
    {
      'title': 'AVR Roundana',
      'subtitle': 'Junction Main Road, Salem, Tamil Nadu, India',
      'lat': 11.6780,
      'lng': 78.1510,
      'isFavorite': false,
    },
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _fetchLiveLocation();
      _startDriverLocationStream();
    });
  }

  void _startDriverLocationStream() {
    _driverSub?.cancel();
    _driverSub = ref
        .read(locationServiceProvider)
        .streamNearbyOnlineDrivers(_currentLat, _currentLng)
        .listen((drivers) {
      if (mounted) {
        setState(() => _nearbyDrivers = drivers);
      }
    });
  }

  @override
  void dispose() {
    _driverSub?.cancel();
    _mapController.dispose();
    _sheetController.dispose();
    super.dispose();
  }

  /// Popup toast / notification banner
  void _showNotificationPopup(
    String title,
    String message, {
    Color color = const Color(0xFF108A4E),
    IconData icon = Icons.info_outline,
  }) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        backgroundColor: color,
        duration: const Duration(seconds: 3),
        content: Row(
          children: [
            Icon(icon, color: Colors.white, size: 22),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.white),
                  ),
                  Text(
                    message,
                    style: const TextStyle(fontSize: 11, color: Colors.white70),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Calculates fare using the exact rule:
  /// First 3 km is ₹25, then each additional km adds ₹5 (PER_CURRENCY = ₹5)
  double calculatePayanoFare(double distanceKm) {
    if (distanceKm <= baseKm) {
      return baseFare;
    }
    final extraKm = distanceKm - baseKm;
    return baseFare + (extraKm * perKmRate);
  }

  Future<void> _fetchLiveLocation() async {
    if (!mounted) return;
    final locService = ref.read(locationServiceProvider);

    final alreadyGranted = await locService.hasPermissionWithoutPrompt();
    if (!alreadyGranted && mounted) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Location Access'),
          content: const Text(
            'PAYANO needs your location to show nearby Paakan riders, set your pickup point, and track your ride.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Skip')),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Allow')),
          ],
        ),
      );
      if (proceed != true) return;
    }

    final permState = await locService.checkPermissionState(requestIfDenied: true);
    if (!mounted) return;
    if (permState == LocationPermissionState.serviceDisabled) {
      _showNotificationPopup(
        'GPS Disabled',
        'Please turn on location services for accurate pickup coordinates.',
        color: Colors.orange.shade700,
        icon: Icons.location_off_rounded,
      );
    } else if (permState == LocationPermissionState.permanentlyDenied) {
      _showNotificationPopup(
        'Location Permission Needed',
        'Enable location permission in device settings to auto-detect pickup.',
        color: const Color(0xFFDC2626),
        icon: Icons.location_disabled_rounded,
      );
    }

    setState(() => _isGpsLoading = true);
    try {
      final pos = await locService.getCurrentPosition();
      final lat = (pos['latitude'] as num?)?.toDouble() ?? 11.6643;
      final lng = (pos['longitude'] as num?)?.toDouble() ?? 78.1460;
      final addr = pos['address'] as String? ?? 'Suramangalam, Salem, Tamil Nadu 636005, India';
      final isStale = pos['isStale'] == true;

      if (mounted) {
        setState(() {
          _currentLat = lat;
          _currentLng = lng;
          _currentAddress = isStale ? '$addr (Last Known)' : addr;
          _isGpsLoading = false;
        });

        _startDriverLocationStream();

        ref.read(rideNotifierProvider.notifier).updateLiveLocation(
          latitude: lat,
          longitude: lng,
          address: addr,
        );

        try {
          _mapController.move(LatLng(lat, lng), 15.0);
        } catch (_) {}

        _showNotificationPopup(
          isStale ? 'Last Known Location (Stale)' : 'Live Location Updated',
          addr,
          color: isStale ? Colors.orange.shade700 : const Color(0xFF2563EB),
          icon: isStale ? Icons.history_rounded : Icons.my_location_rounded,
        );
      }
    } catch (_) {
      if (mounted) setState(() => _isGpsLoading = false);
    }
  }

  /// Move pickup location when user taps on map or drags the pickup pin
  void _updatePickupLocation(LatLng newLatLng) {
    setState(() {
      _currentLat = newLatLng.latitude;
      _currentLng = newLatLng.longitude;
      _currentAddress = 'Pickup (${newLatLng.latitude.toStringAsFixed(4)}, ${newLatLng.longitude.toStringAsFixed(4)})';
    });

    _showNotificationPopup(
      'Pickup Location Moved',
      'Set to ${newLatLng.latitude.toStringAsFixed(4)}, ${newLatLng.longitude.toStringAsFixed(4)}',
      color: const Color(0xFF108A4E),
      icon: Icons.pin_drop_rounded,
    );

    // Recalculate fare if destination is already selected
    if (_destLat != null && _destLng != null && _selectedDestTitle != null) {
      _selectDestination(
        title: _selectedDestTitle!,
        subtitle: _selectedDestAddress ?? '',
        lat: _destLat!,
        lng: _destLng!,
      );
    }
  }

  /// Select a destination from the list or search result, calculate route & fare
  Future<void> _selectDestination({
    required String title,
    required String subtitle,
    required double lat,
    required double lng,
  }) async {
    final startLatLng = LatLng(_currentLat, _currentLng);
    final destLatLng = LatLng(lat, lng);

    // Initial distance calculation (with realistic road factor of 1.25x straight line)
    final straightDistKm = ref.read(locationServiceProvider).calculateDistanceKm(
      _currentLat,
      _currentLng,
      lat,
      lng,
    );
    final estimatedRoadKm = straightDistKm * 1.25;
    final fare = calculatePayanoFare(estimatedRoadKm);

    setState(() {
      _selectedDestTitle = title;
      _selectedDestAddress = subtitle;
      _destLat = lat;
      _destLng = lng;
      _calculatedDistanceKm = double.parse(estimatedRoadKm.toStringAsFixed(1));
      _calculatedFare = double.parse(fare.toStringAsFixed(0));
    });

    // Notify user of destination selected & calculated fare
    _showNotificationPopup(
      'Destination: $title',
      'Distance: ${estimatedRoadKm.toStringAsFixed(1)} km  •  Estimated Fare: ₹${fare.toInt()}',
      color: const Color(0xFF108A4E),
      icon: Icons.check_circle_outline_rounded,
    );

    // Update ride notifier with chosen destination
    ref.read(rideNotifierProvider.notifier).setDestination(
      LocationPoint(
        address: '$title, $subtitle',
        latitude: lat,
        longitude: lng,
        landmark: title,
      ),
    );

    // Fetch real Mappls road route
    try {
      final routeRes = await _mapService.calculateRoute(
        start: startLatLng,
        destination: destLatLng,
      );
      if (mounted && routeRes.points.isNotEmpty) {
        setState(() {
          _routePoints = routeRes.points;
          if (routeRes.distanceKm > 0) {
            _calculatedDistanceKm = routeRes.distanceKm;
            _calculatedFare = double.parse(calculatePayanoFare(routeRes.distanceKm).toStringAsFixed(0));
          }
        });

        // Zoom map to show both pickup and destination
        _fitBounds(startLatLng, destLatLng);
      }
    } catch (_) {}
  }

  void _fitBounds(LatLng p1, LatLng p2) {
    try {
      final bounds = LatLngBounds.fromPoints([p1, p2]);
      _mapController.fitCamera(
        CameraFit.bounds(bounds: bounds, padding: const EdgeInsets.all(80)),
      );
    } catch (_) {}
  }

  void _confirmSwitchToDriverMode(BuildContext context) {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      backgroundColor: Theme.of(context).brightness == Brightness.dark
          ? AppColors.surfaceDark
          : Colors.white,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.grey.shade400,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 20),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: const BoxDecoration(
                  color: Color(0xFFEEF4FF),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.two_wheeler_rounded, size: 40, color: AppColors.primary),
              ),
              const SizedBox(height: 16),
              const Text(
                'Switch to Driver Mode',
                style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              const Text(
                'Ready to offer rides and earn on campus? Switch to your Driver dashboard to start accepting ride requests.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Color(0xFF64748B), fontSize: 13),
              ),
              const SizedBox(height: 24),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('Cancel'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: () {
                        Navigator.pop(ctx);
                        ref.read(authServiceProvider).switchRole(UserRole.driver);
                        _showNotificationPopup(
                          'Driver Mode Enabled',
                          'Switched to Payano Driver Dashboard.',
                          color: const Color(0xFF2563EB),
                          icon: Icons.two_wheeler_rounded,
                        );
                        context.go('/driver/home');
                      },
                      icon: const Icon(Icons.arrow_forward_rounded, size: 18),
                      label: const Text('Switch Now', style: TextStyle(fontWeight: FontWeight.bold)),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final user = ref.watch(authServiceProvider).currentUser;
    final screenWidth = MediaQuery.of(context).size.width;
    final isDesktopWeb = screenWidth >= 768;

    // Listen to real-time ride status events and show popup notifications
    ref.listen<RideState>(rideNotifierProvider, (previous, next) {
      final prevStatus = previous?.currentRide?.status;
      final currentStatus = next.currentRide?.status;
      if (prevStatus != currentStatus && currentStatus != null) {
        if (currentStatus == RideStatus.searching) {
          _showNotificationPopup(
            'Ride Requested',
            'Searching for nearby verified Payano drivers...',
            color: const Color(0xFF2563EB),
            icon: Icons.radar_rounded,
          );
        } else if (currentStatus == RideStatus.driverArriving) {
          _showNotificationPopup(
            'Driver Matched!',
            '${next.assignedDriver?.name ?? "Driver"} is on the way with ${next.assignedDriver?.vehicle.modelName ?? "Bike"}.',
            color: const Color(0xFF108A4E),
            icon: Icons.two_wheeler_rounded,
          );
        } else if (currentStatus == RideStatus.tripStarted) {
          _showNotificationPopup(
            'Trip in Progress',
            'Heading to ${next.destination?.landmark ?? "destination"}.',
            color: const Color(0xFF108A4E),
            icon: Icons.navigation_rounded,
          );
        } else if (currentStatus == RideStatus.tripCompleted) {
          _showNotificationPopup(
            'Ride Completed',
            'You arrived safely at your destination!',
            color: const Color(0xFF108A4E),
            icon: Icons.check_circle_outline_rounded,
          );
        }
      }
    });

    final markers = <Marker>[
      // Pickup marker (Green)
      Marker(
        point: LatLng(_currentLat, _currentLng),
        width: 38,
        height: 38,
        child: const Icon(Icons.location_on, color: Color(0xFF108A4E), size: 36),
      ),
      if (_destLat != null && _destLng != null)
        Marker(
          point: LatLng(_destLat!, _destLng!),
          width: 38,
          height: 38,
          child: const Icon(Icons.flag_circle, color: Color(0xFFEF4444), size: 34),
        ),
      for (final driver in _nearbyDrivers)
        Marker(
          point: LatLng(driver.latitude, driver.longitude),
          width: 34,
          height: 34,
          child: Container(
            decoration: BoxDecoration(
              color: const Color(0xFFF59E0B),
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 2),
            ),
            child: const Icon(Icons.two_wheeler, color: Colors.white, size: 17),
          ),
        ),
    ];

    final hasDestination = _selectedDestTitle != null && _calculatedFare != null;

    return Scaffold(
      backgroundColor: Colors.transparent,
      bottomNavigationBar: isDesktopWeb ? null : _buildBottomNavigationBar(isDark),
      body: Stack(
        children: [
          // ── 1. Full Screen Interactive FlutterMap ────────────────────────
          Positioned.fill(
            child: FlutterMap(
              key: const ValueKey('payano_flutter_map_view'),
              mapController: _mapController,
              options: MapOptions(
                initialCenter: LatLng(_currentLat, _currentLng),
                initialZoom: 14.8,
                onTap: (tapPosition, latLng) => _updatePickupLocation(latLng),
              ),
              children: [
                TileLayer(
                  urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                  userAgentPackageName: 'com.example.payano_mobile',
                ),
                if (_routePoints.isNotEmpty)
                  PolylineLayer(
                    polylines: [
                      Polyline(
                        points: _routePoints,
                        color: const Color(0xFF108A4E),
                        strokeWidth: 5.0,
                      ),
                    ],
                  ),
                MarkerLayer(markers: markers),
              ],
            ),
          ),

          // ── 2. Top Header Bar (Brand + Driver Mode Switch + Profile) ─────
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.10),
                          blurRadius: 8,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.two_wheeler_rounded, size: 22, color: Color(0xFF108A4E)),
                        SizedBox(width: 8),
                        Text('Payano', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                      ],
                    ),
                  ),

                  Row(
                    children: [
                      // Driver Mode Switch Icon Button
                      Tooltip(
                        message: 'Switch to Driver Mode',
                        child: InkWell(
                          onTap: () => _confirmSwitchToDriverMode(context),
                          borderRadius: BorderRadius.circular(24),
                          child: Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: const Color(0xFFEEF4FF),
                              shape: BoxShape.circle,
                              border: Border.all(color: AppColors.primary.withAlpha(80), width: 1.5),
                              boxShadow: [
                                BoxShadow(
                                  color: AppColors.primary.withAlpha(isDark ? 40 : 25),
                                  blurRadius: 6,
                                  offset: const Offset(0, 2),
                                ),
                              ],
                            ),
                            child: const Center(
                              child: Icon(Icons.two_wheeler_rounded, size: 20, color: AppColors.primary),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      GestureDetector(
                        onTap: () => context.push('/profile'),
                        child: PayanoAvatar(
                          name: user?.name ?? 'User',
                          imageUrl: user?.profileImage,
                          radius: 19,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),

          // ── 3. Desktop / Web Side Panel & GPS Recenter (Width >= 768px) ───
          if (isDesktopWeb) ...[
            Positioned(
              left: 24,
              top: 76,
              bottom: 24,
              width: 440,
              child: Container(
                decoration: BoxDecoration(
                  color: isDark ? AppColors.surfaceDark : Colors.white,
                  borderRadius: BorderRadius.circular(24),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: isDark ? 0.4 : 0.14),
                      blurRadius: 20,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(24),
                  child: _buildPanelContent(isDark, hasDestination, null),
                ),
              ),
            ),
            Positioned(
              right: 28,
              bottom: 32,
              child: Tooltip(
                message: 'Recenter GPS',
                child: GestureDetector(
                  onTap: _fetchLiveLocation,
                  child: Container(
                    width: 50,
                    height: 50,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.20),
                          blurRadius: 10,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Center(
                      child: _isGpsLoading
                          ? const SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(strokeWidth: 2.5, color: Color(0xFF1E60D5)),
                            )
                          : const Icon(Icons.my_location_rounded, color: Color(0xFF1E60D5), size: 26),
                    ),
                  ),
                ),
              ),
            ),
          ],

          // ── 4. Mobile Floating Current Location Card & GPS Button ────────
          if (!isDesktopWeb)
            Positioned(
              left: 16,
              right: 16,
              bottom: (MediaQuery.of(context).size.height * _sheetExtent).clamp(150.0, MediaQuery.of(context).size.height * 0.85) + 10,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  GestureDetector(
                    onTap: _fetchLiveLocation,
                    child: Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.18),
                            blurRadius: 8,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                      child: Center(
                        child: _isGpsLoading
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF1E60D5)),
                              )
                            : const Icon(Icons.my_location_rounded, color: Color(0xFF1E60D5), size: 22),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),

                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(24),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.14),
                          blurRadius: 10,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 14,
                          height: 14,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(color: const Color(0xFF108A4E), width: 3.5),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            _currentAddress,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF1E293B),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

          // ── 5. Mobile Draggable Bottom Sheet (Width < 768px) ──────────────
          if (!isDesktopWeb)
            NotificationListener<DraggableScrollableNotification>(
              onNotification: (notification) {
                setState(() {
                  _sheetExtent = notification.extent;
                });
                return true;
              },
              child: DraggableScrollableSheet(
                controller: _sheetController,
                initialChildSize: hasDestination ? 0.48 : 0.40,
                minChildSize: 0.18,
                maxChildSize: 0.85,
                snap: true,
                snapSizes: const [0.18, 0.40, 0.48, 0.85],
                builder: (context, scrollController) {
                  return Container(
                    decoration: BoxDecoration(
                      color: isDark ? AppColors.surfaceDark : Colors.white,
                      borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: isDark ? 0.4 : 0.12),
                          blurRadius: 16,
                          offset: const Offset(0, -4),
                        ),
                      ],
                    ),
                    child: _buildPanelContent(isDark, hasDestination, scrollController),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  /// Reusable content widget for both Mobile Draggable Sheet & Desktop Web Side Panel
  Widget _buildPanelContent(bool isDark, bool hasDestination, ScrollController? scrollController) {
    return ListView(
      controller: scrollController,
      padding: EdgeInsets.zero,
      children: [
        // Top Handle / Header
        Center(
          child: Container(
            width: 44,
            height: 5,
            margin: const EdgeInsets.only(top: 10, bottom: 12),
            decoration: BoxDecoration(
              color: Colors.grey.shade300,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
        ),

        // Pickup Address Banner (Especially clear on desktop)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: isDark ? const Color(0xFF1E293B) : const Color(0xFFF8FAFC),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: isDark ? AppColors.borderDark : const Color(0xFFE2E8F0)),
            ),
            child: Row(
              children: [
                const Icon(Icons.my_location_rounded, color: Color(0xFF108A4E), size: 18),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Pickup Location',
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Color(0xFF64748B)),
                      ),
                      Text(
                        _currentAddress,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: isDark ? Colors.white : const Color(0xFF0F172A),
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.gps_fixed_rounded, size: 18, color: Color(0xFF2563EB)),
                  onPressed: _fetchLiveLocation,
                  tooltip: 'Get Live GPS',
                ),
              ],
            ),
          ),
        ),

        const SizedBox(height: 6),

        // Search Box: "Where do you want to go?"
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: GestureDetector(
            onTap: () async {
              await context.push('/location-search');
              final rideDest = ref.read(rideNotifierProvider).destination;
              if (rideDest != null) {
                _selectDestination(
                  title: rideDest.landmark.isNotEmpty
                      ? rideDest.landmark
                      : rideDest.address.split(',').first,
                  subtitle: rideDest.address,
                  lat: rideDest.latitude,
                  lng: rideDest.longitude,
                );
              }
            },
            child: Container(
              height: 50,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              decoration: BoxDecoration(
                color: isDark ? const Color(0xFF1E293B) : Colors.white,
                borderRadius: BorderRadius.circular(25),
                border: Border.all(
                  color: const Color(0xFFE2E8F0),
                  width: 1.5,
                ),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFFFBBF24).withValues(alpha: 0.28),
                    blurRadius: 10,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Row(
                children: [
                  const Icon(Icons.search_rounded, color: Color(0xFF0F172A), size: 22),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _selectedDestTitle ?? 'Where do you want to go?',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),

        const SizedBox(height: 10),

        // Fare Calculation Card
        if (hasDestination)
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFFECFDF5),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFFA7F3D0), width: 1.2),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '₹${_calculatedFare!.toInt()}',
                          style: const TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF065F46),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Estimated Fare (3 km = ₹25 + ₹5/km)',
                          style: TextStyle(
                            fontSize: 11,
                            color: Colors.green.shade800,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF108A4E),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        elevation: 0,
                      ),
                      onPressed: () {
                        final user = ref.read(authServiceProvider).currentUser;
                        ref.read(rideNotifierProvider.notifier).requestRide(
                          passengerName: user?.name ?? 'Student Passenger',
                          passengerPhone: user?.phone ?? '+919876543210',
                        );
                        context.push('/searching-driver');
                      },
                      child: const Text('Book Ride', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                    ),
                  ],
                ),
                const Divider(height: 16, color: Color(0xFFA7F3D0)),
                Row(
                  children: [
                    const Icon(Icons.info_outline_rounded, size: 14, color: Color(0xFF047857)),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Distance: $_calculatedDistanceKm km  •  Base: ₹25  •  Addl: PER_CURRENCY = ₹5/km',
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF047857),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    ActionChip(
                      avatar: const Icon(Icons.local_offer_outlined, size: 14, color: Color(0xFF065F46)),
                      label: Text(
                        _appliedPromoCode != null
                            ? '$_appliedPromoCode (-₹${_promoDiscount.toInt()})'
                            : 'Promo Code',
                        style: const TextStyle(fontSize: 11),
                      ),
                      onPressed: () async {
                        final ctrl = TextEditingController(text: _appliedPromoCode ?? 'PAYANO20');
                        final code = await showDialog<String>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: const Text('Apply Promo Code'),
                            content: TextField(
                              controller: ctrl,
                              textCapitalization: TextCapitalization.characters,
                              decoration: const InputDecoration(hintText: 'PAYANO20, CAMPUS15, FIRST10'),
                            ),
                            actions: [
                              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
                              ElevatedButton(
                                onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
                                child: const Text('Apply'),
                              ),
                            ],
                          ),
                        );
                        if (code != null && code.isNotEmpty) {
                          try {
                            final res = await ref.read(rideServiceProvider).validatePromo(
                              code: code,
                              fare: _calculatedFare ?? 25.0,
                              userId: ref.read(authServiceProvider).currentUser?.uid,
                            );
                            if (mounted && res != null) {
                              setState(() {
                                _appliedPromoCode = res['code']?.toString();
                                _promoDiscount = (res['discountAmount'] as num?)?.toDouble() ?? 0.0;
                              });
                            }
                          } catch (_) {
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('Invalid or ineligible promo code')),
                              );
                            }
                          }
                        }
                      },
                    ),
                    ActionChip(
                      avatar: const Icon(Icons.schedule, size: 14, color: Color(0xFF065F46)),
                      label: Text(
                        _scheduledAt != null
                            ? 'Scheduled ${_scheduledAt!.hour}:${_scheduledAt!.minute.toString().padLeft(2, '0')}'
                            : 'Schedule',
                        style: const TextStyle(fontSize: 11),
                      ),
                      onPressed: () async {
                        final pickedTime = await showTimePicker(
                          context: context,
                          initialTime: TimeOfDay.now(),
                        );
                        if (pickedTime != null && mounted) {
                          final now = DateTime.now();
                          setState(() {
                            _scheduledAt = DateTime(now.year, now.month, now.day, pickedTime.hour, pickedTime.minute);
                          });
                        }
                      },
                    ),
                    ActionChip(
                      avatar: const Icon(Icons.add_location_alt_outlined, size: 14, color: Color(0xFF065F46)),
                      label: Text(
                        _extraStops.isEmpty ? '+ Stop' : '${_extraStops.length} Stop(s)',
                        style: const TextStyle(fontSize: 11),
                      ),
                      onPressed: () async {
                        final ctrl = TextEditingController();
                        final stop = await showDialog<String>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: const Text('Add Ride Stop'),
                            content: TextField(
                              controller: ctrl,
                              decoration: const InputDecoration(hintText: 'Stop address or landmark'),
                            ),
                            actions: [
                              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
                              ElevatedButton(
                                onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
                                child: const Text('Add'),
                              ),
                            ],
                          ),
                        );
                        if (stop != null && stop.isNotEmpty && mounted) {
                          setState(() => _extraStops.add(stop));
                        }
                      },
                    ),
                    FilterChip(
                      selected: _isParcelMode,
                      label: const Text('Parcel', style: TextStyle(fontSize: 11)),
                      avatar: const Icon(Icons.inventory_2_outlined, size: 14),
                      onSelected: (val) => setState(() => _isParcelMode = val),
                    ),
                  ],
                ),
              ],
            ),
          ),

        // Salem Destination Suggestions List
        const Padding(
          padding: EdgeInsets.fromLTRB(18, 12, 18, 6),
          child: Text(
            'Suggested in Salem',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: Color(0xFF94A3B8),
              letterSpacing: 0.5,
            ),
          ),
        ),

        ..._recentDestinations.map((item) {
          return Column(
            children: [
              InkWell(
                onTap: () {
                  _selectDestination(
                    title: item['title'] as String,
                    subtitle: item['subtitle'] as String,
                    lat: item['lat'] as double,
                    lng: item['lng'] as double,
                  );
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.history_rounded,
                        color: Color(0xFF64748B),
                        size: 22,
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item['title'] as String,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.bold,
                                color: isDark ? Colors.white : const Color(0xFF0F172A),
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              item['subtitle'] as String,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: isDark ? AppColors.textSecondaryDark : const Color(0xFF64748B),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      InkWell(
                        onTap: () {
                          setState(() {
                            item['isFavorite'] = !(item['isFavorite'] == true);
                          });
                          _showNotificationPopup(
                            item['isFavorite'] == true ? 'Saved to Favorites' : 'Removed from Favorites',
                            item['title'] as String,
                            color: item['isFavorite'] == true ? const Color(0xFFEF4444) : const Color(0xFF64748B),
                            icon: item['isFavorite'] == true ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                          );
                        },
                        borderRadius: BorderRadius.circular(20),
                        child: Padding(
                          padding: const EdgeInsets.all(6),
                          child: Icon(
                            item['isFavorite'] == true ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                            size: 20,
                            color: item['isFavorite'] == true ? const Color(0xFFEF4444) : const Color(0xFF94A3B8),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16),
                child: Divider(height: 1, thickness: 0.8, color: Color(0xFFF1F5F9)),
              ),
            ],
          );
        }),
        const SizedBox(height: 20),
      ],
    );
  }

  Widget _buildBottomNavigationBar(bool isDark) {
    return Container(
      decoration: BoxDecoration(
        color: isDark ? AppColors.surfaceDark : Colors.white,
        border: Border(
          top: BorderSide(
            color: isDark ? AppColors.borderDark : const Color(0xFFE2E8F0),
            width: 1,
          ),
        ),
      ),
      child: BottomNavigationBar(
        currentIndex: _currentNavIndex.clamp(0, 3),
        onTap: (index) {
          setState(() => _currentNavIndex = index);
          if (index == 0) {
            // Home
          } else if (index == 1) {
            context.push('/history');
          } else if (index == 2) {
            context.push('/notifications');
          } else if (index == 3) {
            context.push('/profile');
          }
        },
        type: BottomNavigationBarType.fixed,
        backgroundColor: Colors.transparent,
        elevation: 0,
        selectedItemColor: const Color(0xFF108A4E),
        unselectedItemColor: isDark ? AppColors.textSecondaryDark : const Color(0xFF64748B),
        selectedFontSize: 11,
        unselectedFontSize: 11,
        items: const [
          BottomNavigationBarItem(
            icon: Icon(Icons.home_filled),
            label: 'Home',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.electric_moped_outlined),
            label: 'My Rides',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.notifications_none_rounded),
            label: 'Notifications',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.person_outline_rounded),
            label: 'Profile',
          ),
        ],
      ),
    );
  }
}
