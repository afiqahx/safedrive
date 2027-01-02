import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:flutter/services.dart';
import 'services/api_service.dart';
import 'template.dart';

class LocationPage extends StatefulWidget {
  final int userID;
  final String username;
  final String inviteCode;

  const LocationPage({
    super.key,
    required this.userID,
    required this.username,
    required this.inviteCode,
  });

  @override
  State<LocationPage> createState() => _LocationPageState();
}

class _LocationPageState extends State<LocationPage> {
  final MapController _mapController = MapController();
  final _usernameController = TextEditingController();
  final _scrollController = ScrollController();
  final TextEditingController inviteCodeController = TextEditingController();
  List<Map<String, dynamic>> _members = [];
  Position? _position;
  bool _loading = true;
  bool _sharing = true;
  bool _permissionDenied = false;
  bool _mapReady = false;
  bool _hasAutoFitLocations = false;
  String? _locationError;
  Timer? _refreshTimer;
  Timer? _locationTimer;
  int get userID => widget.userID;

  @override
  void initState() {
    super.initState();
    _refresh();
    _refreshTimer =
        Timer.periodic(const Duration(seconds: 8), (_) => _refresh());
    _locationTimer =
        Timer.periodic(const Duration(seconds: 20), (_) => _updateLocation());
    _updateLocation();
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _locationTimer?.cancel();
    _usernameController.dispose();
    _scrollController.dispose();
    inviteCodeController.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (widget.userID <= 0) return;
    final members = await ApiService.getFamilyMembers(widget.userID);
    if (!mounted) return;
    setState(() {
      _members = members;
      _loading = false;
    });
    _autoFitLocationsOnce();
  }

  Future<void> _updateLocation() async {
    if (widget.userID <= 0) return;
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        if (mounted)
          setState(() => _locationError =
              'Turn on location services to share your position.');
        return;
      }
      if (_permissionDenied) return;
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied)
        permission = await Geolocator.requestPermission();
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        _permissionDenied = true;
        if (mounted)
          setState(() =>
              _locationError = 'Allow location access to share your position.');
        return;
      }
      final position = await Geolocator.getCurrentPosition(
        locationSettings:
            const LocationSettings(accuracy: LocationAccuracy.medium),
      );
      if (!mounted) return;
      setState(() {
        _position = position;
        _locationError = null;
      });
      _autoFitLocationsOnce();
      if (!_sharing) return;
      await ApiService.updateLiveLocation(
        userID: widget.userID,
        latitude: position.latitude,
        longitude: position.longitude,
        speedKmh: (position.speed * 3.6).clamp(0, 300).toDouble(),
        locationName:
            '${position.latitude.toStringAsFixed(5)}, ${position.longitude.toStringAsFixed(5)}',
      );
    } catch (_) {
      if (mounted)
        setState(
            () => _locationError = 'Could not read your current location.');
    }
  }

  Future<void> _addMember() async {
    inviteCodeController.clear();

    final inviteCode = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Add a Family Member'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // OWNER'S INVITATION CODE
              const Text(
                'Your Invitation Code',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 14,
                ),
              ),

              const SizedBox(height: 8),

              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFF0F3F8),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: SelectableText(
                        widget.inviteCode,
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 2,
                          color: Color(0xFF2878D0),
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.copy),
                      onPressed: () {
                        Clipboard.setData(
                          ClipboardData(text: widget.inviteCode),
                        );

                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Invitation code copied!'),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 20),

              // ENTER ANOTHER USER'S INVITATION CODE
              const Text(
                "Enter Member's Invitation Code",
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 14,
                ),
              ),

              const SizedBox(height: 8),

              TextField(
                controller: inviteCodeController,
                autofocus: true,
                textCapitalization: TextCapitalization.characters,
                decoration: const InputDecoration(
                  labelText: 'Invite Code',
                  hintText: 'e.g. ABC12345',
                  prefixIcon: Icon(Icons.vpn_key),
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (value) {
                  Navigator.pop(dialogContext, value.trim());
                },
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(
                dialogContext,
                inviteCodeController.text.trim(),
              );
            },
            child: const Text('Add'),
          ),
        ],
      ),
    );

    if (inviteCode == null || inviteCode.isEmpty || !mounted) {
      return;
    }

    final result = await ApiService.addFamilyMember(
      parentUserID: userID,
      inviteCode: inviteCode,
    );

    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(result['message'] ?? 'Something went wrong.'),
      ),
    );

    if (result['success'] == true) {
      await _refresh();
    }
  }

  Future<void> _removeMember(Map<String, dynamic> member) async {
    final memberUserID = int.tryParse('${member['userID']}');
    if (memberUserID == null) return;
    final name = member['username']?.toString() ?? 'this member';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Remove family member?'),
        content: Text('Remove $name from your family circle?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Remove', style: TextStyle(color: Colors.red))),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final result = await ApiService.removeFamilyMember(
        parentUserID: widget.userID, memberUserID: memberUserID);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(result['message'] as String)));
    if (result['success'] == true) await _refresh();
  }

  bool _isSharing(Map<String, dynamic> member) =>
      member['isSharing'] == true || member['isSharing'] == 1;

  int get _activeCount => _members
      .where(
          (member) => _isSharing(member) && member['driverStatus'] != 'Offline')
      .length;

  List<LatLng> get _mapPoints {
    final points = <LatLng>[];
    if (_position != null) {
      points.add(LatLng(_position!.latitude, _position!.longitude));
    }
    for (final member in _members.where(_isSharing)) {
      final latitude = double.tryParse('${member['latitude']}');
      final longitude = double.tryParse('${member['longitude']}');
      if (latitude != null &&
          longitude != null &&
          latitude >= -90 &&
          latitude <= 90 &&
          longitude >= -180 &&
          longitude <= 180) {
        points.add(LatLng(latitude, longitude));
      }
    }
    return points;
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: [
          Row(
            children: [
              const Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Live Location',
                          style: TextStyle(
                              fontSize: 23,
                              fontWeight: FontWeight.w800,
                              color: AppColors.navy)),
                      SizedBox(height: 4),
                      Text('Share live trips, location & safety alerts.',
                          style:
                              TextStyle(fontSize: 12, color: AppColors.grey)),
                    ]),
              ),
              FilledButton.icon(
                onPressed: _addMember,
                icon: const Icon(Icons.person_add_alt_1, size: 16),
                label: const Text('Add User',
                    style:
                        TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                style: FilledButton.styleFrom(
                    backgroundColor: AppColors.blue,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 13, vertical: 12)),
              ),
            ],
          ),
          const SizedBox(height: 16),
          _buildMapCard(),
          const SizedBox(height: 16),
          _buildDriversCard(),
        ],
      ),
    );
  }

  Widget _buildMapCard() {
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: _cardDecoration(),
      child: Column(children: [
        SizedBox(
          height: 180,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(17),
            child: _buildMapSurface(),
          ),
        ),
        const SizedBox(height: 12),
        Row(children: [
          CircleAvatar(
              radius: 16,
              backgroundColor: AppColors.blue,
              child: Text(_initials(widget.username),
                  style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 10))),
          const SizedBox(width: 9),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(_position == null ? 'Your location' : 'Current location',
                    style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                        color: AppColors.navy)),
                Text(
                    _locationError ??
                        (_position == null
                            ? 'Waiting for GPS location'
                            : '${(_position!.speed * 3.6).clamp(0, 300).toStringAsFixed(0)} km/h • Updated ${_timeAgo(_position!.timestamp)}'),
                    style: const TextStyle(fontSize: 10, color: AppColors.grey),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
              ])),
          TextButton(
              onPressed: () => _showActivity(context),
              child: const Text('View Activity',
                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700))),
          IconButton(
              tooltip: 'Refresh locations',
              onPressed: () async {
                await _updateLocation();
                await _refresh();
              },
              icon: const Icon(Icons.refresh, size: 19, color: AppColors.blue)),
        ]),
      ]),
    );
  }

  Widget _buildMapSurface() {
    final points = _mapPoints;
    if (points.isEmpty) {
      return Container(
        color: const Color(0xFFEFF3F6),
        alignment: Alignment.center,
        padding: const EdgeInsets.all(20),
        child: const Text(
          'Your map will appear when GPS or a family member shares a location.',
          textAlign: TextAlign.center,
          style: TextStyle(color: AppColors.grey, fontSize: 11),
        ),
      );
    }

    final mapOptions = points.length > 1
        ? MapOptions(
            initialCameraFit: CameraFit.coordinates(
              coordinates: points,
              padding: const EdgeInsets.all(42),
              maxZoom: 16,
            ),
            minZoom: 3,
            maxZoom: 19,
            onMapReady: _onMapReady,
          )
        : MapOptions(
            initialCenter: points.first,
            initialZoom: 16,
            minZoom: 3,
            maxZoom: 19,
            onMapReady: _onMapReady,
          );

    return Stack(children: [
      FlutterMap(
        mapController: _mapController,
        options: mapOptions,
        children: [
          TileLayer(
            urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
            userAgentPackageName: 'com.example.safedrive',
            maxNativeZoom: 19,
          ),
          MarkerLayer(markers: _buildMapMarkers()),
        ],
      ),
      Positioned(
        left: 10,
        top: 10,
        child: _pill(
          Icons.circle,
          '$_activeCount Circle Members Active',
          const Color(0xFF178A68),
        ),
      ),
      Positioned(
        right: 7,
        bottom: 7,
        child: Material(
          color: Colors.white.withOpacity(.92),
          borderRadius: BorderRadius.circular(5),
          child: const Padding(
            padding: EdgeInsets.symmetric(horizontal: 5, vertical: 3),
            child: Text(
              '© OpenStreetMap contributors',
              style: TextStyle(fontSize: 8, color: Color(0xFF334155)),
            ),
          ),
        ),
      ),
      Positioned(
        right: 8,
        top: 8,
        child: Material(
          color: Colors.white,
          shape: const CircleBorder(),
          elevation: 2,
          child: IconButton(
            tooltip: 'Show all sharing locations',
            visualDensity: VisualDensity.compact,
            onPressed: _fitMapToLocations,
            icon: const Icon(Icons.center_focus_strong, size: 18),
          ),
        ),
      ),
    ]);
  }

  void _onMapReady() {
    _mapReady = true;
    _autoFitLocationsOnce();
  }

  void _autoFitLocationsOnce() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_mapReady ||
          _hasAutoFitLocations ||
          _mapPoints.length < 2) {
        return;
      }
      _fitMapToLocations();
      _hasAutoFitLocations = true;
    });
  }

  List<Marker> _buildMapMarkers() {
    final markers = <Marker>[];
    if (_position case final position?) {
      markers.add(
        Marker(
          point: LatLng(position.latitude, position.longitude),
          width: 100,
          height: 60,
          alignment: Alignment.bottomCenter,
          child: _mapMarker(_initials(widget.username), AppColors.blue, 'You'),
        ),
      );
    }

    for (final member in _members.where(_isSharing)) {
      final latitude = double.tryParse('${member['latitude']}');
      final longitude = double.tryParse('${member['longitude']}');
      if (latitude == null ||
          longitude == null ||
          latitude < -90 ||
          latitude > 90 ||
          longitude < -180 ||
          longitude > 180) {
        continue;
      }
      final status = member['driverStatus']?.toString();
      final color = switch (status) {
        'Alert Active' => const Color(0xFFE64A54),
        'Rest Stop' => const Color(0xFFE58A12),
        _ => const Color(0xFF129B79),
      };
      markers.add(
        Marker(
          point: LatLng(latitude, longitude),
          width: 110,
          height: 60,
          alignment: Alignment.bottomCenter,
          child: GestureDetector(
            onTap: () => _showMemberDetails(member),
            child: _mapMarker(
              _initials(member['username']?.toString() ?? '?'),
              color,
              member['username']?.toString() ?? 'Member',
            ),
          ),
        ),
      );
    }
    return markers;
  }

  void _fitMapToLocations() {
    final points = _mapPoints;
    if (!_mapReady || points.isEmpty) return;
    if (points.length == 1) {
      _mapController.move(points.first, 16);
    } else {
      _mapController.fitCamera(
        CameraFit.coordinates(
          coordinates: points,
          padding: const EdgeInsets.all(42),
          maxZoom: 16,
        ),
      );
    }
  }

  Widget _buildDriversCard() {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 13, 14, 10),
      decoration: _cardDecoration(),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Expanded(
              child: Text('CONNECTED DRIVERS',
                  style: TextStyle(
                      fontSize: 10,
                      letterSpacing: .4,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF9AA6B5)))),
          Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: BoxDecoration(
                  color: const Color(0xFFEAF2FC),
                  borderRadius: BorderRadius.circular(15)),
              child: Text('${_members.length} Members',
                  style: const TextStyle(
                      color: AppColors.blue,
                      fontSize: 10,
                      fontWeight: FontWeight.w700))),
        ]),
        const SizedBox(height: 10),
        if (_loading)
          const Padding(
              padding: EdgeInsets.all(20),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)))
        else if (_members.isEmpty)
          _emptyMembers()
        else
          ..._members.map(_memberTile),
      ]),
    );
  }

  Widget _emptyMembers() => Padding(
        padding: const EdgeInsets.symmetric(vertical: 20),
        child: Center(
            child: Column(children: [
          const Icon(Icons.group_add_outlined,
              color: Color(0xFFB5C0CD), size: 28),
          const SizedBox(height: 6),
          const Text('No connected drivers yet',
              style: TextStyle(
                  color: AppColors.navy,
                  fontWeight: FontWeight.w600,
                  fontSize: 12)),
          const SizedBox(height: 3),
          Text(
              _locationError ??
                  'Add a member using their invite code to share live locations.',
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.grey, fontSize: 10)),
        ])),
      );

  Widget _memberTile(Map<String, dynamic> member) {
    final sharing = _isSharing(member);
    final status =
        sharing ? (member['driverStatus']?.toString() ?? 'Offline') : 'Offline';
    final color = switch (status) {
      'Alert Active' => const Color(0xFFE64A54),
      'Rest Stop' => const Color(0xFFE58A12),
      'Attentive' => const Color(0xFF18A983),
      _ => const Color(0xFF9AA6B5),
    };
    final name = member['username']?.toString() ?? 'Driver';
    final place = sharing ? member['locationName']?.toString() : null;
    return InkWell(
      onTap: () => _showMemberDetails(member),
      borderRadius: BorderRadius.circular(15),
      child: Container(
        margin: const EdgeInsets.only(bottom: 7),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        decoration: BoxDecoration(
            color: const Color(0xFFF7F9FC),
            border: Border.all(color: const Color(0xFFEEF1F5)),
            borderRadius: BorderRadius.circular(15)),
        child: Row(children: [
          CircleAvatar(
              radius: 17,
              backgroundColor: color.withOpacity(.14),
              child: Text(_initials(name),
                  style: TextStyle(
                      color: color,
                      fontSize: 10,
                      fontWeight: FontWeight.w800))),
          const SizedBox(width: 9),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Row(children: [
                  Expanded(
                      child: Text(name,
                          style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: AppColors.navy),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis)),
                  Text(_timeAgo(member['recordedAt']),
                      style: const TextStyle(
                          fontSize: 8, color: Color(0xFF9AA6B5)))
                ]),
                Text(
                    '${place?.isNotEmpty == true ? place : 'Location not shared'}${member['speedKmh'] == null ? '' : ' • ${member['speedKmh']} km/h'}',
                    style: const TextStyle(fontSize: 9, color: AppColors.grey),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
              ])),
          const SizedBox(width: 4),
          Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 4),
          Text(status,
              style: TextStyle(
                  fontSize: 9, color: color, fontWeight: FontWeight.w700)),
          const SizedBox(width: 3),
          const Icon(Icons.chevron_right, color: Color(0xFF9AA6B5), size: 18),
        ]),
      ),
    );
  }

  void _showMemberDetails(Map<String, dynamic> member) {
    final sharing = _isSharing(member);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
          child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 26),
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(member['username']?.toString() ?? 'Driver',
                  style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: AppColors.navy)),
              const SizedBox(height: 12),
              Text(
                  'Status: ${sharing ? member['driverStatus'] ?? 'Attentive' : 'Offline'}'),
              Text(
                  'Location: ${sharing ? member['locationName'] ?? 'Waiting for location' : 'Sharing paused'}'),
              Text('Speed: ${sharing ? member['speedKmh'] ?? 0 : 0} km/h'),
              Text('Last update: ${_timeAgo(member['recordedAt'])}'),
              if (member['tripTitle'] != null)
                Text('Trip: ${member['tripTitle']}'),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: () {
                    Navigator.pop(context);
                    _removeMember(member);
                  },
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.red,
                    side: const BorderSide(color: Colors.red),
                  ),
                  icon: const Icon(Icons.person_remove_outlined, size: 18),
                  label: const Text('Remove family member'),
                ),
              ),
            ]),
      )),
    );
  }

  Widget _mapMarker(String initials, Color color, String label) =>
      Column(mainAxisSize: MainAxisSize.min, children: [
        Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
                color: const Color(0xFF122137),
                borderRadius: BorderRadius.circular(12)),
            child: Text(label,
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 8,
                    fontWeight: FontWeight.w700))),
        Container(
            margin: const EdgeInsets.only(top: 3),
            width: 28,
            height: 28,
            decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 2),
                boxShadow: const [
                  BoxShadow(color: Color(0x22000000), blurRadius: 4)
                ]),
            alignment: Alignment.center,
            child: Text(initials,
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 8,
                    fontWeight: FontWeight.bold))),
      ]);

  Widget _pill(IconData icon, String text, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
            color: Colors.white.withOpacity(.95),
            borderRadius: BorderRadius.circular(18)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 8, color: color),
          const SizedBox(width: 5),
          Text(text,
              style: const TextStyle(
                  fontSize: 8,
                  fontWeight: FontWeight.w700,
                  color: AppColors.navy))
        ]),
      );

  void _showActivity(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
          child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Location activity',
                  style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: AppColors.navy)),
              const SizedBox(height: 12),
              if (_position != null)
                Text(
                    'Your coordinates: ${_position!.latitude.toStringAsFixed(5)}, ${_position!.longitude.toStringAsFixed(5)}'),
              Text('Sharing: ${_sharing ? 'On' : 'Paused'}'),
              Text(
                  '$_activeCount of ${_members.length} connected drivers are currently sharing.'),
              const SizedBox(height: 12),
              SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Share my live location'),
                  value: _sharing,
                  onChanged: (value) async {
                    setState(() => _sharing = value);
                    await ApiService.setLocationSharing(
                        userID: widget.userID, isSharing: value);
                    if (value) {
                      _permissionDenied = false;
                      await _updateLocation();
                    }
                    if (context.mounted) Navigator.pop(context);
                  }),
            ]),
      )),
    );
  }
}

BoxDecoration _cardDecoration() => BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(24),
      boxShadow: [
        BoxShadow(
            color: Colors.black.withOpacity(.035),
            blurRadius: 12,
            offset: const Offset(0, 4))
      ],
    );

String _initials(String name) {
  final parts = name
      .trim()
      .split(RegExp(r'\s+'))
      .where((part) => part.isNotEmpty)
      .toList();
  if (parts.isEmpty) return '?';
  return parts.take(2).map((part) => part[0].toUpperCase()).join();
}

String _timeAgo(dynamic value) {
  if (value == null) return 'No updates';
  try {
    final parsed = DateTime.parse(value.toString()).toLocal();
    final age = DateTime.now().difference(parsed);
    if (age.inSeconds < 60) return 'Just now';
    if (age.inMinutes < 60) return '${age.inMinutes}m ago';
    if (age.inHours < 24) return '${age.inHours}h ago';
    return '${age.inDays}d ago';
  } catch (_) {
    return 'Recently';
  }
}
