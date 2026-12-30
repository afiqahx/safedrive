import 'package:flutter_local_notifications/flutter_local_notifications.dart';

class NotificationService {
  static final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();

  static Future<void> initialize() async {
    const AndroidInitializationSettings androidSettings =
        AndroidInitializationSettings('@mipmap/ic_launcher');

    const InitializationSettings settings = InitializationSettings(
      android: androidSettings,
    );

    await _notifications.initialize(settings);

    await _notifications
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.requestNotificationsPermission();
  }

  static Future<void> showMicrosleepAlert() async {
    const AndroidNotificationDetails androidDetails =
        AndroidNotificationDetails(
      'blink_driver_alerts',
      'Driver Safety Alerts',
      channelDescription: 'Notifications for driver safety alerts',
      importance: Importance.max,
      priority: Priority.high,
      playSound: true,
      enableVibration: true,
    );

    const NotificationDetails details = NotificationDetails(
      android: androidDetails,
    );

    await _notifications.show(
      1,
      'BLINK - Driver Alert',
      'MICROSLEEP DETECTED! Please stop at a safe location and take a rest.',
      details,
    );
  }

  static Future<void> showDrowsinessAlert() async {
    const AndroidNotificationDetails androidDetails =
        AndroidNotificationDetails(
      'blink_driver_alerts',
      'Driver Safety Alerts',
      channelDescription: 'Notifications for driver safety alerts',
      importance: Importance.high,
      priority: Priority.high,
      playSound: true,
      enableVibration: true,
    );

    const NotificationDetails details = NotificationDetails(
      android: androidDetails,
    );

    await _notifications.show(
      2,
      'BLINK - Drowsiness Warning',
      'Signs of drowsiness detected. Please stay alert and consider taking a rest.',
      details,
    );
  }
}
