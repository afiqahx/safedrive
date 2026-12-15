import 'package:flutter/material.dart';
import 'package:mjpeg_view/mjpeg_view.dart';
import 'services/api_service.dart';

class CameraFeed extends StatefulWidget {
  const CameraFeed({super.key});

  @override
  State<CameraFeed> createState() => _CameraFeedState();
}

class _CameraFeedState extends State<CameraFeed> with WidgetsBindingObserver {
  // Uses the camera URL configured in ApiService.
  String get cameraUrl => '${ApiService.cameraBaseUrl}/video_feed';

  int streamKey = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      reconnectCamera();
    }
  }

  void reconnectCamera() {
    if (!mounted) return;

    setState(() {
      streamKey++;
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Container(
        width: double.infinity,
        height: 200,
        color: Colors.black,
        child: MjpegView(
          key: ValueKey(streamKey),
          uri: cameraUrl,
          fit: BoxFit.cover,
          width: double.infinity,
          height: 200,
          loadingWidget: (context) {
            return const Center(
              child: CircularProgressIndicator(
                color: Colors.white,
              ),
            );
          },
          errorWidget: (context) {
            return Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(
                    Icons.videocam_off,
                    color: Colors.white,
                    size: 30,
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Camera connection failed',
                    style: TextStyle(color: Colors.white),
                  ),
                  TextButton(
                    onPressed: reconnectCamera,
                    child: const Text(
                      'Reconnect',
                      style: TextStyle(color: Colors.white),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
