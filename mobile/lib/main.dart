import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'firebase_options.dart';
import 'package:firebase_core/firebase_core.dart';
import 'core/config/app_config.dart';
import 'core/services/local_notification_init.dart';
import 'app.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'dart:convert';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  try {
    // Load Environment Configuration (.env)
    await AppConfig.init();
  } catch (e) {
    debugPrint('AppConfig init error: $e');
  }

  // Initialize Firebase
  final firebaseInitialized = await _initializeFirebase();

  if (firebaseInitialized) {
    // Initialize local notifications (Android/iOS only)
    if (!kIsWeb) {
      await initLocalNotifications(FlutterLocalNotificationsPlugin());
    }

    // Setup Firebase Messaging
    await firebaseMessagingSetup();

    // Initialize Notification Service - will be updated after auth state is ready
    // The notification service will be lazily initialized when user logs in
    debugPrint('[Main] Firebase and FCM setup complete');
  }

  runApp(
    const ProviderScope(
      child: PayanoApp(),
    ),
  );
}

/// Initialize Firebase App with timeout protection
Future<bool> _initializeFirebase() async {
  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    ).timeout(const Duration(seconds: 12));
    return true;
  } catch (e) {
    debugPrint('Firebase initialization error/timeout: $e');
    return false;
  }
}

/// Set up Firebase Messaging handlers
Future<void> firebaseMessagingSetup() async {
  // Set background message handler
  FirebaseMessaging.onBackgroundMessage(_firebaseBackgroundHandler);

  // Handle messages when app is in foreground
  FirebaseMessaging.onMessage.listen((RemoteMessage message) async {
    debugPrint('[FCM] Foreground message: ${message.notification?.title}');
    await _showForegroundLocalNotification(message);
  });

  // Handle tap on notification when app is in background/terminated
  RemoteMessage? initialMessage =
      await FirebaseMessaging.instance.getInitialMessage();

  if (initialMessage != null) {
    debugPrint('[FCM] App opened from terminated state: ${initialMessage.notification?.title}');
    // TODO: Handle navigation based on initial message
  }
}

/// Background message handler for FCM
@pragma('vm:entry-point')
Future<void> _firebaseBackgroundHandler(RemoteMessage message) async {
  try {
    await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  } catch (_) {}
  debugPrint('[FCM] Background message: ${message.notification?.title}');
  await _showForegroundLocalNotification(message);
}

/// Show local notification when app is in foreground
Future<void> _showForegroundLocalNotification(RemoteMessage message) async {
  if (kIsWeb) return;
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