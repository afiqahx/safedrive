import 'dart:async';
import 'package:flutter/material.dart';
import 'services/notification_service.dart';
import 'template.dart';
import 'rest_stop_suggestions.dart';
import 'camera_feed.dart';
import 'services/api_service.dart';
import 'package:flutter/services.dart';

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
  static const MethodChannel _cameraServiceChannel =
      MethodChannel('com.example.safedrive/camera_service');

  Future<void> _startPhoneCameraService() async {
    if (_selectedCamera != 'phone') return;

    await _cameraServiceChannel.invokeMethod('startCameraService');

    debugPrint('BLINK: Camera foreground service started');
  }

  Future<void> _stopPhoneCameraService() async {
    if (_selectedCamera != 'phone') return;

    await _cameraServiceChannel.invokeMethod('stopCameraService');

    debugPrint('BLINK: Camera foreground service stopped');
  }

  Timer? _pollTimer;
  Timer? _displayTimer;

  final Stopwatch _stopwatch = Stopwatch();

  int? _tripID;
  int _alertCount = 0;
  final List<DateTime> _microsleepAlerts = [];
  bool _showMicrosleepLog = true;
  int _elapsedSeconds = 0;

  String _sessionState = 'idle';
  String _detectionStatus = 'NOT STARTED';
  String _eyeState = '--';
  String _selectedCamera = 'raspberry_pi';
  String _lastNotifiedStatus = 'NORMAL';

  bool _cameraOnline = false;
  bool _isPolling = false;

  bool _cameraChecking = false;
  bool _isStartingSession = false;
  bool get _canStartSession {
    return _cameraOnline &&
        !_cameraChecking &&
        !_isStartingSession &&
        (_sessionState == 'idle' || _sessionState == 'completed');
  }

  int get userID => widget.userID;

  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkCameraConnection();
    });
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _displayTimer?.cancel();
    super.dispose();
  }

  Future<void> _checkCameraConnection() async {
    if (_cameraChecking || !mounted) return;

    setState(() {
      _cameraChecking = true;
      _cameraOnline = false;

      if (_sessionState != 'completed') {
        _detectionStatus = 'CHECKING CAMERA...';
      }
    });

    bool online = false;
    String errorMessage = '';

    try {
      // Retry camera connection up to 8 times.
      for (int attempt = 0; attempt < 8; attempt++) {
        if (!mounted) return;

        try {
          final data = await ApiService.getCameraStatus().timeout(
            const Duration(seconds: 5),
          );

          debugPrint('========== CAMERA CONNECTION CHECK ==========');
          debugPrint('ATTEMPT: ${attempt + 1}/8');
          debugPrint('CAMERA TYPE: $_selectedCamera');
          debugPrint('CAMERA RESPONSE: $data');
          debugPrint('ONLINE VALUE: ${data['online']}');
          debugPrint('IS CHECKING: $_cameraChecking');
          debugPrint('IS STARTING: $_isStartingSession');
          debugPrint('==============================================');

          if (!mounted) return;

          // Confirm camera connection.
          if (data['online'] == true) {
            online = true;
            break;
          }
        } catch (e) {
          errorMessage = e.toString();
          debugPrint(
            'CAMERA CHECK ATTEMPT ${attempt + 1} FAILED: $e',
          );
        }

        // Wait before retrying.
        if (attempt < 7) {
          await Future.delayed(
            const Duration(milliseconds: 500),
          );
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          _cameraOnline = online;
          _cameraChecking = false;

          if (_sessionState != 'completed') {
            _detectionStatus = online
                ? 'CAMERA READY'
                : errorMessage.isNotEmpty
                    ? 'CONNECTION ERROR'
                    : 'CAMERA NOT CONNECTED';
          }
        });

        debugPrint('========== CAMERA CHECK RESULT ==========');
        debugPrint('CAMERA ONLINE: $_cameraOnline');
        debugPrint('CAMERA CHECKING: $_cameraChecking');
        debugPrint('START BUTTON ENABLED: $_canStartSession');
        debugPrint('=========================================');
      }
    }
  }

  // START A NEW MONITORING SESSION
  Future<void> _startSession() async {
    if (!_canStartSession) {
      _showMessage('Please connect your camera first.');
      return;
    }

    setState(() {
      _isStartingSession = true;
    });

    bool cameraServiceStarted = false;

    try {
      // Verify camera connection again before creating trip.
      final camera = await ApiService.getCameraStatus();

      if (!mounted) return;

      if (camera['online'] != true) {
        setState(() {
          _cameraOnline = false;
          _detectionStatus = 'CAMERA NOT CONNECTED';
        });

        _showMessage(
          'Camera disconnected. Please reconnect your camera.',
        );
        return;
      }

      // Start Android foreground service for Phone Camera.
      await _startPhoneCameraService();
      cameraServiceStarted = _selectedCamera == 'phone';

      // Create new trip.
      final result = await ApiService.createTrip(
        userID: userID,
        cameraType: _selectedCamera == 'phone' ? 'PHONE' : 'RPI',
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
        _microsleepAlerts.clear();
        _showMicrosleepLog = true;
        _sessionState = 'running';
        _detectionStatus = 'NORMAL';
        _cameraOnline = true;
        _eyeState = '--';
      });

      _stopwatch
        ..reset()
        ..start();

      _startTimers();

      if (cameraServiceStarted) {
        try {
          await _stopPhoneCameraService();
        } catch (serviceError) {
          debugPrint('Failed to stop camera service: $serviceError');
        }
      }

      _showMessage('Monitoring session started!');
    } catch (e) {
      _showMessage('Failed to start session: $e');
    } finally {
      if (mounted) {
        setState(() {
          _isStartingSession = false;
        });
      }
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
          (data['status'] ?? 'NORMAL').toString().toUpperCase().trim();

      debugPrint('========== BLINK NOTIFICATION DEBUG ==========');
      debugPrint('CAMERA DATA: $data');
      debugPrint('PYTHON STATUS: $pythonStatus');
      debugPrint('LAST NOTIFIED: $_lastNotifiedStatus');
      debugPrint('================================================');

      // DETECT ALERT STATUS
      final bool isMicrosleep = pythonStatus.contains('MICROSLEEP');

      final bool isDrowsiness = pythonStatus.contains('DROWSINESS') ||
          pythonStatus.contains('PROLONGED CLOSURE');

      // SEND MICROSLEEP NOTIFICATION
      if (online && isMicrosleep && _lastNotifiedStatus != 'MICROSLEEP') {
        debugPrint('BLINK: MICROSLEEP NOTIFICATION TRIGGERED');

        await NotificationService.showMicrosleepAlert();
        _microsleepAlerts.insert(0, DateTime.now());
        setState(() {});

        _lastNotifiedStatus = 'MICROSLEEP';
      }

      // SEND DROWSINESS NOTIFICATION
      else if (online && isDrowsiness && _lastNotifiedStatus != 'DROWSINESS') {
        debugPrint('BLINK: DROWSINESS NOTIFICATION TRIGGERED');

        await NotificationService.showDrowsinessAlert();

        _lastNotifiedStatus = 'DROWSINESS';
      }

      // RESET WHEN DRIVER RETURNS TO NORMAL
      else if (pythonStatus == 'NORMAL') {
        _lastNotifiedStatus = 'NORMAL';
      }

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
      await _stopPhoneCameraService();

      if (!mounted) return;

      _pollTimer?.cancel();
      _stopwatch.stop();

      setState(() {
        _sessionState = 'paused';
        _detectionStatus = 'PAUSED';
        _cameraOnline = false;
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
      await _startPhoneCameraService();

      if (!mounted) return;

      setState(() {
        _sessionState = 'running';
        _detectionStatus = 'WAITING FOR PHONE CAMERA';
        _cameraOnline = false;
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
      await _stopPhoneCameraService();

      if (!mounted) return;

      setState(() {
        _sessionState = 'completed';
        _detectionStatus = 'SESSION COMPLETED';
        _cameraOnline = false;
        _elapsedSeconds = _stopwatch.elapsed.inSeconds;
        _tripID = null;
      });

      _showMessage('Monitoring session completed!');

      // Check camera connection again after completing the session.
      await _checkCameraConnection();
    } catch (e) {
      _showMessage('Failed to stop session: $e');

      if (mounted) {
        setState(() {
          _sessionState = 'paused';
          _cameraOnline = false;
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

  Widget _buildCameraSelector() {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: const Color(0xFFF0F3F8),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: const Color(0xFFD5DDE8),
        ),
      ),
      child: Row(
        children: [
          _cameraOption(
            title: 'Rpi Camera',
            icon: Icons.memory,
            value: 'raspberry_pi',
          ),
          _cameraOption(
            title: 'Phone Camera',
            icon: Icons.phone_android,
            value: 'phone',
          ),
        ],
      ),
    );
  }

  Widget _cameraOption({
    required String title,
    required IconData icon,
    required String value,
  }) {
    final isSelected = _selectedCamera == value;

    return Expanded(
      child: GestureDetector(
        onTap: () async {
          if (_sessionState == 'running' ||
              _cameraChecking ||
              _selectedCamera == value) {
            return;
          }

          // Start foreground service BEFORE opening phone camera
          if (value == 'phone') {
            try {
              await _startPhoneCameraService();
              debugPrint('BLINK: Foreground camera service started');
            } catch (e) {
              debugPrint('BLINK SERVICE ERROR: $e');

              _showMessage('Unable to start background camera service.');
              return;
            }
          } else {
            // Stop phone camera foreground service when switching to RPi
            await _stopPhoneCameraService();
          }

          if (!mounted) return;

          setState(() {
            _selectedCamera = value;
            _cameraOnline = false;
            _eyeState = '--';
            _detectionStatus = 'CHECKING CAMERA...';
          });

          _showMessage(
            value == 'phone'
                ? 'Checking Phone Camera...'
                : 'Checking Raspberry Pi Camera...',
          );

          await _checkCameraConnection();
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(
            vertical: 12,
            horizontal: 5,
          ),
          decoration: BoxDecoration(
            color: isSelected ? const Color(0xFFE0EBFF) : Colors.transparent,
            borderRadius: BorderRadius.circular(14),
            border: isSelected
                ? Border.all(
                    color: const Color(0xFF9BB9ED),
                  )
                : null,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 18,
                color: isSelected ? AppColors.blue : AppColors.navy,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  title,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                    color: isSelected ? AppColors.blue : AppColors.navy,
                  ),
                ),
              ),
            ],
          ),
        ),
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
            child: _buildCameraSelector(),
          ),
          const SizedBox(height: 18),
          CameraFeed(
            key: const ValueKey('camera_feed'),
            isMonitoring: _sessionState == 'running',
            cameraType: _selectedCamera,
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

  // FORMAT MICROSLEEP ALERT TIME
  String _formatAlertTime(DateTime time) {
    return '${time.hour.toString().padLeft(2, '0')}:'
        '${time.minute.toString().padLeft(2, '0')}';
  }

// MICROSLEEP ALERT HISTORY
  Widget _buildMicrosleepAlertLog() {
    if (_microsleepAlerts.isEmpty) {
      return const SizedBox.shrink();
    }

    return Container(
      margin: const EdgeInsets.only(top: 14),
      child: Column(
        children: [
          // SHOW / HIDE BUTTON
          InkWell(
            onTap: () {
              setState(() {
                _showMicrosleepLog = !_showMicrosleepLog;
              });
            },
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                Text(
                  _showMicrosleepLog ? 'Hide Log' : 'Show Log',
                  style: const TextStyle(
                    color: AppColors.blue,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 5),
                Icon(
                  _showMicrosleepLog
                      ? Icons.keyboard_arrow_up
                      : Icons.keyboard_arrow_down,
                  color: AppColors.blue,
                  size: 18,
                ),
              ],
            ),
          ),

          // ALERT LIST
          if (_showMicrosleepLog) ...[
            const SizedBox(height: 10),
            ..._microsleepAlerts.map((alertTime) {
              return Container(
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 9),
                padding: const EdgeInsets.all(13),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF5F5),
                  borderRadius: BorderRadius.circular(15),
                  border: Border.all(
                    color: const Color(0xFFF5DDDF),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Text(
                      _formatAlertTime(alertTime),
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: AppColors.grey,
                      ),
                    ),
                    const SizedBox(width: 10),
                    const Icon(
                      Icons.circle,
                      color: Colors.red,
                      size: 10,
                    ),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Microsleep Detected',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF202938),
                            ),
                          ),
                          SizedBox(height: 4),
                          Text(
                            'Driver eye closure detected',
                            style: TextStyle(
                              fontSize: 11,
                              color: AppColors.grey,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFCE1E3),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: const Text(
                        'Critical',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFFB42332),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }),
          ],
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
                _cameraChecking
                    ? 'Checking...'
                    : _cameraOnline
                        ? 'Connected'
                        : 'Not connected',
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
          _buildMicrosleepAlertLog(),
          const SizedBox(height: 20),

          // SESSION BUTTONS
          if (_sessionState == 'idle' || _sessionState == 'completed')
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: _canStartSession ? _startSession : null,
                icon: _cameraChecking
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.play_arrow),
                label: Text(
                  _cameraChecking
                      ? 'Checking Camera...'
                      : _isStartingSession
                          ? 'Starting...'
                          : _cameraOnline
                              ? 'Start Session'
                              : 'Camera Not Connected',
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.blue,
                  disabledBackgroundColor: const Color(0xFFD5DCE5),
                  disabledForegroundColor: Colors.white,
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
