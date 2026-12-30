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
  // Search close by first because it is faster, then widen if nothing is found.
  static const List<int> _searchRadiiKm = [30, 100];
  static const int _resultLimit = 3;

  bool _loading = true;
  bool _needsLocationSettings = false;
  bool _needsAppSettings = false;
  bool _hasError = false;
  bool _usingLastKnownLocation = false;
  String _status = 'Getting your location...';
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
      _hasError = false;
      _usingLastKnownLocation = false;
      _status = 'Getting your location...';
      _message = null;
      _needsLocationSettings = false;
      _needsAppSettings = false;
    });

    final position = await _findPosition();
    if (position == null || !mounted) return;
    setState(() => _position = position);

    try {
      var stops = <_RestStop>[];
      for (final radiusKm in _searchRadiiKm) {
        _setStatus('Searching for R&R stops within $radiusKm km...');
        stops = await _fetchNearbyStops(position, radiusKm);
        if (!mounted) return;
        if (stops.isNotEmpty) break;
      }

      setState(() {
        _stops = stops;
        _loading = false;
        _message = stops.isEmpty
            ? 'Search finished. No R&R stops found within '
                '${_searchRadiiKm.last} km of your location.'
            : null;
      });
    } catch (error) {
      debugPrint('R&R search error: $error');
      _showMessage(
        'Could not reach the R&R map servers. Check your internet connection, '
        'then tap Retry.',
      );
    }
  }

  // Returns null after showing a message when no location is available.
  Future<Position?> _findPosition() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        _showMessage(
          'Turn on location services to find nearby R&R stops.',
          needsLocationSettings: true,
        );
        return null;
      }

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        _setStatus('Waiting for location permission...');
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        _showMessage(
          'Allow SafeDrive to use your location to find nearby R&R stops.',
          needsAppSettings: true,
        );
        return null;
      }

      _setStatus('Getting your location...');
      try {
        return await Geolocator.getCurrentPosition(
          locationSettings:
              const LocationSettings(accuracy: LocationAccuracy.medium),
        ).timeout(const Duration(seconds: 15));
      } catch (error) {
        debugPrint('R&R current location error: $error');
        final lastKnown = await Geolocator.getLastKnownPosition();
        if (lastKnown == null) rethrow;
        _usingLastKnownLocation = true;
        return lastKnown;
      }
    } catch (error) {
      debugPrint('R&R location error: $error');
      _showMessage(
        'Could not get your location. Move to an open area or check GPS, '
        'then tap Retry.',
      );
      return null;
    }
  }

  void _setStatus(String status) {
    if (!mounted) return;
    setState(() => _status = status);
  }

  Future<List<_RestStop>> _fetchNearbyStops(
    Position position,
    int radiusKm,
  ) async {
    final around =
        'around:${radiusKm * 1000},${position.latitude},${position.longitude}';
    final query = '''
[out:json][timeout:20];
(
  nwr($around)["highway"="services"];
  nwr($around)["highway"="rest_area"];
  nwr($around)["amenity"="rest_area"];
);
out center tags;
''';

    final response = await _requestOverpass(
      query,
      onRetry: () => _setStatus('Still searching. Trying another server...'),
    );

    final decoded = jsonDecode(response.body);
    final elements = decoded['elements'] as List;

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
      _hasError = true;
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
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 18),
              child: Row(
                children: [
                  const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      _status,
                      style: const TextStyle(
                        color: AppColors.navy,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            )
          else if (_message != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                children: [
                  Icon(
                    _hasError ? Icons.error_outline : Icons.info_outline,
                    color: _hasError ? Colors.red : AppColors.blue,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _message!,
                      style: const TextStyle(
                        color: AppColors.navy,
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
            Text(
              '${_stops.length} nearest R&R '
              '${_stops.length == 1 ? 'stop' : 'stops'} found'
              '${_usingLastKnownLocation ? ' (using your last known location)' : ''}',
              style: const TextStyle(
                color: Color(0xFF168B6A),
                fontSize: 12,
                fontWeight: FontWeight.w700,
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

Future<http.Response> _requestOverpass(
  String query, {
  VoidCallback? onRetry,
}) async {
  // The Asia server covers Malaysia. The others are worldwide backups.
  final endpoints = [
    Uri.https('ovp.dresel.systems', '/api-as/interpreter'),
    Uri.https('overpass.private.coffee', '/api/interpreter'),
    Uri.https('overpass-api.de', '/api/interpreter'),
  ];
  Object? lastError;

  for (var index = 0; index < endpoints.length; index++) {
    if (index > 0) onRetry?.call();
    try {
      final response = await http.post(
        endpoints[index],
        headers: const {'User-Agent': 'SafeDrive Flutter app'},
        body: {'data': query},
      ).timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) {
        lastError = 'HTTP ${response.statusCode}';
        continue;
      }

      // Overpass can answer 200 with a "remark" when the search itself failed.
      final decoded = jsonDecode(response.body);
      if (decoded is Map &&
          decoded['elements'] is List &&
          decoded['remark'] == null) {
        return response;
      }
      lastError = 'Incomplete answer from ${endpoints[index].host}';
    } catch (error) {
      lastError = error;
    }
  }

  throw Exception('OpenStreetMap search failed: $lastError');
}
