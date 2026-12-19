import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../config/app_config.dart';

/// Local notification plugin instance
final FlutterLocalNotificationsPlugin _localNotificationsPlugin =
    FlutterLocalNotificationsPlugin();

/// Constants for notification types
class NotificationType {
  static const String profileCreated = 'profile_created';
  static const String adminAccepted = 'admin_accepted';
  static const String unauthorized = 'unauthorized';
  static const String driverAssigned = 'driver_assigned';
  static const String driverAccepted = 'driver_accepted';
  static const String riderArrived = 'rider_arrived';
  static const String searchRelated = 'search_related';
}

/// Notification payload keys
class NotificationKeys {
  static const String userId = 'userId';
  static const String rideId = 'rideId';
  static const String driverId = 'driverId';
  static const String action = 'action';
  static const String type = 'type';
  static const String titleKey = 'title';
  static const String bodyKey = 'body';
}

/// Deep link routes
class NotificationRoutes {
  static const String profileCreated = '/profile';
  static const String rideDetails = '/ride-details';
  static const String driverProfile = '/driver-profile';
}

/// Main Notification Service class
class NotificationService {
  static final NotificationService _instance = NotificationService._internal();
  factory NotificationService() => _instance;
  NotificationService._internal();

  // Token management
  String? _fcmToken;
  String? _userId;
  String? _userRole;
  bool _isInitialized = false;
  bool _isPermissionRequested = false;

  // Stream controllers
  final _tokenSubject = StreamController<String>.broadcast();
  final _messageSubject = StreamController<RemoteMessage>.broadcast();

  // Streams
  Stream<String> get tokenStream => _tokenSubject.stream;
  Stream<RemoteMessage> get messageStream => _messageSubject.stream;

  /// Initialize FCM and request permissions
  Future<void> initialize({
    required String userId,
    required String userRole,
    BuildContext? context,
  }) async {
    if (_isInitialized) return;

    _userId = userId;
    _userRole = userRole;

    try {
      // Request notification permission
      await _requestNotificationPermission();

      // Get or refresh FCM token
      await _getAndSaveFcmToken();

      // Set up message handlers
      _setupMessageHandlers();

      _isInitialized = true;
      debugPrint('[FCM] NotificationService initialized successfully');

      if (context != null && !context.mounted) return;

    } catch (e) {
      debugPrint('[FCM] Error initializing NotificationService: $e');
      rethrow;
    }
  }

  /// Request notification permission (Android 13+ + Web/iOS)
  Future<void> _requestNotificationPermission() async {
    if (_isPermissionRequested) return;
    _isPermissionRequested = true;

    try {
      if (kIsWeb) {
        // Web: request permission
        await FirebaseMessaging.instance.requestPermission(
          alert: true,
          badge: true,
          sound: true,
        );
        debugPrint('[FCM] Web permission requested');
      } else {
        // Android: use default permission handling
        await FirebaseMessaging.instance.requestPermission(
          alert: true,
          badge: true,
          sound: true,
        );
        debugPrint('[FCM] Android permission requested');
      }
    } catch (e) {
      debugPrint('[FCM] Permission request error: $e');
      // Continue even if permission denied - tokens can still be generated
    }
  }

  /// Get FCM token and save to Firestore
  Future<void> _getAndSaveFcmToken() async {
    try {
      final token = await FirebaseMessaging.instance.getToken();
      _fcmToken = token;

      if (token != null && _userId != null) {
        await _saveTokenToFirestore(token, _userId!, _userRole);
        _tokenSubject.sink.add(token);
        debugPrint('[FCM] FCM token obtained and saved: ${token.substring(0, 20)}...');
      } else if (token == null) {
        debugPrint('[FCM] No FCM token available');
      }
    } catch (e) {
      debugPrint('[FCM] Error getting FCM token: $e');
    }
  }

  /// Save FCM token to Firestore (`payani`/`users` or `paakan`/`drivers`) and FastAPI backend
  Future<void> _saveTokenToFirestore(
      String token, String userId, String? role) async {
    final normRole = (role ?? 'rider').toLowerCase();
    final isDriver = normRole == 'driver' || normRole == 'paakan' || normRole == 'paagan';
    final cols = isDriver ? ['paakan'] : ['payani'];

    try {
      final fs = FirebaseFirestore.instance;
      for (final col in cols) {
        await fs.collection(col).doc(userId).set({
          'fcmToken': token,
          'updatedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
      }
    } catch (e) {
      debugPrint('[FCM] Error saving FCM token to Firestore: $e');
    }

    try {
      await AppConfig.dio.post(
        '/api/notifications/fcm-token',
        data: {
          'token': token,
          'userId': userId,
          'role': isDriver ? 'driver' : 'rider',
        },
      );
    } catch (e) {
      debugPrint('[FCM] Error syncing FCM token to FastAPI: $e');
    }
  }

  /// Public wrapper for saving FCM token to Firestore
  Future<void> saveTokenToFirestore(String token, String userId, String? role) async {
    await _saveTokenToFirestore(token, userId, role);
  }

  /// Set up all Firebase Messaging handlers
  void _setupMessageHandlers() {
    // Handle foreground messages
    FirebaseMessaging.onMessage.listen(_handleForegroundMessage);

    // Handle background messages
    FirebaseMessaging.onMessageOpenedApp.listen(_handleBackgroundMessage);

    // Handle terminated/app kill state
    FirebaseMessaging.instance.getInitialMessage().then(_handleInitialMessage);

    // Handle token refresh
    FirebaseMessaging.instance.onTokenRefresh.listen(_onTokenRefresh);
  }

  /// Handle foreground notification
  void _handleForegroundMessage(RemoteMessage message) {
    debugPrint('[FCM] Foreground message received:');
    debugPrint('[FCM]   ${message.notification?.title}');
    debugPrint('[FCM]   ${message.notification?.body}');
    debugPrint('[FCM]   Data payload: ${message.data}');

    // Show local notification when app is in foreground
    _showLocalNotification(message);

    // Emit to stream
    _messageSubject.sink.add(message);
  }

  /// Handle notification click when app is in background/terminated
  void _handleInitialMessage(RemoteMessage? message) async {
    if (message != null) {
      debugPrint('[FCM] App opened from terminated state');
      debugPrint('[FCM]   ${message.notification?.title}');
      debugPrint('[FCM]   ${message.notification?.body}');
      debugPrint('[FCM]   Data: ${message.data}');
    }
  }

  /// Handle notification click when app is in background/terminated
  void _handleBackgroundMessage(RemoteMessage message) {
    debugPrint('[FCM] Background message opened app:');
    debugPrint('[FCM]   ${message.notification?.title}');
    debugPrint('[FCM]   ${message.notification?.body}');
    debugPrint('[FCM]   Data: ${message.data}');

    // Emit to stream
    _messageSubject.sink.add(message);
  }

  /// Token refresh handler
  void _onTokenRefresh(String newToken) {
    debugPrint('[FCM] Token refreshed: $newToken');
    _fcmToken = newToken;
    _tokenSubject.sink.add(newToken);
    final uid = _userId;
    if (uid != null && uid.isNotEmpty) {
      _saveTokenToFirestore(newToken, uid, _userRole);
    }
  }

  /// Show local notification when app is in foreground
  Future<void> _showLocalNotification(RemoteMessage message) async {
    if (kIsWeb) return;
    try {
      // Get platform-specific details
      final title = message.notification?.title ?? 'Notification';
      final body = message.notification?.body ?? '';
      final sound = _determineSound(message);

      // Initialize Android platform channel
      final androidPlatformChannelSpecifics = AndroidNotificationDetails(
        'payano_notifications', // channel id
        'Payano Notifications', // channel name
        importance: Importance.high,
        priority: Priority.high,
        enableLights: true,
        enableVibration: true,
        playSound: true,
        sound: sound,
        color: Color(0xFF66BB6A),
        icon: '@mipmap/ic_launcher',
      );

      // iOS platform channel
      const iOSPlatformChannelSpecifics =
          DarwinNotificationDetails(presentSound: true);

      // Web platform channel
      final LinuxPlatformChannelSpecifics =
          LinuxNotificationDetails();

      final platformChannelSpecifics = NotificationDetails(
        android: androidPlatformChannelSpecifics,
        iOS: iOSPlatformChannelSpecifics,
        linux: LinuxPlatformChannelSpecifics,
      );

      await _localNotificationsPlugin.show(
        0, // notification ID
        title,
        body,
        platformChannelSpecifics,
        payload: json.encode(message.data),
      );
    } catch (e) {
      debugPrint('[FCM] Error showing local notification: $e');
    }
  }

  /// Determine sound based on message
  AndroidNotificationSound? _determineSound(RemoteMessage message) {
    // You can customize sound per notification type
    // Return null to use the default sound specified in AndroidNotificationDetails
    return null;
  }

  /// Parse notification data and extract relevant info
  Map<String, dynamic>? parseNotificationData(RemoteMessage message) {
    final data = message.data;
    if (data.isEmpty) return null;

    final type = data[NotificationKeys.type] ?? '';

    return {
      'type': type,
      'userId': data[NotificationKeys.userId],
      'rideId': data[NotificationKeys.rideId],
      'driverId': data[NotificationKeys.driverId],
      'action': data[NotificationKeys.action],
      'title': data[NotificationKeys.titleKey],
      'body': data[NotificationKeys.bodyKey],
    };
  }

  /// Navigate based on notification type (deep linking)
  String getNavigationRoute(String? notificationType) {
    switch (notificationType) {
      case NotificationType.profileCreated:
        return NotificationRoutes.profileCreated;
      case NotificationType.adminAccepted:
        return '/dashboard'; // User becomes authorized
      case NotificationType.unauthorized:
        return '/login'; // Show auth screen
      case NotificationType.driverAssigned:
        return NotificationRoutes.rideDetails;
      case NotificationType.driverAccepted:
        return '/ride-confirmed';
      case NotificationType.riderArrived:
        return '/tracking';
      case NotificationType.searchRelated:
        return '/search-results';
      default:
        return '/dashboard';
    }
  }

  /// Get deep link URI for navigation
  String getDeepLink(String? notificationType, {String? extraParams}) {
    final route = getNavigationRoute(notificationType);
    if (route == '/dashboard') {
      return route;
    }
    return '$route?type=${notificationType ?? 'general'}';
  }

  /// Get user-friendly title based on notification type
  String getTitleForType(String? type) {
    switch (type) {
      case NotificationType.profileCreated:
        return 'Profile Created';
      case NotificationType.adminAccepted:
        return 'Account Approved';
      case NotificationType.unauthorized:
        return 'Account Status';
      case NotificationType.driverAssigned:
        return 'Driver Assigned';
      case NotificationType.driverAccepted:
        return 'Driver Accepted';
      case NotificationType.riderArrived:
        return 'Rider Arrived';
      case NotificationType.searchRelated:
        return 'Search Update';
      default:
        return 'New Notification';
    }
  }

  /// Get user-friendly body based on notification type
  String getBodyForType(String? type, {String? additionalInfo}) {
    switch (type) {
      case NotificationType.profileCreated:
        return 'Your profile has been created successfully';
      case NotificationType.adminAccepted:
        return 'Your account has been approved. You can now take rides';
      case NotificationType.unauthorized:
        return 'Your account is not yet approved. Please wait for admin approval';
      case NotificationType.driverAssigned:
        return 'A driver has been assigned to your ride';
      case NotificationType.driverAccepted:
        return 'Your ride request has been accepted';
      case NotificationType.riderArrived:
        return additionalInfo != null
            ? 'You have reached the location $additionalInfo'
            : 'You have reached the destination';
      case NotificationType.searchRelated:
        return additionalInfo ?? 'Search related update';
      default:
        return 'You have a new notification';
    }
  }

  /// Get FCM token
  String? get fcmToken => _fcmToken;
  set fcmToken(String? token) => _fcmToken = token;

  /// Get current user ID
  String? get userId => _userId;
  set userId(String? id) => _userId = id;

  /// Get current user role
  String? get userRole => _userRole;
  set userRole(String? role) => _userRole = role;

  /// Check if service is initialized
  bool get isInitialized => _isInitialized;

  /// Dispose streams and listeners
  void dispose() {
    _tokenSubject.close();
    _messageSubject.close();
    debugPrint('[FCM] NotificationService disposed');
  }
}