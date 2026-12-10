import 'dart:async';
import 'package:flutter/material.dart';
import 'template.dart';
import 'rest_stop_suggestions.dart';
import 'camera_feed.dart';
import 'services/api_service.dart';

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.userID,
  });

  final int userID;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  Timer? _pollTimer;
  Timer? _displayTimer;

  final Stopwatch _stopwatch = Stopwatch();

  int? _tripID;
  int _alertCount = 0;
  int _elapsedSeconds = 0;

  String _sessionState = 'idle';
  String _detectionStatus = 'NOT STARTED';
  String _eyeState = '--';

  bool _cameraOnline = false;
  bool _isPolling = false;

  @override
  void dispose() {
    _pollTimer?.cancel();
    _displayTimer?.cancel();
    super.dispose();
  }

  // START A NEW MONITORING SESSION
  Future<void> _startSession() async {
    try {
      // Check whether Python camera API is online.
      final camera = await ApiService.getCameraStatus();

      if (camera['online'] != true) {
        _showMessage('Camera is not connected.');
        return;
      }

      // Create a new trip in MySQL.
      final result = await ApiService.createTrip(
        userID: widget.userID,
      );

      final newTripID = int.tryParse(
        result['tripID'].toString(),
      );

      if (newTripID == null) {
        throw Exception('Could not retrieve trip ID.');
      }

      if (!mounted) return;

      setState(() {
        _tripID = newTripID;
        _alertCount = 0;
        _elapsedSeconds = 0;
        _sessionState = 'running';
        _detectionStatus = 'NORMAL';
        _eyeState = '--';
        _cameraOnline = true;
      });

      _stopwatch
        ..reset()
        ..start();

      _startTimers();

      _showMessage('Monitoring session started!');
    } catch (e) {
      _showMessage('Failed to start session: $e');
    }
  }

  // START LIVE DETECTION POLLING AND TIMER
  void _startTimers() {
    _pollTimer?.cancel();
    _displayTimer?.cancel();

    _pollTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _pollCamera(),
    );

    _displayTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) {
        if (!mounted) return;

        setState(() {
          _elapsedSeconds = _stopwatch.elapsed.inSeconds;
        });
      },
    );

    _pollCamera();
  }

// GET LIVE DETECTION STATUS FROM PYTHON
  Future<void> _pollCamera() async {
    if (_isPolling || _sessionState != 'running' || _tripID == null) {
      return;
    }

    _isPolling = true;

    try {
      final data = await ApiService.getCameraStatus();

      if (!mounted || _sessionState != 'running') return;

      final online = data['online'] == true;

      final eyeState = (data['eye_state'] ?? '').toString().toUpperCase();

      final pythonStatus =
          (data['status'] ?? 'NORMAL').toString().toUpperCase();

      final alertCount = int.tryParse(
            data['alert_count']?.toString() ?? '',
          ) ??
          _alertCount;

      setState(() {
        _cameraOnline = online;
        _eyeState = eyeState.isEmpty ? '--' : eyeState;
        _detectionStatus = online ? pythonStatus : 'CAMERA OFFLINE';
        _alertCount = alertCount;
      });
    } catch (e) {
      debugPrint('Camera polling error: $e');

      if (mounted) {
        setState(() {
          _cameraOnline = false;
          _detectionStatus = 'CONNECTION ERROR';
        });
      }
    } finally {
      _isPolling = false;
    }
  }

  // PAUSE MONITORING
  Future<void> _pauseSession() async {
    if (_tripID == null) return;

    try {
      await ApiService.pauseMonitoringSession(_tripID!);

      if (!mounted) return;

      _pollTimer?.cancel();
      _stopwatch.stop();

      setState(() {
        _sessionState = 'paused';
        _detectionStatus = 'PAUSED';
        _elapsedSeconds = _stopwatch.elapsed.inSeconds;
      });

      _showMessage('Monitoring session paused!');
    } catch (e) {
      _showMessage('Failed to pause session: $e');
    }
  }

  // RESUME MONITORING
  Future<void> _resumeSession() async {
    if (_tripID == null) return;

    try {
      await ApiService.resumeMonitoringSession(_tripID!);

      if (!mounted) return;

      setState(() {
        _sessionState = 'running';
      });

      _stopwatch.start();
      _startTimers();

      _showMessage('Monitoring session resumed!');
    } catch (e) {
      _showMessage('Failed to resume session: $e');
    }
  }

  // STOP AND COMPLETE MONITORING
  Future<void> _stopSession() async {
    if (_tripID == null) return;

    _pollTimer?.cancel();
    _displayTimer?.cancel();
    _stopwatch.stop();

    try {
      await ApiService.finishTrip(
        tripID: _tripID!,
      );

      if (!mounted) return;

      setState(() {
        _sessionState = 'completed';
        _detectionStatus = 'SESSION COMPLETED';
        _elapsedSeconds = _stopwatch.elapsed.inSeconds;
        _tripID = null;
      });

      _showMessage('Monitoring session completed!');
    } catch (e) {
      _showMessage('Failed to stop session: $e');

      // Keep the session available so the user can retry.
      if (mounted) {
        setState(() {
          _sessionState = 'paused';
        });
      }
    }
  }

  // FORMAT TIMER
  String _formatDuration(int seconds) {
    final hours = (seconds ~/ 3600).toString().padLeft(2, '0');
    final minutes = ((seconds % 3600) ~/ 60).toString().padLeft(2, '0');
    final secs = (seconds % 60).toString().padLeft(2, '0');

    return '$hours:$minutes:$secs';
  }

  // DETECTION STATUS COLOUR
  Color _getStatusColor() {
    if (_detectionStatus.contains('MICROSLEEP')) {
      return Colors.red;
    }

    if (_detectionStatus.contains('DROWSINESS') ||
        _detectionStatus.contains('PROLONGED CLOSURE')) {
      return Colors.orange;
    }

    if (_detectionStatus == 'NORMAL') {
      return const Color(0xFF159E7B);
    }

    return AppColors.grey;
  }

  void _showMessage(String message) {
    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(18, 20, 18, 25),
      child: Column(
        children: [
          _buildDetectionCard(),
          const SizedBox(height: 18),
          _buildSessionCard(),
          const SizedBox(height: 18),
          const RestStopSuggestions(),
          const SizedBox(height: 18),
        ],
      ),
    );
  }

  // LIVE DETECTION CARD - EXISTING CAMERA FEED
  Widget _buildDetectionCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(25),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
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
              const Icon(
                Icons.visibility_outlined,
                color: AppColors.blue,
                size: 20,
              ),
              const SizedBox(width: 9),
              const Expanded(
                child: Text(
                  'Live Detection Feed',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: AppColors.navy,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          ClipRRect(
            borderRadius: BorderRadius.circular(18),
            child: const CameraFeed(),
          ),
          const SizedBox(height: 18),
          const Divider(height: 1, color: Color(0xFFEDF0F4)),
          const SizedBox(height: 14),
          const Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.auto_awesome,
                color: Color(0xFF159E7B),
                size: 17,
              ),
              SizedBox(width: 7),
              Flexible(
                child: Text(
                  'Drive safe. Stay focused on the road!',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    color: Color(0xFF438D78),
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // MONITORING SESSION CARD
  Widget _buildSessionCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(25),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        children: [
          // HEADER
          const Align(
            alignment: Alignment.centerLeft,
            child: Text(
              'MONITORING SESSION',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: Color(0xFF9299A8),
              ),
            ),
          ),

          const SizedBox(height: 17),

          // TIMER
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 15),
            decoration: BoxDecoration(
              color: const Color(0xFFF6F8FA),
              borderRadius: BorderRadius.circular(18),
            ),
            child: Text(
              _formatDuration(_elapsedSeconds),
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 30,
                fontWeight: FontWeight.bold,
                fontFamily: 'monospace',
                color: AppColors.navy,
              ),
            ),
          ),

          const SizedBox(height: 17),

          // SESSION STATUS
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.circle,
                size: 11,
                color: _sessionState == 'running'
                    ? const Color(0xFF159E7B)
                    : _sessionState == 'paused'
                        ? Colors.orange
                        : const Color(0xFFD1D8E0),
              ),
              const SizedBox(width: 8),
              Text(
                _sessionState == 'running'
                    ? 'Monitoring Active'
                    : _sessionState == 'paused'
                        ? 'Session Paused'
                        : _sessionState == 'completed'
                            ? 'Session Completed'
                            : 'Ready for Trip',
                style: const TextStyle(
                  fontSize: 13,
                  color: AppColors.grey,
                ),
              ),
            ],
          ),

          const SizedBox(height: 17),
          const Divider(height: 1, color: Color(0xFFEDF0F4)),
          const SizedBox(height: 15),

          // LIVE DETECTION STATUS
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Detection Status:',
                  style: TextStyle(
                    fontSize: 13,
                    color: AppColors.grey,
                  ),
                ),
              ),
              Flexible(
                child: Text(
                  _detectionStatus,
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: _getStatusColor(),
                  ),
                ),
              ),
            ],
          ),

          const SizedBox(height: 13),

          // CAMERA CONNECTION
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Camera:',
                  style: TextStyle(
                    fontSize: 13,
                    color: AppColors.grey,
                  ),
                ),
              ),
              Text(
                _cameraOnline ? 'Connected' : 'Not connected',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color:
                      _cameraOnline ? const Color(0xFF159E7B) : AppColors.grey,
                ),
              ),
            ],
          ),

          const SizedBox(height: 13),

          // ALERT COUNT
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Alerts Detected:',
                  style: TextStyle(
                    fontSize: 13,
                    color: AppColors.grey,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 13,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFF0F3F8),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  '$_alertCount',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: AppColors.grey,
                  ),
                ),
              ),
            ],
          ),

          const SizedBox(height: 20),

          // SESSION BUTTONS
          if (_sessionState == 'idle' || _sessionState == 'completed')
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: _startSession,
                icon: const Icon(Icons.play_arrow),
                label: const Text('Start Session'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.blue,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 13),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),

          if (_sessionState == 'running')
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _pauseSession,
                    icon: const Icon(Icons.pause),
                    label: const Text('Pause'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.blue,
                      padding: const EdgeInsets.symmetric(vertical: 13),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: _stopSession,
                    icon: const Icon(Icons.stop),
                    label: const Text('Stop'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.red,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 13),
                    ),
                  ),
                ),
              ],
            ),

          if (_sessionState == 'paused')
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: _resumeSession,
                    icon: const Icon(Icons.play_arrow),
                    label: const Text('Resume'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.blue,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 13),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: _stopSession,
                    icon: const Icon(Icons.stop),
                    label: const Text('Stop'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.red,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 13),
                    ),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
