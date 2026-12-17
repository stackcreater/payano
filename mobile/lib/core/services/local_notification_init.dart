import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'dart:io' as io;
import 'package:payano_mobile/core/services/notification_service.dart';

/// Initialize Flutter Local Notifications plugin
Future<void> initLocalNotifications(
    FlutterLocalNotificationsPlugin localNotificationsPlugin) async {
  final androidSettings = AndroidInitializationSettings(
    '@mipmap/ic_launcher',
  );
  final iOSSettings = DarwinInitializationSettings(
    onDidReceiveLocalNotification: (int id, String? title, String? body,
        String? payload) async {
      // Handle did receive local notification on iOS
      return false;
    },
  );
  final linuxSettings = LinuxInitializationSettings(
    defaultDelegateCallbackHeader: 'header',
    defaultDelegateCallbackBody: 'body',
  );

  await localNotificationsPlugin.initialize(
    androidSettings,
    iOSSettings: iOSSettings,
    linuxSettings: linuxSettings,
    onDidReceiveNotificationResponse: (NotificationResponse response) async {
      // Handle notification click
      final payload = response.payload;
      if (payload != null) {
        final data = json.decode(payload);
        // Could trigger navigation or other actions
        debugPrint('[LocalNotification] Payload: $data');
      }
    },
  );
}

/// Initialize Firebase Messaging for app startup
Future<void> firebaseMessagingSetup() async {
  // Set background notification handling
  FirebaseMessaging.onBackgroundMessage(_firebaseBackgroundHandler);

  // Handle messages when app is in foreground
  FirebaseMessaging.onMessage.listen((RemoteMessage message) async {
    debugPrint('[FCM] Foreground message: ${message.notification?.title}');

    // Show local notification when app is in foreground
    await _showForegroundLocalNotification(message);
  });

  // Handle tap on notification when app is in background/terminated
  RemoteMessage? initialMessage =
      await FirebaseMessaging.instance.getInitialMessage();

  if (initialMessage != null) {
    debugPrint('[FCM] App opened from terminated state: ${initialMessage.notification?.title}');
  }
}

/// Background message handler for FCM
@pragma('vm:entry-point')
Future<void> _firebaseBackgroundHandler(RemoteMessage message) async {
  debugPrint('[FCM] Background message: ${message.notification?.title}');
  debugPrint('[FCM] Data payload: ${message.data}');

  // Show local notification even in background
  await _showForegroundLocalNotification(message);
}

/// Show local notification when app is in foreground
Future<void> _showForegroundLocalNotification(RemoteMessage message) async {
  final flutterLocalNotificationsPlugin =
      FlutterLocalNotificationsPlugin();

  const androidPlatformChannelSpecifics = AndroidNotificationDetails(
    'payano_notifications',
    'Payano Notifications',
    importance: Importance.high,
    priority: Priority.high,
    enableLights: true,
    enableVibration: true,
    playSound: true,
    sound: AndroidNotification.sound,
    color: Color(0xFF66BB6A),
    icon: '@mipmap/ic_launcher',
  );

  const iOSPlatformChannelSpecifics = DarwinNotificationDetails(
    presentSound: true,
  );

  const platformChannelSpecifics = NotificationDetails(
    android: androidPlatformChannelSpecifics,
    iOS: iOSPlatformChannelSpecifics,
  );

  await flutterLocalNotificationsPlugin.show(
    0,
    message.notification?.title,
    message.notification?.body,
    platformChannelSpecifics,
    payload: json.encode(message.data),
  );
}