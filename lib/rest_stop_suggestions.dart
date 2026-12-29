import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import 'template.dart';

class RestStopSuggestions extends StatefulWidget {
  const RestStopSuggestions({super.key});

  @override
  State<RestStopSuggestions> createState() => _RestStopSuggestionsState();
}

class _RestStopSuggestionsState extends State<RestStopSuggestions> {
  static const double _searchRadiusMeters = 100000;
  static const int _resultLimit = 3;

  bool _loading = true;
  bool _needsLocationSettings = false;
  bool _needsAppSettings = false;
  String? _message;
  Position? _position;
  List<_RestStop> _stops = [];

  @override
  void initState() {
    super.initState();
    _loadSuggestions();
  }

  Future<void> _loadSuggestions() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _message = null;
      _needsLocationSettings = false;
      _needsAppSettings = false;
    });

    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        _showMessage(
          'Turn on location services to find nearby R&R stops.',
          needsLocationSettings: true,
        );
        return;
      }

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        _showMessage(
          'Allow SafeDrive to use your location to find nearby R&R stops.',
          needsAppSettings: true,
        );
        return;
      }

      final position = await Geolocator.getCurrentPosition(
        locationSettings:
            const LocationSettings(accuracy: LocationAccuracy.medium),
      ).timeout(const Duration(seconds: 20));
      if (!mounted) return;
      setState(() => _position = position);

      final stops = await _fetchNearbyStops(position);
      if (!mounted) return;
      setState(() {
        _stops = stops;
        _loading = false;
        _message =
            stops.isEmpty ? 'No mapped R&R stops found within 100 km.' : null;
      });
    } on TimeoutException {
      _showMessage('Could not get your location. Check GPS and try again.');
    } catch (_) {
      _showMessage(
        'Could not load nearby R&R stops. Check your connection and retry.',
      );
    }
  }

  Future<List<_RestStop>> _fetchNearbyStops(Position position) async {
    final query = '''
[out:json][timeout:20];
(
  nwr(around:${_searchRadiusMeters.toInt()},${position.latitude},${position.longitude})["highway"="services"];
  nwr(around:${_searchRadiusMeters.toInt()},${position.latitude},${position.longitude})["highway"="rest_area"];
  nwr(around:${_searchRadiusMeters.toInt()},${position.latitude},${position.longitude})["amenity"="rest_area"];
);
out center tags;
''';

    final response = await _requestOverpass(query);

    if (response.statusCode != 200) {
      throw const FormatException('OpenStreetMap search failed.');
    }

    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Unexpected OpenStreetMap response.');
    }
    final elements = decoded['elements'];
    if (elements is! List) return [];

    final seen = <String>{};
    final stops = <_RestStop>[];
    for (final element in elements.whereType<Map>()) {
      final rawTags = element['tags'];
      if (rawTags is! Map) continue;
      final tags = Map<String, dynamic>.from(rawTags);
      final center = element['center'];
      final latitude = double.tryParse(
        '${element['lat'] ?? (center is Map ? center['lat'] : null)}',
      );
      final longitude = double.tryParse(
        '${element['lon'] ?? (center is Map ? center['lon'] : null)}',
      );
      if (latitude == null || longitude == null) continue;

      final rawName = (tags['name'] ?? tags['name:en'])?.toString().trim();
      final coordinateKey =
          '${latitude.toStringAsFixed(4)},${longitude.toStringAsFixed(4)}';
      final key = '${rawName?.toLowerCase() ?? ''}|$coordinateKey';
      if (!seen.add(key)) continue;

      final address = (tags['addr:full'] ?? '').toString().trim().isNotEmpty
          ? tags['addr:full'].toString().trim()
          : [tags['addr:suburb'], tags['addr:city'], tags['addr:state']]
              .whereType<String>()
              .map((part) => part.trim())
              .where((part) => part.isNotEmpty)
              .toSet()
              .join(', ');

      stops.add(
        _RestStop(
          name: rawName?.isNotEmpty == true
              ? rawName!
              : (tags['highway'] == 'services' ? 'Service area' : 'Rest area'),
          address: address,
          latitude: latitude,
          longitude: longitude,
          tags: tags,
          distanceKm: Geolocator.distanceBetween(
                position.latitude,
                position.longitude,
                latitude,
                longitude,
              ) /
              1000,
        ),
      );
    }

    stops.sort((a, b) => a.distanceKm.compareTo(b.distanceKm));
    return stops.take(_resultLimit).toList();
  }

  void _showMessage(
    String message, {
    bool needsLocationSettings = false,
    bool needsAppSettings = false,
  }) {
    if (!mounted) return;
    setState(() {
      _loading = false;
      _message = message;
      _needsLocationSettings = needsLocationSettings;
      _needsAppSettings = needsAppSettings;
      _stops = [];
    });
  }

  Future<void> _openSettings() async {
    if (_needsLocationSettings) {
      await Geolocator.openLocationSettings();
    } else if (_needsAppSettings) {
      await Geolocator.openAppSettings();
    }
  }

  void _showStopDetails(_RestStop stop) {
    final position = _position;
    if (position == null) return;
    showDialog<void>(
      context: context,
      builder: (_) => _RestStopDetailsDialog(
        stop: stop,
        origin: position,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(25),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'NEARBY R&R SUGGESTIONS',
                  style: TextStyle(
                    color: AppColors.grey,
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF4E5),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: const Text(
                  'GPS NEARBY',
                  style: TextStyle(
                    color: Color(0xFFB95E00),
                    fontSize: 9,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: 'Refresh nearby R&R suggestions',
                visualDensity: VisualDensity.compact,
                onPressed: _loading ? null : _loadSuggestions,
                icon: const Icon(Icons.refresh, size: 19),
                color: AppColors.blue,
              ),
            ],
          ),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 18),
              child: Center(
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
              ),
            )
          else if (_message != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _message!,
                      style: const TextStyle(
                        color: AppColors.grey,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  if (_needsLocationSettings || _needsAppSettings)
                    TextButton(
                      onPressed: _openSettings,
                      child: const Text('Settings'),
                    ),
                  TextButton(
                    onPressed: _loadSuggestions,
                    child: const Text('Retry'),
                  ),
                ],
              ),
            )
          else ...[
            const SizedBox(height: 8),
            const Text(
              'R&R LOCATIONS',
              style: TextStyle(
                color: AppColors.grey,
                fontSize: 10,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.3,
              ),
            ),
            const SizedBox(height: 8),
            _mapView(),
            const SizedBox(height: 14),
            const Text(
              'NEAREST STOPS',
              style: TextStyle(
                color: AppColors.grey,
                fontSize: 10,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.3,
              ),
            ),
            const SizedBox(height: 8),
            for (var index = 0; index < _stops.length; index++) ...[
              if (index > 0) const SizedBox(height: 9),
              _stopTile(_stops[index]),
            ],
            const SizedBox(height: 10),
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Straight-line distance',
                    style: TextStyle(fontSize: 9, color: Color(0xFF9AA6B5)),
                  ),
                ),
                InkWell(
                  onTap: () => launchUrl(
                    Uri.https('www.openstreetmap.org', '/copyright'),
                    mode: LaunchMode.externalApplication,
                  ),
                  child: const Text(
                    '© OpenStreetMap contributors',
                    style: TextStyle(fontSize: 9, color: AppColors.grey),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _mapView() {
    final position = _position!;
    final currentPoint = LatLng(position.latitude, position.longitude);
    final points = [
      currentPoint,
      for (final stop in _stops) LatLng(stop.latitude, stop.longitude),
    ];

    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: SizedBox(
        height: 225,
        child: Stack(
          children: [
            FlutterMap(
              options: MapOptions(
                initialCameraFit: CameraFit.coordinates(
                  coordinates: points,
                  padding: const EdgeInsets.all(38),
                  maxZoom: 15,
                ),
                minZoom: 3,
                maxZoom: 18,
              ),
              children: [
                TileLayer(
                  urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                  userAgentPackageName: 'com.example.safedrive',
                  maxNativeZoom: 19,
                ),
                MarkerLayer(
                  markers: [
                    Marker(
                      point: currentPoint,
                      width: 44,
                      height: 52,
                      alignment: Alignment.bottomCenter,
                      child: const Icon(
                        Icons.my_location,
                        color: AppColors.blue,
                        size: 34,
                      ),
                    ),
                    for (final stop in _stops)
                      Marker(
                        point: LatLng(stop.latitude, stop.longitude),
                        width: 44,
                        height: 52,
                        alignment: Alignment.bottomCenter,
                        child: GestureDetector(
                          onTap: () => _showStopDetails(stop),
                          child: const Icon(
                            Icons.location_on,
                            color: Color(0xFFE58A12),
                            size: 42,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
            Positioned(
              left: 8,
              bottom: 8,
              child: Material(
                color: Colors.white.withValues(alpha: 0.92),
                borderRadius: BorderRadius.circular(5),
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 5, vertical: 3),
                  child: Text(
                    '© OpenStreetMap contributors',
                    style: TextStyle(fontSize: 8, color: AppColors.navy),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _stopTile(_RestStop stop) {
    final subtitle = stop.address.isNotEmpty
        ? stop.address
        : '${stop.latitude.toStringAsFixed(4)}, ${stop.longitude.toStringAsFixed(4)}';

    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: () => _showStopDetails(stop),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
          decoration: BoxDecoration(
            color: const Color(0xFFF7F9FC),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: const Color(0xFFEEF2F7)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      stop.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.navy,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.grey,
                        fontSize: 10,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                decoration: BoxDecoration(
                  color: const Color(0xFFEEF5FF),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Text(
                  '${stop.distanceKm.toStringAsFixed(1)} km',
                  style: const TextStyle(
                    color: AppColors.blue,
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RestStopDetailsDialog extends StatefulWidget {
  const _RestStopDetailsDialog({required this.stop, required this.origin});

  final _RestStop stop;
  final Position origin;

  @override
  State<_RestStopDetailsDialog> createState() => _RestStopDetailsDialogState();
}

class _RestStopDetailsDialogState extends State<_RestStopDetailsDialog> {
  late final Future<_RoadEstimate?> _route = _fetchRoadEstimate();
  late final Future<List<String>> _nearbyFacilities = _fetchNearbyFacilities();

  Future<_RoadEstimate?> _fetchRoadEstimate() async {
    final uri = Uri.https(
      'router.project-osrm.org',
      '/route/v1/driving/'
          '${widget.origin.longitude},${widget.origin.latitude};'
          '${widget.stop.longitude},${widget.stop.latitude}',
      const {'overview': 'false'},
    );
    final response = await http.get(uri).timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) return null;

    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic> || decoded['code'] != 'Ok') {
      return null;
    }
    final routes = decoded['routes'];
    if (routes is! List || routes.isEmpty || routes.first is! Map) return null;
    final route = routes.first as Map;
    final distance = double.tryParse('${route['distance']}');
    final duration = double.tryParse('${route['duration']}');
    if (distance == null || duration == null) return null;
    return _RoadEstimate(distanceMeters: distance, durationSeconds: duration);
  }

  Future<List<String>> _fetchNearbyFacilities() async {
    final query = '''
[out:json][timeout:15];
(
  nwr(around:300,${widget.stop.latitude},${widget.stop.longitude})["amenity"="fuel"];
  nwr(around:300,${widget.stop.latitude},${widget.stop.longitude})["amenity"="toilets"];
  nwr(around:300,${widget.stop.latitude},${widget.stop.longitude})["amenity"="restaurant"];
  nwr(around:300,${widget.stop.latitude},${widget.stop.longitude})["amenity"="fast_food"];
  nwr(around:300,${widget.stop.latitude},${widget.stop.longitude})["amenity"="cafe"];
  nwr(around:300,${widget.stop.latitude},${widget.stop.longitude})["amenity"="place_of_worship"];
  nwr(around:300,${widget.stop.latitude},${widget.stop.longitude})["shop"="convenience"];
);
out tags;
''';
    try {
      final response = await _requestOverpass(query);
      if (response.statusCode != 200) return widget.stop.facilities;

      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic> || decoded['elements'] is! List) {
        return widget.stop.facilities;
      }

      final facilities = widget.stop.facilities.toSet();
      for (final element in (decoded['elements'] as List).whereType<Map>()) {
        final rawTags = element['tags'];
        if (rawTags is! Map) continue;
        final tags = Map<String, dynamic>.from(rawTags);
        switch (tags['amenity']) {
          case 'fuel':
            facilities.add('Fuel');
            break;
          case 'toilets':
            facilities.add('Restrooms');
            break;
          case 'restaurant':
            facilities.add('Restaurant');
            break;
          case 'fast_food':
            facilities.add('Fast food');
            break;
          case 'cafe':
            facilities.add('Cafe');
            break;
          case 'place_of_worship':
            facilities.add(
              tags['religion'] == 'muslim' ? 'Surau' : 'Place of worship',
            );
            break;
        }
        if (tags['shop'] == 'convenience') facilities.add('Convenience shop');
      }
      return facilities.toList();
    } catch (_) {
      return widget.stop.facilities;
    }
  }

  Future<void> _startNavigation() async {
    final uri = Uri.https('www.google.com', '/maps/dir/', {
      'api': '1',
      'destination': '${widget.stop.latitude},${widget.stop.longitude}',
      'travelmode': 'driving',
    });
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!mounted) return;
    Navigator.of(context).pop();
    if (!launched) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open a navigation app.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const CircleAvatar(
                  radius: 21,
                  backgroundColor: Color(0xFFEEF5FF),
                  child: Icon(Icons.navigation, color: AppColors.blue),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'SAFE ROUTE READY',
                        style: TextStyle(
                          color: Color(0xFF168B6A),
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.4,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        widget.stop.name,
                        style: const TextStyle(
                          color: AppColors.navy,
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Close',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFF7F9FC),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                children: [
                  _detailRow(
                    'Location',
                    widget.stop.address.isNotEmpty
                        ? widget.stop.address
                        : '${widget.stop.latitude.toStringAsFixed(5)}, ${widget.stop.longitude.toStringAsFixed(5)}',
                  ),
                  const SizedBox(height: 8),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Expanded(
                        child: Text(
                          'Distance & ETA',
                          style: TextStyle(
                            color: AppColors.grey,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      FutureBuilder<_RoadEstimate?>(
                        future: _route,
                        builder: (context, snapshot) {
                          final estimate = snapshot.data;
                          final text = snapshot.connectionState !=
                                  ConnectionState.done
                              ? 'Calculating route…'
                              : estimate == null
                                  ? 'Route estimate unavailable'
                                  : '${(estimate.distanceMeters / 1000).toStringAsFixed(1)} km • ~${(estimate.durationSeconds / 60).round()} mins';
                          return Flexible(
                            child: Text(
                              text,
                              textAlign: TextAlign.end,
                              style: const TextStyle(
                                color: AppColors.blue,
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  _facilitiesRow(),
                ],
              ),
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _startNavigation,
                icon: const Icon(Icons.turn_right),
                label: const Text('Start Turn-by-Turn Navigation'),
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.blue,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 13),
                  textStyle: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            const Center(
              child: Text(
                'Road estimate by Open Source Routing Machine',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 9, color: Color(0xFF9AA6B5)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _detailRow(String label, String value) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 94,
            child: Text(
              label,
              style: const TextStyle(color: AppColors.grey, fontSize: 12),
            ),
          ),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: const TextStyle(
                color: AppColors.navy,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      );

  Widget _facilitiesRow() => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(
            width: 94,
            child: Text(
              'Facilities',
              style: TextStyle(color: AppColors.grey, fontSize: 12),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: FutureBuilder<List<String>>(
              future: _nearbyFacilities,
              builder: (context, snapshot) {
                final text = snapshot.connectionState != ConnectionState.done
                    ? 'Checking nearby facilities…'
                    : (snapshot.data?.isNotEmpty == true
                        ? snapshot.data!.join(', ')
                        : 'Not listed in OpenStreetMap');
                return Text(
                  text,
                  textAlign: TextAlign.end,
                  style: const TextStyle(
                    color: AppColors.navy,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                );
              },
            ),
          ),
        ],
      );
}

class _RoadEstimate {
  final double distanceMeters;
  final double durationSeconds;

  const _RoadEstimate({
    required this.distanceMeters,
    required this.durationSeconds,
  });
}

class _RestStop {
  final String name;
  final String address;
  final double latitude;
  final double longitude;
  final Map<String, dynamic> tags;
  final double distanceKm;

  const _RestStop({
    required this.name,
    required this.address,
    required this.latitude,
    required this.longitude,
    required this.tags,
    required this.distanceKm,
  });

  List<String> get facilities {
    final values = <String>[];
    void addIfMapped(String key, String label) {
      final value = tags[key]?.toString().toLowerCase();
      if (value != null &&
          value.isNotEmpty &&
          value != 'no' &&
          value != 'false') {
        values.add(label);
      }
    }

    if (tags['opening_hours']?.toString().contains('24/7') == true) {
      values.add('24h');
    }
    addIfMapped('fuel', 'Fuel');
    addIfMapped('toilets', 'Restrooms');
    addIfMapped('restaurant', 'Restaurant');
    addIfMapped('fast_food', 'Fast food');
    addIfMapped('cafe', 'Cafe');
    addIfMapped('prayer_room', 'Prayer room');
    addIfMapped('shower', 'Shower');
    addIfMapped('drinking_water', 'Drinking water');
    addIfMapped('shop', 'Shop');
    addIfMapped('atm', 'ATM');
    return values;
  }
}

Future<http.Response> _requestOverpass(String query) async {
  final endpoints = [
    Uri.https('overpass-api.de', '/api/interpreter'),
    Uri.https('ovp.dresel.systems', '/api-as/interpreter'),
  ];
  Object? lastError;

  for (final endpoint in endpoints) {
    try {
      final response = await http.post(
        endpoint,
        headers: const {'User-Agent': 'SafeDrive Flutter app'},
        body: {'data': query},
      ).timeout(const Duration(seconds: 18));
      if (response.statusCode == 200) return response;
      lastError = 'HTTP ${response.statusCode}';
    } catch (error) {
      lastError = error;
    }
  }

  throw Exception('OpenStreetMap search failed: $lastError');
}
