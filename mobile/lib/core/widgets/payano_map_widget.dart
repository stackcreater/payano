import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import '../services/map_service.dart';

enum MapRouteMode {
  idle,
  navigatingToPickup,
  arrivedAtPickup,
  inTrip,
}

class PayanoMapWidget extends StatefulWidget {
  final MapRouteMode routeMode;
  final bool isDark;
  final VoidCallback? onRecenter;
  final LatLng? driverPosition;
  final LatLng? pickupPosition;
  final LatLng? dropPosition;

  const PayanoMapWidget({
    super.key,
    this.routeMode = MapRouteMode.idle,
    this.isDark = false,
    this.onRecenter,
    this.driverPosition,
    this.pickupPosition,
    this.dropPosition,
  });

  @override
  State<PayanoMapWidget> createState() => _PayanoMapWidgetState();
}

class _PayanoMapWidgetState extends State<PayanoMapWidget> {
  final MapService _mapService = MapService();
  final MapController _controller = MapController();

  List<LatLng> _routePoints = [];

  static const LatLng _salemCenter = LatLng(11.6643, 78.1460);
  static const LatLng _defaultDriverPos = LatLng(11.6520, 78.1340);
  static const LatLng _defaultPickupPos = LatLng(11.6756, 78.1470);
  static const LatLng _defaultDropPos = LatLng(11.6648, 78.1460);

  LatLng get _driverPos => widget.driverPosition ?? _defaultDriverPos;
  LatLng get _pickupPos => widget.pickupPosition ?? _defaultPickupPos;
  LatLng get _dropPos => widget.dropPosition ?? _defaultDropPos;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateRoute());
  }

  @override
  void didUpdateWidget(covariant PayanoMapWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.routeMode != widget.routeMode ||
        oldWidget.driverPosition != widget.driverPosition ||
        oldWidget.pickupPosition != widget.pickupPosition ||
        oldWidget.dropPosition != widget.dropPosition) {
      _updateRoute();
    }
  }

  Future<void> _updateRoute() async {
    if (widget.routeMode == MapRouteMode.navigatingToPickup ||
        widget.routeMode == MapRouteMode.arrivedAtPickup) {
      final route = await _mapService.calculateRoute(
        start: _driverPos,
        destination: _pickupPos,
      );
      if (!mounted) return;
      setState(() => _routePoints = route.points);
      _fitBounds([_driverPos, _pickupPos]);
    } else if (widget.routeMode == MapRouteMode.inTrip) {
      final route = await _mapService.calculateRoute(
        start: _driverPos,
        destination: _dropPos,
      );
      if (!mounted) return;
      setState(() => _routePoints = route.points);
      _fitBounds([_driverPos, _dropPos]);
    } else {
      setState(() => _routePoints = []);
      try {
        _controller.move(_driverPos, 14.5);
      } catch (_) {}
    }
  }

  void _fitBounds(List<LatLng> points) {
    if (points.length < 2) return;
    try {
      final bounds = LatLngBounds.fromPoints(points);
      _controller.fitCamera(
        CameraFit.bounds(bounds: bounds, padding: const EdgeInsets.all(60)),
      );
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final markers = <Marker>[
      // Driver marker
      Marker(
        point: _driverPos,
        width: 40,
        height: 40,
        child: Container(
          decoration: BoxDecoration(
            color: const Color(0xFF1565C0),
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 2.5),
            boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 6)],
          ),
          child: const Icon(Icons.two_wheeler, color: Colors.white, size: 20),
        ),
      ),
    ];

    if (widget.routeMode == MapRouteMode.navigatingToPickup ||
        widget.routeMode == MapRouteMode.arrivedAtPickup) {
      markers.add(
        Marker(
          point: _pickupPos,
          width: 38,
          height: 38,
          child: const Icon(Icons.location_on, color: Color(0xFF10B981), size: 36),
        ),
      );
    } else if (widget.routeMode == MapRouteMode.inTrip) {
      markers.add(
        Marker(
          point: _dropPos,
          width: 38,
          height: 38,
          child: const Icon(Icons.flag_circle, color: Color(0xFFEF4444), size: 34),
        ),
      );
    }

    final polylineColor = widget.routeMode == MapRouteMode.inTrip
        ? const Color(0xFF10B981)
        : const Color(0xFF2563EB);

    return Stack(
      children: [
        FlutterMap(
          mapController: _controller,
          options: MapOptions(
            initialCenter: widget.driverPosition ?? _salemCenter,
            initialZoom: 14.5,
          ),
          children: [
            TileLayer(
              urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
              userAgentPackageName: 'com.example.payano_mobile',
            ),
            CircleLayer(
              circles: [
                CircleMarker(
                  point: _driverPos,
                  radius: 24,
                  color: const Color(0xFF2563EB).withValues(alpha: 0.18),
                  borderColor: const Color(0xFF2563EB),
                  borderStrokeWidth: 2,
                ),
              ],
            ),
            if (_routePoints.isNotEmpty)
              PolylineLayer(
                polylines: [
                  Polyline(
                    points: _routePoints,
                    color: polylineColor,
                    strokeWidth: 5.0,
                  ),
                ],
              ),
            MarkerLayer(markers: markers),
          ],
        ),
        if (widget.onRecenter != null)
          Positioned(
            right: 16,
            bottom: 16,
            child: FloatingActionButton.small(
              heroTag: 'payano_recenter_btn',
              backgroundColor:
                  widget.isDark ? const Color(0xFF1E293B) : Colors.white,
              foregroundColor: const Color(0xFF2563EB),
              onPressed: () {
                widget.onRecenter!();
                try {
                  _controller.move(_driverPos, 15.5);
                } catch (_) {}
              },
              child: const Icon(Icons.my_location_rounded, size: 20),
            ),
          ),
      ],
    );
  }
}
