import 'dart:convert';
import 'dart:math';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';
import '../config/app_config.dart';

/// Place prediction result
class PlacePrediction {
  final String description;
  final String placeId;
  final String mainText;
  final String secondaryText;
  final double? latitude;
  final double? longitude;

  PlacePrediction({
    required this.description,
    required this.placeId,
    required this.mainText,
    required this.secondaryText,
    this.latitude,
    this.longitude,
  });
}

/// Result model for calculated routes
class RouteResult {
  final List<LatLng> points;
  final double distanceKm;
  final double durationMinutes;
  final String provider;

  RouteResult({
    required this.points,
    required this.distanceKm,
    required this.durationMinutes,
    this.provider = 'Mappls',
  });

  factory RouteResult.empty() {
    return RouteResult(
      points: [],
      distanceKm: 0.0,
      durationMinutes: 0.0,
      provider: 'None',
    );
  }
}

/// Service handling routing (Mappls Route Adv, Backend, OSRM, Valhalla) and Mappls Places / Geocoding APIs
class MapService {
  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 5),
      receiveTimeout: const Duration(seconds: 5),
      headers: {
        'User-Agent': 'PayanoApp/1.0 (Ride-Sharing Platform; contact@payano.app)',
        'Accept': 'application/json',
      },
    ),
  );

  // Curated popular locations centered around Sona College of Technology & Salem
  static final List<PlacePrediction> defaultSalemPlaces = [
    PlacePrediction(
      description: 'Sona College of Technology, Junction Main Road, Salem',
      placeId: 'sona_college_main',
      mainText: 'Sona College of Technology',
      secondaryText: 'Junction Main Road, Salem (Campus Landmark)',
      latitude: 11.6756,
      longitude: 78.1470,
    ),
    PlacePrediction(
      description: 'Salem Junction Railway Station, Suramangalam, Salem',
      placeId: 'salem_junction_railway',
      mainText: 'Salem Junction Railway Station',
      secondaryText: 'Suramangalam, Salem',
      latitude: 11.6648,
      longitude: 78.1460,
    ),
    PlacePrediction(
      description: 'Salem New Bus Stand, Meyyanur, Salem',
      placeId: 'salem_new_bus_stand',
      mainText: 'Salem New Bus Stand',
      secondaryText: 'Meyyanur, Salem',
      latitude: 11.6620,
      longitude: 78.1570,
    ),
    PlacePrediction(
      description: 'Five Roads Junction, Salem Central',
      placeId: 'salem_five_roads',
      mainText: 'Five Roads Junction',
      secondaryText: 'Salem Central',
      latitude: 11.6730,
      longitude: 78.1610,
    ),
    PlacePrediction(
      description: 'AVR Roundana, Junction Main Road, Salem',
      placeId: 'salem_avr_roundana',
      mainText: 'AVR Roundana',
      secondaryText: 'Junction Main Road, Salem',
      latitude: 11.6780,
      longitude: 78.1510,
    ),
    PlacePrediction(
      description: 'Saradha College Road, Fairlands, Salem',
      placeId: 'salem_saradha_college',
      mainText: 'Saradha College Road',
      secondaryText: 'Fairlands, Salem',
      latitude: 11.6830,
      longitude: 78.1580,
    ),
  ];

  // Inline MapLibre style — works on both web and mobile without asset loading issues
  static const String freeMapStyle = '''{
    "version": 8,
    "name": "OSM Raster Tiles",
    "sources": {
      "osm": {
        "type": "raster",
        "tiles": [
          "https://basemaps.cartocdn.com/rastertiles/voyager/{z}/{x}/{y}.png",
          "https://a.basemaps.cartocdn.com/rastertiles/voyager/{z}/{x}/{y}.png",
          "https://b.basemaps.cartocdn.com/rastertiles/voyager/{z}/{x}/{y}.png"
        ],
        "tileSize": 256,
        "attribution": "&copy; OpenStreetMap contributors"
      }
    },
    "layers": [
      {
        "id": "osm",
        "type": "raster",
        "source": "osm",
        "paint": { "raster-opacity": 1 }
      }
    ]
  }''';

  /// Search places using Mappls Autosuggest API (with backend proxy & Salem fallback)
  Future<List<PlacePrediction>> searchPlaces(String query, {double? proximityLat, double? proximityLng}) async {
    final cleanQuery = query.trim();
    if (cleanQuery.isEmpty) {
      return defaultSalemPlaces;
    }

    final apiKey = AppConfig.mapplsRestApiKey;

    // 1. Try Mappls Autosuggest API directly
    if (apiKey.isNotEmpty) {
      try {
        final lat = proximityLat ?? 11.6756;
        final lng = proximityLng ?? 78.1470;
        final url = 'https://atlas.mapmyindia.com/api/places/autosuggest/json'
            '?query=${Uri.encodeComponent(cleanQuery)}'
            '&location=$lat,$lng'
            '&region=IND'
            '&access_token=$apiKey';

        final response = await _dio.get(url);
        if (response.statusCode == 200 && response.data is Map) {
          final locations = response.data['suggestedLocations'] as List?;
          if (locations != null && locations.isNotEmpty) {
            return locations.map((p) {
              final placeName = p['placeName']?.toString() ?? cleanQuery;
              final placeAddr = p['placeAddress']?.toString() ?? '';
              return PlacePrediction(
                description: placeAddr.isNotEmpty ? '$placeName, $placeAddr' : placeName,
                placeId: p['eLoc']?.toString() ?? '',
                mainText: placeName,
                secondaryText: placeAddr,
                latitude: (p['latitude'] as num?)?.toDouble(),
                longitude: (p['longitude'] as num?)?.toDouble(),
              );
            }).toList();
          }
        }
      } catch (e) {
        debugPrint('[MapService] Direct Mappls Autosuggest failed ($e). Trying backend proxy...');
      }

      // 2. Try Backend Proxy to avoid Web CORS
      try {
        final backendUrl = '${AppConfig.apiBaseUrl}/places/autocomplete?input=${Uri.encodeComponent(cleanQuery)}';
        final response = await _dio.get(backendUrl);
        if (response.statusCode == 200 && response.data is Map) {
          final items = response.data['predictions'] as List?;
          if (items != null && items.isNotEmpty) {
            return items.map((p) {
              return PlacePrediction(
                description: p['description'] ?? cleanQuery,
                placeId: p['place_id'] ?? '',
                mainText: p['main_text'] ?? p['description'] ?? cleanQuery,
                secondaryText: p['secondary_text'] ?? '',
                latitude: (p['latitude'] as num?)?.toDouble(),
                longitude: (p['longitude'] as num?)?.toDouble(),
              );
            }).toList();
          }
        }
      } catch (_) {}
    }

    // 3. Fallback: filter curated Salem places & local query match
    final lower = cleanQuery.toLowerCase();
    final matched = defaultSalemPlaces.where((p) {
      return p.description.toLowerCase().contains(lower) ||
          p.mainText.toLowerCase().contains(lower);
    }).toList();

    if (matched.isNotEmpty) {
      return matched;
    }

    // Dynamic result for query
    return [
      PlacePrediction(
        description: '$cleanQuery, Salem, Tamil Nadu',
        placeId: 'loc_${cleanQuery.hashCode}',
        mainText: cleanQuery,
        secondaryText: 'Salem, Tamil Nadu',
        latitude: 11.6756,
        longitude: 78.1470,
      ),
      ...defaultSalemPlaces,
    ];
  }

  /// Resolve exact LatLng for a place ID (eLoc) or address using Mappls Geocoding / Backend proxy
  Future<LatLng?> getPlaceCoordinates(String placeId, String address) async {
    final apiKey = AppConfig.mapplsRestApiKey;

    // Check default places first for instant result
    final found = defaultSalemPlaces.firstWhere(
      (p) => p.placeId == placeId || p.description == address,
      orElse: () => PlacePrediction(description: '', placeId: '', mainText: '', secondaryText: ''),
    );
    if (found.latitude != null && found.longitude != null) {
      return LatLng(found.latitude!, found.longitude!);
    }

    if (apiKey.isNotEmpty) {
      // 1. Try Mappls eLoc / Place Detail API
      if (placeId.isNotEmpty && !placeId.startsWith('loc_')) {
        try {
          final url = 'https://explore.mappls.com/apis/O2O/entity/$placeId?access_token=$apiKey';
          final response = await _dio.get(url);
          if (response.statusCode == 200 && response.data is Map) {
            final lat = response.data['latitude'];
            final lng = response.data['longitude'];
            if (lat != null && lng != null) {
              return LatLng((lat as num).toDouble(), (lng as num).toDouble());
            }
          }
        } catch (_) {}
      }

      // 2. Try Mappls Geocode API by address
      try {
        final url = 'https://atlas.mapmyindia.com/api/places/geocode?address=${Uri.encodeComponent(address)}&access_token=$apiKey';
        final response = await _dio.get(url);
        if (response.statusCode == 200 && response.data is Map) {
          final cop = response.data['copResults'];
          if (cop is Map && cop['latitude'] != null && cop['longitude'] != null) {
            return LatLng((cop['latitude'] as num).toDouble(), (cop['longitude'] as num).toDouble());
          }
        }
      } catch (_) {}

      // 3. Try Backend proxy
      try {
        final backendUrl = '${AppConfig.apiBaseUrl}/places/geocode?address=${Uri.encodeComponent(address)}';
        final response = await _dio.get(backendUrl);
        if (response.statusCode == 200 && response.data is Map) {
          final lat = response.data['latitude'];
          final lng = response.data['longitude'];
          if (lat != null && lng != null) {
            return LatLng((lat as num).toDouble(), (lng as num).toDouble());
          }
        }
      } catch (_) {}
    }

    return const LatLng(11.6756, 78.1470);
  }

  /// Primary Routing: Mappls Directions API -> Backend Proxy -> OSRM API -> Valhalla -> Haversine
  Future<RouteResult> calculateRoute({
    required LatLng start,
    required LatLng destination,
  }) async {
    final apiKey = AppConfig.mapplsRestApiKey;

    // 1. Try Mappls Route Advanced Driving API
    if (apiKey.isNotEmpty) {
      try {
        final result = await _calculateMapplsDirectionsRoute(start, destination, apiKey);
        debugPrint('[MapService] ✓ Route calculated via Mappls: ${result.distanceKm} km, ${result.durationMinutes} min');
        return result;
      } catch (mError) {
        debugPrint('[MapService] Mappls Directions failed ($mError). Trying backend proxy...');
      }
    }

    // 2. Try Backend /routes/directions proxy (avoids Web CORS)
    try {
      final origin = '${start.latitude},${start.longitude}';
      final dest = '${destination.latitude},${destination.longitude}';
      final backendUrl = '${AppConfig.apiBaseUrl}/routes/directions?origin=$origin&destination=$dest';
      final response = await _dio.get(backendUrl);
      if (response.statusCode == 200 && response.data is Map && response.data['polyline'] != null) {
        final encoded = response.data['polyline'] as String;
        final distKm = (response.data['distanceKm'] as num?)?.toDouble() ?? 0.0;
        final durMin = (response.data['durationMinutes'] as num?)?.toDouble() ?? 0.0;
        final points = encoded.isNotEmpty ? _decodePolyline5(encoded) : [start, destination];
        return RouteResult(
          points: points,
          distanceKm: distKm,
          durationMinutes: durMin,
          provider: response.data['provider']?.toString() ?? 'Mappls',
        );
      }
    } catch (_) {}

    // 3. Try OSRM Public Driving Routing API
    try {
      final result = await _calculateOSRMRoute(start, destination);
      debugPrint('[MapService] ✓ Route calculated via OSRM: ${result.distanceKm} km, ${result.durationMinutes} min');
      return result;
    } catch (osrmError) {
      debugPrint('[MapService] OSRM routing failed ($osrmError). Trying Valhalla...');
      try {
        // 4. Fallback to Valhalla
        final result = await _calculateValhallaRoute(start, destination);
        return result;
      } catch (valhallaError) {
        // 5. Fallback to Haversine direct estimate
        return _generateDirectPolyline(start, destination);
      }
    }
  }

  /// Calculates route using Mappls Route Advanced Driving API
  Future<RouteResult> _calculateMapplsDirectionsRoute(LatLng start, LatLng end, String apiKey) async {
    // Mappls route_adv expects lng,lat;lng,lat
    final coords = '${start.longitude},${start.latitude};${end.longitude},${end.latitude}';
    final url =
        'https://apis.mapmyindia.com/advancedmaps/v1/$apiKey/route_adv/driving/$coords?geometries=polyline&overview=full';

    final response = await _dio.get(url);
    if (response.statusCode == 200 && response.data is Map) {
      final routes = response.data['routes'] as List?;
      if (routes != null && routes.isNotEmpty) {
        final route0 = routes[0];
        final distanceMeters = (route0['distance'] as num?)?.toDouble() ?? 0.0;
        final durationSeconds = (route0['duration'] as num?)?.toDouble() ?? 0.0;
        final geometry = route0['geometry'] as String? ?? '';

        final points = geometry.isNotEmpty
            ? _decodePolyline5(geometry)
            : [start, end];

        return RouteResult(
          points: points,
          distanceKm: double.parse((distanceMeters / 1000.0).toStringAsFixed(2)),
          durationMinutes: double.parse((durationSeconds / 60.0).toStringAsFixed(1)),
          provider: 'Mappls',
        );
      }
    }
    throw Exception('Mappls Directions response not OK');
  }

  /// Decodes standard encoded polyline (5 decimals)
  List<LatLng> _decodePolyline5(String encoded) {
    List<LatLng> points = [];
    int index = 0, len = encoded.length;
    int lat = 0, lng = 0;

    while (index < len) {
      int b, shift = 0, result = 0;
      do {
        b = encoded.codeUnitAt(index++) - 63;
        result |= (b & 0x1f) << shift;
        shift += 5;
      } while (b >= 0x20);
      int dlat = ((result & 1) != 0 ? ~(result >> 1) : (result >> 1));
      lat += dlat;

      shift = 0;
      result = 0;
      do {
        b = encoded.codeUnitAt(index++) - 63;
        result |= (b & 0x1f) << shift;
        shift += 5;
      } while (b >= 0x20);
      int dlng = ((result & 1) != 0 ? ~(result >> 1) : (result >> 1));
      lng += dlng;

      points.add(LatLng(lat / 1E5, lng / 1E5));
    }
    return points;
  }

  /// Calculates route using OSRM Public Routing API
  Future<RouteResult> _calculateOSRMRoute(LatLng start, LatLng end) async {
    final sLng = start.longitude.toStringAsFixed(6);
    final sLat = start.latitude.toStringAsFixed(6);
    final eLng = end.longitude.toStringAsFixed(6);
    final eLat = end.latitude.toStringAsFixed(6);

    final uri = Uri.parse(
      'https://router.project-osrm.org/route/v1/driving/$sLng,$sLat;$eLng,$eLat?overview=full&geometries=geojson',
    );

    final response = await _dio.getUri(uri);

    if (response.statusCode == 200 && response.data != null) {
      final data = response.data is String ? jsonDecode(response.data) : response.data;
      final routes = data['routes'] as List?;

      if (routes != null && routes.isNotEmpty) {
        final route = routes[0];
        final double distanceMeters = (route['distance'] as num).toDouble();
        final double durationSeconds = (route['duration'] as num).toDouble();
        final geometry = route['geometry'];

        final List<LatLng> points = [];
        if (geometry != null && geometry['coordinates'] != null) {
          final coords = geometry['coordinates'] as List;
          for (var c in coords) {
            final double lng = (c[0] as num).toDouble();
            final double lat = (c[1] as num).toDouble();
            points.add(LatLng(lat, lng));
          }
        }

        return RouteResult(
          points: points.isNotEmpty ? points : [start, end],
          distanceKm: double.parse((distanceMeters / 1000.0).toStringAsFixed(2)),
          durationMinutes: double.parse((durationSeconds / 60.0).toStringAsFixed(1)),
          provider: 'OSRM',
        );
      }
    }

    throw Exception('OSRM route calculation failed');
  }

  /// Calculates route using Valhalla
  Future<RouteResult> _calculateValhallaRoute(LatLng start, LatLng end) async {
    const url = 'https://valhalla1.openstreetmap.de/route';
    final payload = {
      'locations': [
        {'lat': start.latitude, 'lon': start.longitude},
        {'lat': end.latitude, 'lon': end.longitude},
      ],
      'costing': 'auto',
      'units': 'kilometers',
    };

    final response = await _dio.post(
      url,
      data: jsonEncode(payload),
      options: Options(headers: {'Content-Type': 'application/json'}),
    );

    if (response.statusCode == 200 && response.data != null) {
      final data = response.data is String ? jsonDecode(response.data) : response.data;
      final trip = data['trip'];
      final summary = trip['summary'];
      final double distanceKm = (summary['length'] as num).toDouble();
      final double durationMinutes = ((summary['time'] as num) / 60.0).toDouble();

      final List<LatLng> points = [];
      final legs = trip['legs'] as List?;
      if (legs != null && legs.isNotEmpty) {
        for (var leg in legs) {
          final String shape = leg['shape'] ?? '';
          if (shape.isNotEmpty) {
            points.addAll(_decodeValhallaPolyline(shape));
          }
        }
      }

      return RouteResult(
        points: points.isNotEmpty ? points : [start, end],
        distanceKm: double.parse(distanceKm.toStringAsFixed(2)),
        durationMinutes: double.parse(durationMinutes.toStringAsFixed(1)),
        provider: 'Valhalla',
      );
    }

    throw Exception('Valhalla response code: ${response.statusCode}');
  }

  /// Decodes Valhalla's 6-decimal precision polyline format
  List<LatLng> _decodeValhallaPolyline(String encoded) {
    List<LatLng> poly = [];
    int index = 0, len = encoded.length;
    int lat = 0, lng = 0;

    while (index < len) {
      int b, shift = 0, result = 0;
      do {
        b = encoded.codeUnitAt(index++) - 63;
        result |= (b & 0x1f) << shift;
        shift += 5;
      } while (b >= 0x20);
      int dlat = ((result & 1) != 0 ? ~(result >> 1) : (result >> 1));
      lat += dlat;

      shift = 0;
      result = 0;
      do {
        b = encoded.codeUnitAt(index++) - 63;
        result |= (b & 0x1f) << shift;
        shift += 5;
      } while (b >= 0x20);
      int dlng = ((result & 1) != 0 ? ~(result >> 1) : (result >> 1));
      lng += dlng;

      poly.add(LatLng(lat / 1e6, lng / 1e6));
    }
    return poly;
  }

  /// Direct linear interpolation polyline when offline or APIs fail
  RouteResult _generateDirectPolyline(LatLng start, LatLng end) {
    const steps = 10;
    List<LatLng> points = [];
    for (int i = 0; i <= steps; i++) {
      final double fraction = i / steps;
      final double lat = start.latitude + (end.latitude - start.latitude) * fraction;
      final double lng = start.longitude + (end.longitude - start.longitude) * fraction;
      points.add(LatLng(lat, lng));
    }

    final double distanceKm = _calculateHaversineDistance(start, end);
    final double durationMins = (distanceKm / 25.0) * 60.0;

    return RouteResult(
      points: points,
      distanceKm: double.parse(distanceKm.toStringAsFixed(2)),
      durationMinutes: double.parse(durationMins.clamp(1.0, 999.0).toStringAsFixed(1)),
      provider: 'Direct Estimate',
    );
  }

  double _calculateHaversineDistance(LatLng p1, LatLng p2) {
    const double r = 6371.0;
    final double dLat = _degToRad(p2.latitude - p1.latitude);
    final double dLng = _degToRad(p2.longitude - p1.longitude);
    final double a = sin(dLat / 2) * sin(dLat / 2) +
        cos(_degToRad(p1.latitude)) *
            cos(_degToRad(p2.latitude)) *
            sin(dLng / 2) *
            sin(dLng / 2);
    final double c = 2 * asin(sqrt(a));
    return r * c;
  }

  double _degToRad(double deg) => deg * (3.141592653589793 / 180.0);
}
