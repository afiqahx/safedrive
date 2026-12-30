import 'dart:async';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:mjpeg_view/mjpeg_view.dart';

import 'services/api_service.dart';

class CameraFeed extends StatefulWidget {
  final bool isMonitoring;
  final String cameraType;

  const CameraFeed({
    super.key,
    required this.isMonitoring,
    required this.cameraType,
  });

  @override
  State<CameraFeed> createState() => _CameraFeedState();
}

class _CameraFeedState extends State<CameraFeed> with WidgetsBindingObserver {
  CameraController? _controller;

  bool _initializing = false;
  bool _sendingFrame = false;
  bool _cameraReady = false;

  int _lastFrameTime = 0;
  int _streamKey = 0;

  String? _errorMessage;

  bool get _isPhoneCamera => widget.cameraType == 'phone';

  String get cameraUrl {
    if (_isPhoneCamera) {
      return '${ApiService.cameraBaseUrl}/video_feed';
    }

    return 'http://192.168.0.162:8000/video_feed';
  }

  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addObserver(this);

    // Open phone camera immediately when selected.
    if (_isPhoneCamera) {
      _startPhoneCamera();
    }
  }

  @override
  void didUpdateWidget(covariant CameraFeed oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.cameraType != widget.cameraType) {
      _switchCamera();
      return;
    }

    if (widget.isMonitoring && !oldWidget.isMonitoring) {
      if (_isPhoneCamera) {
        _startPhoneCamera();
      }

      if (mounted) {
        setState(() {
          _streamKey++;
        });
      }
    }
  }

  // SWITCH BETWEEN PHONE AND RASPBERRY PI
  Future<void> _switchCamera() async {
    await _stopPhoneCamera();

    if (!mounted) return;

    setState(() {
      _errorMessage = null;
      _cameraReady = false;
      _streamKey++;
    });

    if (_isPhoneCamera) {
      await _startPhoneCamera();
    }
  }

  // INITIALISE PHONE FRONT CAMERA
  Future<void> _startPhoneCamera() async {
    if (_initializing || _controller != null || !_isPhoneCamera) {
      return;
    }

    _initializing = true;

    try {
      final cameras = await availableCameras();

      if (cameras.isEmpty) {
        throw Exception('No camera available.');
      }

      final frontCamera = cameras.firstWhere(
        (camera) => camera.lensDirection == CameraLensDirection.front,
      );

      final controller = CameraController(
        frontCamera,
        ResolutionPreset.low,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420,
      );

      await controller.initialize();

      if (!mounted || !_isPhoneCamera) {
        await controller.dispose();
        return;
      }

      _controller = controller;

      await controller.startImageStream(_processCameraImage);

      if (mounted) {
        setState(() {
          _cameraReady = true;
          _errorMessage = null;
        });
      }
    } catch (e) {
      debugPrint('PHONE CAMERA ERROR: $e');

      if (mounted) {
        setState(() {
          _errorMessage = 'Unable to open phone camera.';
          _cameraReady = false;
        });
      }
    } finally {
      _initializing = false;
    }
  }

  // RECEIVE AND SEND PHONE CAMERA FRAMES
  Future<void> _processCameraImage(
    CameraImage cameraImage,
  ) async {
    if (!mounted || !_isPhoneCamera || _sendingFrame) {
      return;
    }

    // Limit upload frequency to approximately 5 FPS.
    final now = DateTime.now().millisecondsSinceEpoch;

    if (now - _lastFrameTime < 200) return;

    _lastFrameTime = now;
    _sendingFrame = true;

    try {
      final jpegBytes = _convertToJpeg(cameraImage);

      if (jpegBytes != null) {
        await ApiService.sendPhoneFrame(jpegBytes);
      }
    } catch (e) {
      debugPrint('FRAME PROCESSING ERROR: $e');
    } finally {
      _sendingFrame = false;
    }
  }

  // CONVERT ANDROID YUV420 TO JPEG
  Uint8List? _convertToJpeg(CameraImage cameraImage) {
    if (cameraImage.planes.length < 3 || _controller == null) {
      return null;
    }

    final width = cameraImage.width;
    final height = cameraImage.height;

    final yPlane = cameraImage.planes[0];
    final uPlane = cameraImage.planes[1];
    final vPlane = cameraImage.planes[2];

    final image = img.Image(
      width: width,
      height: height,
    );

    final uPixelStride = uPlane.bytesPerPixel ?? 1;
    final vPixelStride = vPlane.bytesPerPixel ?? 1;

    for (int y = 0; y < height; y++) {
      for (int x = 0; x < width; x++) {
        final yIndex = y * yPlane.bytesPerRow + x;

        final uvX = x ~/ 2;
        final uvY = y ~/ 2;

        final uIndex = uvY * uPlane.bytesPerRow + uvX * uPixelStride;

        final vIndex = uvY * vPlane.bytesPerRow + uvX * vPixelStride;

        final yValue = yPlane.bytes[yIndex];
        final uValue = uPlane.bytes[uIndex] - 128;
        final vValue = vPlane.bytes[vIndex] - 128;

        final r = (yValue + 1.402 * vValue).round().clamp(0, 255);

        final g = (yValue - 0.344136 * uValue - 0.714136 * vValue)
            .round()
            .clamp(0, 255);

        final b = (yValue + 1.772 * uValue).round().clamp(0, 255);

        image.setPixelRgb(x, y, r, g, b);
      }
    }

    final orientation = _controller!.description.sensorOrientation;

    final rotatedImage = img.copyRotate(
      image,
      angle: orientation,
    );

    return Uint8List.fromList(
      img.encodeJpg(rotatedImage, quality: 65),
    );
  }

  // STOP PHONE CAMERA
  Future<void> _stopPhoneCamera() async {
    final controller = _controller;

    _controller = null;

    if (mounted) {
      setState(() {
        _cameraReady = false;
      });
    }

    if (controller != null) {
      try {
        if (controller.value.isStreamingImages) {
          await controller.stopImageStream();
        }

        await controller.dispose();
      } catch (e) {
        debugPrint('STOP CAMERA ERROR: $e');
      }
    }
  }

  // APP LIFECYCLE
  @override
  void didChangeAppLifecycleState(
    AppLifecycleState state,
  ) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      _stopPhoneCamera();
    }

    if (state == AppLifecycleState.resumed && _isPhoneCamera) {
      _streamKey++;
      _startPhoneCamera();

      if (mounted) {
        setState(() {});
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);

    final controller = _controller;
    _controller = null;

    if (controller != null) {
      if (controller.value.isStreamingImages) {
        unawaited(controller.stopImageStream());
      }

      unawaited(controller.dispose());
    }

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: Container(
        width: double.infinity,
        height: 200,
        color: Colors.black,
        child: _isPhoneCamera ? _buildPhoneCamera() : _buildRaspberryPiCamera(),
      ),
    );
  }

  Widget _buildPhoneCamera() {
    if (_errorMessage != null) {
      return Center(
        child: Text(
          _errorMessage!,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 13,
          ),
        ),
      );
    }

    if (!_cameraReady || _controller == null) {
      return const Center(
        child: CircularProgressIndicator(
          color: Colors.white,
        ),
      );
    }

    // Display the processed video from Python.
    // This includes EAR, eye state, closure and detection status.
    return MjpegView(
      key: ValueKey('phone_camera_$_streamKey'),
      uri: cameraUrl,
      fit: BoxFit.cover,
      width: double.infinity,
      height: 200,
      loadingWidget: (context) => const Center(
        child: CircularProgressIndicator(
          color: Colors.white,
        ),
      ),
      errorWidget: (context) => const Center(
        child: Text(
          'Waiting for phone camera processing...',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Colors.white,
            fontSize: 12,
          ),
        ),
      ),
    );
  }

  Widget _buildRaspberryPiCamera() {
    return MjpegView(
      key: ValueKey('rpi_camera_$_streamKey'),
      uri: cameraUrl,
      fit: BoxFit.cover,
      width: double.infinity,
      height: 200,
      loadingWidget: (context) => const Center(
        child: CircularProgressIndicator(
          color: Colors.white,
        ),
      ),
      errorWidget: (context) => const Center(
        child: Text(
          'Waiting for Raspberry Pi camera feed...',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Colors.white,
            fontSize: 12,
          ),
        ),
      ),
    );
  }
}
