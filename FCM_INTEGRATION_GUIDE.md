# Firebase Cloud Messaging (FCM) Integration Guide
# Payano - Flutter + FastAPI Integration

## 1. Exact pubspec.yaml Dependencies

```yaml
name: payano_mobile
description: "Payano - Modern Two-Wheeler Ride Booking & Bike Taxi Application"
publish_to: 'none'
version: 1.0.0+1

environment:
  sdk: '>=3.2.0 <4.0.0'

dependencies:
  flutter:
    sdk: flutter
  flutter_localizations: sdk: flutter

  # Architecture & State Management
  flutter_riverpod: ^2.5.1
  go_router: ^14.6.2

  # Firebase Services
  firebase_core: ^3.10.0
  firebase_auth: ^5.3.1
  cloud_firestore: ^5.5.0
  firebase_messaging: ^15.1.6

  # Google Sign-In
  google_sign_in: ^6.2.1

  # Maps & Location (flutter_map + Mappls REST APIs)
  flutter_map: ^7.0.2
  latlong2: ^0.9.1
  geolocator: ^13.0.2
  permission_handler: ^11.3.1
  firebase_database: ^11.1.6

  # Networking & Local Storage
  dio: ^5.4.1
  flutter_dotenv: ^5.1.0
  flutter_secure_storage: ^9.2.2
  shared_preferences: ^2.2.2
  web_socket_channel: ^3.0.1
  local_auth: ^2.3.0

  # UI Components & Styling
  google_fonts: ^6.2.1
  font_awesome_flutter: ^11.0.0
  intl: ^0.20.2
  crypto: ^3.0.3
  uuid: ^4.3.3
  file_picker: ^8.1.4
  qr_flutter: ^4.1.0
  url_launcher: ^6.3.0
  image_picker: ^1.1.2

dev_dependencies:
  flutter_test:
    sdk: flutter
  flutter_lints: ^3.0.0

flutter:
  uses-material-design: true
  assets:
    - .env
    - assets/images/
    - assets/map/
```

---

## 2. Complete Flutter Code

### 2.1 Notification Service (`lib/core/services/notification_service.dart`)

```dart
import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:payano_mobile/core/config/theme.dart';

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
  static const String profile = '/profile';
}

/// FCM Token model for sending to backend
class FcmTokenModel {
  final String token;
  final String userId;
  final String? role;

  FcmTokenModel({
    required this.token,
    required this.userId,
    this.role,
  });

  Map<String, dynamic> toMap() {
    return {
      'token': token,
      'userId': userId,
      'role': role,
      'updatedAt': DateTime.now().toIso8601String(),
    };
  }

  factory FcmTokenModel.fromMap(Map<String, dynamic> map) {
    return FcmTokenModel(
      token: map['token'] ?? '',
      userId: map['userId'] ?? '',
      role: map['role'] as String?,
    );
  }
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
        await FirebaseMessaging.instance.requestPermission(
          alert: true,
          badge: true,
          sound: true,
        );
        debugPrint('[FCM] Web permission requested');
      } else {
        await FirebaseMessaging.instance.requestPermission(
          alert: true,
          badge: true,
          sound: true,
        );
        debugPrint('[FCM] Android permission requested');
      }
    } catch (e) {
      debugPrint('[FCM] Permission request error: $e');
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
        debugPrint('[FCM] FCM token obtained and saved');
      } else if (token == null) {
        debugPrint('[FCM] No FCM token available');
      }
    } catch (e) {
      debugPrint('[FCM] Error getting FCM token: $e');
    }
  }

  /// Save FCM token to Firestore
  Future<void> _saveTokenToFirestore(String token, String userId, String? role) async {
    try {
      final fs = FirebaseFirestore.instance;
      final userDoc = await fs.collection('users').doc(userId).get();
      final driverDoc = await fs.collection('drivers').doc(userId).get();

      if (userDoc.exists) {
        await fs.collection('users').doc(userId).update({
          'fcmToken': token,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      } else if (driverDoc.exists) {
        await fs.collection('drivers').doc(userId).update({
          'fcmToken': token,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      } else {
        await fs.collection('fcm_tokens').add({
          'token': token,
          'userId': userId,
          'role': role,
          'createdAt': FieldValue.serverTimestamp(),
        });
      }
    } catch (e) {
      debugPrint('[FCM] Error saving FCM token to Firestore: $e');
    }
  }

  /// Set up all Firebase Messaging handlers
  void _setupMessageHandlers() {
    // Handle foreground messages
    FirebaseMessaging.onMessage.listen(_handleForegroundMessage);

    // Handle notification click when app is in background/terminated
    FirebaseMessaging.onMessageOpenedApp.listen(_handleBackgroundMessage);

    // Handle terminated/app kill state
    FirebaseMessaging.getInitialMessage().then(_handleInitialMessage);

    // Handle token refresh
    FirebaseMessaging.onTokenRefresh.listen(_onTokenRefresh);
  }

  /// Handle foreground notification - show local notification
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
  Future<void> _handleInitialMessage(RemoteMessage? message) async {
    if (message != null) {
      debugPrint('[FCM] App opened from terminated state');
      debugPrint('[FCM]   ${message.notification?.title}');
      debugPrint('[FCM]   ${message.notification?.body}');
    }
  }

  /// Handle notification click when app goes from background to foreground
  void _handleBackgroundMessage(RemoteMessage message) {
    debugPrint('[FCM] Background message opened app:');
    debugPrint('[FCM]   ${message.notification?.title}');
    debugPrint('[FCM]   ${message.notification?.body}');
    debugPrint('[FCM]   Data: ${message.data}');

    _messageSubject.sink.add(message);
  }

  /// Token refresh handler
  void _onTokenRefresh(String newToken) {
    debugPrint('[FCM] Token refreshed: $newToken');
    _fcmToken = newToken;
    _tokenSubject.sink.add(newToken);
    _saveTokenToFirestore(newToken, _userId!, _userRole);
  }

  /// Show local notification when app is in foreground
  Future<void> _showLocalNotification(RemoteMessage message) async {
    try {
      final title = message.notification?.title ?? 'Notification';
      final body = message.notification?.body ?? '';
      final sound = _determineSound(message);

      const androidPlatformChannelSpecifics = AndroidNotificationDetails(
        'payano_notifications',
        'Payano Notifications',
        importance: Importance.high,
        priority: Priority.high,
        enableLights: true,
        enableVibration: true,
        playSound: true,
        sound: sound,
        color: AppTheme.primary,
        icon: '@mipmap/ic_launcher',
      );

      const iOSPlatformChannelSpecifics =
          DarwinNotificationDetails(presentSound: true);

      const platformChannelSpecifics = NotificationDetails(
        android: androidPlatformChannelSpecifics,
        iOS: iOSPlatformChannelSpecifics,
      );

      await _localNotificationsPlugin.show(
        0,
        title,
        body,
        platformChannelSpecifics,
        payload: json.encode(message.data),
      );
    } catch (e) {
      debugPrint('[FCM] Error showing local notification: $e');
    }
  }

  /// Determine sound for notification
  AndroidNotificationSound? _determineSound(RemoteMessage message) {
    return AndroidNotification.sound;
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

  /// Get current user ID
  String? get userId => _userId;

  /// Get current user role
  String? get userRole => _userRole;

  /// Check if service is initialized
  bool get isInitialized => _isInitialized;

  /// Dispose streams and listeners
  void dispose() {
    _tokenSubject.close();
    _messageSubject.close();
    debugPrint('[FCM] NotificationService disposed');
  }
}
```

### 2.2 FCM Token Service (`lib/core/services/fcm_token_service.dart`)

```dart
import 'dart:convert';
import 'dart:async';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:dio/dio.dart';
import 'package:payano_mobile/core/services/notification_service.dart';
import 'package:payano_mobile/core/config/app_config.dart';

/// Service for handling FCM token registration with the FastAPI backend
class FcmTokenService {
  static final FcmTokenService _instance = FcmTokenService._internal();
  factory FcmTokenService() => _instance;
  FcmTokenService._internal();

  final _secureStorage = const FlutterSecureStorage();
  final _notificationService = NotificationService();

  // Store token locally
  Future<void> saveTokenLocally(String token) async {
    try {
      await _secureStorage.write(key: 'fcm_token', value: token);
      debugPrint('[FCM] Token saved securely');
    } catch (e) {
      debugPrint('[FCM] Error saving token locally: $e');
    }
  }

  /// Get FCM token from secure storage or Firebase Messaging
  Future<String?> getStoredToken() async {
    try {
      final token = await _secureStorage.read(key: 'fcm_token');
      if (token != null) return token;
      final fcmToken = await FirebaseMessaging.instance.getToken();
      if (fcmToken != null) {
        await saveTokenLocally(fcmToken);
        return fcmToken;
      }
      return null;
    } catch (e) {
      debugPrint('[FCM] Error getting stored token: $e');
      return null;
    }
  }

  /// Send FCM token to FastAPI backend
  Future<bool> sendTokenToBackend({
    required String token,
    required String userId,
    required String role,
  }) async {
    try {
      final dio = AppConfig.dio;
      final response = await dio.post(
        '/api/fcm-token',
        data: {
          'token': token,
          'userId': userId,
          'role': role,
        },
      );
      debugPrint('[FCM] Token sent to backend: ${response.status}');
      return response.status == 200 || response.status == 201;
    } catch (e) {
      debugPrint('[FCM] Error sending token to backend: $e');
      return false;
    }
  }

  /// Register FCM token - complete flow
  Future<void> registerFcmToken({
    required String userId,
    required String role,
    required BuildContext? context,
  }) async {
    final fcmToken = await FirebaseMessaging.instance.getToken();

    if (fcmToken == null) {
      debugPrint('[FCM] No FCM token available for registration');
      return;
    }

    _notificationService._fcmToken = fcmToken;
    _notificationService._userId = userId;
    _notificationService._userRole = role;

    await _notificationService._saveTokenToFirestore(fcmToken, userId, role);
    await saveTokenLocally(fcmToken);

    final sent = await sendTokenToBackend(
      token: fcmToken,
      userId: userId,
      role: role,
    );

    if (sent && context != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('FCM token registered successfully'),
          backgroundColor: Colors.green,
        ),
      );
    }

    debugPrint('[FCM] FCM token registration complete for user: $userId');
  }

  /// Update FCM token when it refreshes
  Future<void> onTokenRefresh({
    required String userId,
    required String role,
    required BuildContext? context,
  }) async {
    final newToken = await FirebaseMessaging.instance.getToken();

    if (newToken != null) {
      await _notificationService._saveTokenToFirestore(newToken, userId, role);
      await saveTokenLocally(newToken);
      final sent = await sendTokenToBackend(
        token: newToken,
        userId: userId,
        role: role,
      );
      if (sent && context != null && context.mounted) {
        debugPrint('[FCM] Token refreshed and sent to backend');
      }
    }
  }

  /// Remove FCM token (e.g., on logout)
  Future<void> removeToken(String userId) async {
    try {
      final fs = FirebaseFirestore.instance;
      await fs.collection('fcm_tokens').where('userId', isEqualTo: userId).get().then(
            (querySnapshot) {
          for (var doc in querySnapshot.docs) {
            doc.reference.delete();
          }
        },
      );
      await fs.collection('users').doc(userId).update({
        'fcmToken': FieldValue.delete(),
      });
      await fs.collection('drivers').doc(userId).update({
        'fcmToken': FieldValue.delete(),
      });
      await _secureStorage.delete(key: 'fcm_token');
      debugPrint('[FCM] FCM token removed for user: $userId');
    } catch (e) {
      debugPrint('[FCM] Error removing FCM token: $e');
    }
  }
}
```

### 2.3 Main Dart Setup (`lib/main.dart`)

```dart
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:firebase_core/firebase_core.dart';
import 'firebase_options.dart';
import 'core/config/app_config.dart';
import 'core/services/notification_service.dart';
import 'core/services/local_notification_init.dart';
import 'app.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  try {
    await AppConfig.init();
  } catch (e) {
    debugPrint('AppConfig init error: $e');
  }

  final firebaseInitialized = await _initializeFirebase();

  if (firebaseInitialized) {
    await initLocalNotifications(FlutterLocalNotificationsPlugin());
    await firebaseMessagingSetup();
    debugPrint('[Main] Firebase and FCM setup complete');
  }

  runApp(
    const ProviderScope(
      child: PayanoApp(),
    ),
  );
}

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

Future<void> firebaseMessagingSetup() async {
  FirebaseMessaging.onBackgroundMessage(_firebaseBackgroundHandler);
  FirebaseMessaging.onMessage.listen((RemoteMessage message) async {
    debugPrint('[FCM] Foreground message: ${message.notification?.title}');
    await _showForegroundLocalNotification(message);
  });

  RemoteMessage? initialMessage =
      await FirebaseMessaging.instance.getInitialMessage();
  if (initialMessage != null) {
    debugPrint('[FCM] App opened from terminated state: ${initialMessage.notification?.title}');
  }
}

@pragma('vm:entry-point')
Future<void> _firebaseBackgroundHandler(RemoteMessage message) async {
  debugPrint('[FCM] Background message: ${message.notification?.title}');
  await _showForegroundLocalNotification(message);
}

Future<void> _showForegroundLocalNotification(RemoteMessage message) async {
  final flutterLocalNotificationsPlugin = FlutterLocalNotificationsPlugin();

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

  const iOSPlatformChannelSpecifics = DarwinNotificationDetails(presentSound: true);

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
```

### 2.4 Authentication Wrapper for Notification Initialization

Add this to your auth flow to initialize notifications when user logs in:

```dart
// In your auth service or login screen
import 'package:payano_mobile/core/services/notification_service.dart';
import 'package:payano_mobile/core/services/fcm_token_service.dart';

Future<void> _initializeNotifications(String userId, String role) async {
  await NotificationService().initialize(
    userId: userId,
    userRole: role,
    context: context, // BuildContext from current screen
  );
  
  await FcmTokenService().registerFcmToken(
    userId: userId,
    role: role,
    context: context,
  );
}
```

---

## 3. Complete FastAPI Code

### 3.1 Firebase Admin Setup (`backend/notification_router.py`)

The Firebase Admin SDK is initialized with the service account key from environment variables. The setup attempts to find the key in multiple locations:

1. `FCM_SERVICE_ACCOUNT_PATH` environment variable
2. Relative to the backend file
3. Default credentials (for Cloud Run/Cloud Functions)

```python
# Firebase Admin SDK Initialization
FCM_SERVICE_ACCOUNT_PATH = os.getenv(
    'FCM_SERVICE_ACCOUNT_PATH',
    os.path.join(os.path.dirname(__file__), '..', '..', '..', 'payano-49f04-firebase-adminsdk-fbsvc-c3c780bc8f.json')
)

_firebase_initialized = False

def init_firebase_admin():
    global _firebase_initialized
    if _firebase_initialized:
        return
    try:
        if os.path.exists(FCM_SERVICE_ACCOUNT_PATH):
            cred = credentials.Certificate(FCM_SERVICE_ACCOUNT_PATH)
            firebase_admin.initialize_app(cred)
            logger.info(f"Firebase Admin initialized with service account: {FCM_SERVICE_ACCOUNT_PATH}")
        else:
            possible_paths = [...]
            found_path = None
            for path in possible_paths:
                if os.path.exists(path):
                    found_path = path
                    break
            if found_path:
                cred = credentials.Certificate(found_path)
                firebase_admin.initialize_app(cred)
                logger.info(f"Firebase Admin initialized with service account: {found_path}")
            else:
                firebase_admin.initialize_app()
                logger.warning("Firebase Admin initialized with default credentials")
        _firebase_initialized = True
    except Exception as e:
        logger.error(f"Failed to initialize Firebase Admin: {e}")
        _firebase_initialized = False

init_firebase_admin()
_db = firestore.client() if _firebase_initialized else None
```

### 3.2 FCM Token Endpoints

Register FCM token via POST `/api/fcm-token`:

```json
POST /api/fcm-token
Content-Type: application/json

{
  "token": "FCM_REGISTRATION_TOKEN",
  "user_id": "USER_ID",
  "role": "rider"
}
```

### 3.3 Type-Specific Notification Functions

```python
# Send 'Profile Created' notification
await send_profile_created_notification(user_id="user_123", role="rider")

# Send 'Admin Accepted' notification  
await send_admin_accepted_notification(user_id="user_123", role="rider")

# Send 'Driver Assigned' notification
await send_driver_assigned_notification(
    user_id="user_123", 
    driver_name="John Doe", 
    ride_id="ride_456", 
    role="rider"
)
```

### 3.4 FastAPI Routes (`backend/notification_routes.py`)

```python
from fastapi import APIRouter, Body, Depends
from .notification_router import (
    send_profile_created_notification,
    send_admin_accepted_notification,
    send_driver_assigned_notification,
    send_rider_arrived_notification,
    send_search_related_notification,
    register_fcm_token_endpoint,
    multi_register_fcm_tokens_endpoint,
)

router = APIRouter(prefix="/api/notifications", tags=["Firebase Notifications"])

@router.post("/profile-created")
async def notify_profile_created(current_user: dict = Depends(get_current_user)):
    user_id = current_user.get('uid', '')
    role = current_user.get('role', 'rider')
    return await send_profile_created_notification(user_id=user_id, role=role)
```

### 3.5 Complete Route Definitions

| Endpoint | Description |
|----------|-------------|
| `POST /api/fcm-token` | Register/update FCM token for user |
| `POST /api/fcm-tokens/multi` | Register multiple FCM tokens |
| `POST /api/notifications/profile-created` | Send profile created notification |
| `POST /api/notifications/admin-accepted` | Send admin accepted notification |
| `POST /api/notifications/unauthorized-status` | Send unauthorized status notification |
| `POST /api/notifications/driver-assigned` | Send driver assigned notification |
| `POST /api/notifications/rider-arrived` | Send rider arrived notification |
| `POST /api/notifications/search-related` | Send search-related custom notification |
| `POST /api/notifications/send-custom` | Send custom notification |

---

## 4. How to Securely Handle Service Account Key

### 4.1 Recommended Approach: Environment Variable

1. **Download** the Service Account JSON key from Firebase Console → Project Settings → Service Accounts → "Generate new private key"

2. **Never commit** the key file to version control. Add it to `.gitignore`

3. **Store** the key file outside the backend directory, e.g., at the project root level

4. **Set** the environment variable in your deployment environment:

```bash
# For local development (.env file)
FCM_SERVICE_ACCOUNT_PATH=/path/to/your/project/payano-49f04-firebase-adminsdk-fbsvc-c3c780bc8f.json

# For production (render.com, Railway, etc.)
# Set in dashboard → Environment Variables
FCM_SERVICE_ACCOUNT_PATH=/opt/render/project/payano-49f04-firebase-adminsdk-fbsvc-c3c780bc8f.json
```

5. **File permissions** (if storing on server):
```bash
chmod 600 payano-49f04-firebase-adminsdk-fbsvc-c3c780bc8f.json
chown your_user:your_group payano-49f04-firebase-adminsdk-fbsvc-c3c780bc8f.json
```

### 4.2 Alternative: Firebase Console Key Import (Not Recommended for Production)

```python
# WARNING: This exposes the key in code
import firebase_admin
from firebase_admin import credentials

cred = credentials.Certificate({
    "type": "service_account",
    "project_id": "payano-49f04",
    "private_key_id": "...",
    "private_key": "-----BEGIN PRIVATE KEY-----\n...\nEND PRIVATE KEY-----\n",
    "client_email": "firebase-adminsdk-fbsvc@payano-49f04.iam.gserviceaccount.com",
    "client_id": "...",
    "auth_uri": "https://accounts.google.com/o/oauth2/auth",
    "token_uri": "https://oauth2.googleapis.com/token",
    "auth_provider_x509_cert_url": "https://www.googleapis.com/oauth2/v1/certs",
    "client_x509_cert_url": "https://www.googleapis.com/robot/v1/metadata/x509/...",
})
firebase_admin.initialize_app(cred)
```

### 4.3 Recommended Directory Structure

```
payano/
├── backend/
│   ├── main.py
│   ├── .env              # Contains FCM_SERVICE_ACCOUNT_PATH
│   └── ...
├── payano-49f04-firebase-adminsdk-fbsvc-c3c780bc8f.json  # Outside backend/
└── .gitignore            # Excludes the service account key
```

### 4.4 .gitignore Entry

```gitignore
# Service Account Key - never commit
payano-49f04-firebase-adminsdk-*.json
*.env
.secret/
```

### 4.5 Environment Variable Template

```env
# Backend/.env.example (commit this, but NOT the actual .env)
FCM_SERVICE_ACCOUNT_PATH=payano-49f04-firebase-adminsdk-fbsvc-c3c780bc8f.json
JWT_SECRET=b745326a95d485f1461aab21a704722e99937ee2c0b08ffa587780a699600ac4
MAPPLS_REST_API_KEY=lysefwrspgoakwmvfjbtodnlymvhkbyrsjwg
```

---

## 5. Firestore Data Structure Recommendation

### 5.1 Recommended Structure

```
├── users/                              # Riders collection
│   ├── user_uid_1/
│   │   ├── username: "john_doe"
│   │   ├── phone: "+91 98765 43210"
│   │   ├── role: "rider"
│   │   ├── verificationStatus: "verified" | "unverified"
│   │   ├── status: "authorized" | "unauthorized" | "pending"
│   │   ├── fcmToken: "token_string"  # Direct field (optional)
│   │   └── fcm_tokens/                 # Subcollection for multiple devices
│   │       ├── token_id_1: {           # Document ID = token hash
│   │       │   "token": "FCM_TOKEN",
│   │       │   "createdAt": "...",
│   │       │   "updatedAt": "..."
│   │       └── token_id_2: { ... }
│   │
│   └── user_uid_2/                     # Another rider
│
├── drivers/                            # Drivers collection
│   ├── driver_uid_1/
│   │   ├── name: "John Driver"
│   │   ├── vehicleType: "Scooter"
│   │   ├── fcmToken: "token_string"  # Direct field (optional)
│   │   └── fcm_tokens/                 # Subcollection for multiple devices
│   │       ├── token_id_1: { ... }
│   │
│   └── driver_uid_2/                   # Another driver
│
├── fcm_tokens/                         # Central FCM token collection (optional)
│   ├── token_hash_1/
│   │   ├── userId: "user_uid_1"
│   │   ├── role: "rider"
│   │   ├── createdAt: "...",
│   │   └── isActive: true
│   │
│   └── token_hash_2/
│       ├── userId: "driver_uid_1"
│       ├── role: "driver"
│       └── isActive: true
│
├── rides/                              # Ride requests
│   ├── ride_uid_1/
│   │   ├── passengerId: "user_uid_1"
│   │   ├── driverId: "driver_uid_1" (after assignment)
│   │   ├── status: "SEARCHING" | "DRIVER_ASSIGNED" | ...
│   │   ├── pickup: {lat, lng}
│   │   └── destination: {lat, lng}
│   │
│   └── ride_uid_2/                     # Another ride
│
├── driver_registrations/               # Driver verification records
│   └── ...
└── verification_logs/                  # Admin action logs
```

### 5.2 Key Design Decisions

1. **Subcollection approach** (`users/{uid}/fcm_tokens`): Best for managing multiple devices per user. Each device gets its own token document.

2. **Direct field approach** (`users/{uid}/fcmToken`): Simpler, good for single-device scenarios. Automatically cleaned up on logout.

3. **Central collection** (`fcm_tokens/`): Useful for admin operations, sending to all users, or tracking token status globally.

### 5.3 Token Lifecycle Management

```python
# On user login - save token
await save_fcm_token({
    "token": "FCM_TOKEN",
    "user_id": "user_123",
    "role": "rider"
})

# On user logout - remove token  
await remove_fcm_token("FCM_TOKEN", "user_123", "rider")

# On token refresh - update existing token
await save_fcm_token({
    "token": "NEW_FCM_TOKEN",
    "user_id": "user_123",
    "role": "rider"
})

# On account status change (unauthorized -> authorized)
# No automatic notification - backend triggers it via API call
```

### 5.4 Firestore Security Rules (Recommended)

```javascript
service cloud.firestore {
  match /databases/{database}/documents {
    
    // Users can read/write their own FCM tokens
    match /users/{uid}/fcmTokens/{tokenId} {
      allow read, write: if request.auth != null && request.auth.uid == uid;
    }
    
    // Users can read/write their own profile
    match /users/{uid} {
      allow read, update: if request.auth != null && request.auth.uid == uid;
      allow create: if request.auth != null;
    }
    
    // Drivers have separate collection
    match /drivers/{uid}/fcmTokens/{tokenId} {
      allow read, write: if request.auth != null && request.auth.uid == uid;
    }
    
    // Riders collection
    match /users/{uid} {
      allow read, update: if request.auth != null && request.auth.uid == uid;
      allow create: if request.auth != null;
    }
  }
}
```

---

## 6. Step-by-Step Testing Guide

### 6.1 Android Testing

#### Step 1: Add google-services.json
1. Download `google-services.json` from Firebase Console
2. Place it at `mobile/android/google-services.json`
3. Ensure `google-services.json` contains the correct Firebase project ID

#### Step 2: Enable FCM in Firebase Console
1. Go to Firebase Console → Project Settings → Cloud Messaging
2. Enable "FCM API" if prompted
3. Add your debug signing certificate SHA-1 fingerprint

#### Step 3: Add FCM Permission to AndroidManifest
The `firebase_messaging` package automatically adds the required permissions, but ensure:

```xml
<!-- Automatically added by firebase_messaging, but verify -->
<uses-permission android:name="android.permission.RECEIVE_BOOT_COMPLETED"/>
<uses-permission android:name="android.permission.VIBRATE"/>
<uses-permission android:name="android.permission.ForegroundService"/>
```

#### Step 4: Build and Run
```bash
cd mobile
flutter pub get
flutter run -d android
```

#### Step 5: Test Permission Request
1. Run the app on Android 13+ device/emulator
2. When the app starts, it should request notification permission
3. Accept the permission
4. Check console output for: `[FCM] FCM token obtained and saved`

#### Step 6: Verify Token Registration
1. Check Firestore under `users/{userId}/fcmToken` or `drivers/{userId}/fcmToken`
2. Or check `fcm_tokens` collection
3. Token should be present and up-to-date

#### Step 7: Test Foreground Notification
1. Ensure app is in foreground (running)
2. Send notification from FastAPI:
   ```bash
   curl -X POST http://localhost:8000/api/notifications/profile-created
   ```
3. Local notification should appear on screen

#### Step 8: Test Background/Killed State
1. Terminate the app (swipe away)
2. Send notification from FastAPI
3. Check notification log: `[FCM] App opened from terminated state`
4. Notification click should open the app

#### Step 9: Test Token Refresh
1. Run app, get initial token
2. Go to Firebase Console → Cloud Messaging → "Send test message"
3. Or manually refresh: `FirebaseMessaging.instance.getToken()`
4. New token should be saved to Firestore automatically

### 6.2 Web Testing

#### Step 1: Web FCM Configuration
1. Go to Firebase Console → Project Settings → Web app
2. Register a web app if not already done
3. The `firebase_messaging` package handles Service Worker registration automatically

#### Step 2: Enable HTTPS
FCM on Web requires HTTPS. For local development, use `localhost` which is allowed.

#### Step 3: Test Web Permission
1. Run the app on web: `flutter run -d chrome`
2. The app should request notification permission on first run
3. Accept the permission
4. Check console for FCM token

#### Step 4: Test Web Notification
1. Ensure permission is granted
2. Send notification from FastAPI
3. Local notification should appear in the browser

#### Step 5: Test Notification Click
1. Click on the notification
2. The app should navigate to the appropriate screen based on deep link
3. Check `parseNotificationData` for payload data

### 6.3 FastAPI Backend Testing

#### Step 1: Start the Backend
```bash
cd backend
python -m uvicorn main:app --reload --port 8000
```

#### Step 2: Test FCM Token Registration
```bash
curl -X POST http://localhost:8000/api/fcm-token \
  -H "Content-Type: application/json" \
  -d '{"token":"FCM_TOKEN_HERE","user_id":"user_123","role":"rider"}'
```

Response:
```json
{"status": "success", "message": "FCM token registered successfully"}
```

#### Step 3: Test Type-Specific Notifications
```bash
# Test profile created
curl -X POST http://localhost:8000/api/notifications/profile-created

# Test admin accepted  
curl -X POST http://localhost:8000/api/notifications/admin-accepted

# Test driver assigned
curl -X POST http://localhost:8000/api/notifications/driver-assigned \
  -H "Content-Type: application/json" \
  -d '{"ride_id":"ride_456","driver_name":"John Doe"}'

# Test rider arrived
curl -X POST http://localhost:8000/api/notifications/rider-arrived \
  -H "Content-Type: application/json" \
  -d '{"location":"123 Main St"}'

# Test search related
curl -X POST http://localhost:8000/api/notifications/search-related \
  -H "Content-Type: application/json" \
  -d '{"title":"Search Update","body":"New rides available nearby"}'
```

#### Step 4: Test Invalid Token Handling
1. Send a notification to an invalid/expired token
2. Check that the backend handles `FirebaseMessagingException`
3. The token should be marked for removal (`should_remove: True`)
4. Manually remove the token or it will be cleaned up on next app launch

#### Step 5: Test Multi-Device Token Registration
```bash
# Register multiple tokens for same user
curl -X POST http://localhost:8000/api/fcm-tokens/multi \
  -H "Content-Type: application/json" \
  -d '{"tokens":["token1","token2","token3"],"user_id":"user_123","role":"rider"}'
```

#### Step 6: Test Admin Status Change Trigger
Simulate the status change flow:

```python
# When admin accepts user documents:
1. Update Firestore: users/{uid}/status = "authorized"
2. Trigger notification: await send_admin_accepted_notification(uid)
3. User receives: "Your account has been approved. You can now take rides"
```

### 6.4 End-to-End Testing Workflow

#### Workflow 1: New User Profile Creation
1. User signs up → Profile created in Firestore
2. Backend triggers: `send_profile_created_notification(user_id)`
3. Flutter receives FCM token, sends to backend
4. User receives: "Your profile has been created successfully"
5. Local notification shown if app is in foreground
6. Notification click navigates to profile screen

#### Workflow 2: Admin Approves User
1. Admin reviews documents in Firebase Console
2. Admin updates user status: `users/{uid}/status = "authorized"`
3. Backend triggers: `send_admin_accepted_notification(user_id)`
4. Flutter app receives notification
5. User receives: "Your account has been approved. You can now take rides"
6. User can now accept ride requests

#### Workflow 3: Driver Assignment
1. Rider requests ride → Ride created in `rides` collection
2. Backend broadcasts to drivers via WebSocket
3. Driver accepts ride → Ride status updated to `DRIVER_ASSIGNED`
4. Backend triggers: `send_driver_assigned_notification(rider_id, driver_name, ride_id)`
5. Rider receives: "Driver John has been assigned to your ride"
6. Rider can track driver arrival

#### Workflow 4: Rider Arrived at Destination
1. Driver marks rider as arrived
2. Backend triggers: `send_rider_arrived_notification(rider_id, location)`
3. Rider receives: "You have reached the location 123 Main St"
4. Trip completes, payment processed

---

## 7. Common Errors and Solutions

### 7.1 Flutter Errors

| Error | Cause | Solution |
|-------|-------|----------|
| `ERROR: DefaultFirebaseOptions not found` | Missing `firebase_options.dart` or wrong platform | Run `flutterfire configure` or regenerate `firebase_options.dart` from Firebase Console |
| `MissingPluginException` (Firebase Messaging) | AndroidX not enabled or outdated dependencies | Ensure `minSdkVersion >= 21` in `android/app/build.gradle`, run `flutter pub get` |
| `Permission denied` on notification request | Android 13+ permission handling | Ensure `targetSdkVersion >= 33` in `android/app/build.gradle`, add `ACCESS_FINE_LOCATION` if needed |
| `Failed to resolve: firebase_messaging` | Missing dependency in pubspec.yaml | Add `firebase_messaging: ^15.1.6` to pubspec.yaml, run `flutter pub get` |
| Local notification not showing | Foreground message handler not called | Ensure `_showLocalNotification` is called in `_handleForegroundMessage` |
| Notification click doesn't navigate | Deep link not handled in router | Use `go_router` with `redirect` or `shell_route` to handle notification payload |
| FCM token not saving to Firestore | User not authenticated or Firestore error | Ensure user is logged in via `firebase_auth` before saving token |
| Token refresh not working | `onTokenRefresh` listener not attached | Ensure `_onTokenRefresh` is connected in `_setupMessageHandlers` |

### 7.2 FastAPI Errors

| Error | Cause | Solution |
|-------|-------|----------|
| `FileNotFoundError: Service account key` | Wrong path in `FCM_SERVICE_ACCOUNT_PATH` | Verify path exists, or set env var, or ensure file is in one of the fallback locations |
| `FirebaseError: Messaging function not initialized` | Firebase Admin not initialized | Call `init_firebase_admin()` at module startup, check `_firebase_initialized` flag |
| `HTTP 500: Invalid JWT signature` | Wrong JWT_SECRET in .env | Regenerate secret, ensure both Flutter and FastAPI use the same secret |
| `Token invalid/expired` | FCM token expired or removed from DB | Refresh token via `FirebaseMessaging.instance.getToken()`, update backend |
| `Missing required parameter: user_id` | Endpoint called without user context | Ensure `get_current_user` dependency is used, or pass user_id explicitly |
| `Notification sent but no local notification` | Foreground check missing | Ensure app is in foreground, or check `kIsWeb` vs platform specifics |
| `Multiple FCM tokens for same user` | Not deduplicating on registration | Use subcollection `users/{uid}/fcmTokens` with unique constraint, or set as merge |
| `APNs authentication error (iOS)` | Invalid Apple key configuration | Ensure Apple push notification key is uploaded to Firebase Console, not just FCM |

### 7.3 Integration Errors

| Error | Cause | Solution |
|-------|-------|----------|
| Flutter app receives notification but backend says "failed" | Token mismatch or network issue | Check both sides for token registration, verify network connectivity |
| Backend sends to wrong user | User ID mismatch between Flutter and FastAPI | Ensure same JWT `uid` is used consistently on both sides |
| Notification arrives with delayed time | FCM priority not set correctly | Set `importance: Importance.high` and `priority: Priority.high` in Android config |
| Web notification shown twice | Both FCM and local notification triggered | Use one mechanism: either FCM remote notification or local, not both for same message |
| Rider receives driver notification vice versa | Role mismatch in token registration | Verify `role` field is correctly set ('rider' vs 'driver') when registering token |
| Admin notification never reaches user | User token not registered or user offline | Check Firestore for token existence, ensure user has accepted notification permission |

### 7.4 Production Best Practices

1. **Token Cleanup**: Periodically run a cron job to remove inactive tokens (tokens not used in 90 days)

2. **Rate Limiting**: FCM has quotas - limit to 1000 notifications/second per project, use topic messaging for broadcast

3. **Error Tracking**: Monitor `should_remove: True` returns and log them for token cleanup

4. **A/B Testing**: Use custom data payload to tag notifications for analytics

5. **User Preferences**: Allow users to opt-out of specific notification types in app settings

6. **Monitoring**: Set up CloudWatch/Datadog alerts on FCM error rates

7. **Fallback**: If FCM fails, fall back to local push notification server (your own server pushing via WebSocket)

8. **Security**: Validate that the user is authorized to receive the notification before sending (check JWT role/policies)

---

## Quick Reference Cheat Sheet

### Flutter Quick Start
```dart
// 1. Initialize on user login
await NotificationService().initialize(
  userId: currentUser.uid,
  userRole: currentUser.role,
);

// 2. Register token with backend
await FcmTokenService().registerFcmToken(
  userId: currentUser.uid,
  role: currentUser.role,
  context: context,
);

// 3. Handle refresh
FcmTokenService().onTokenRefresh(
  userId: currentUser.uid,
  role: currentUser.role,
  context: context,
);
```

### FastAPI Quick Start
```python
# 1. Register token (from Flutter)
@app.post("/api/fcm-token")
async def register(token: FCMTokenRequest):
    return await register_fcm_token_endpoint(token)

# 2. Send notification
from notification_router import send_admin_accepted_notification
await send_admin_accepted_notification(user_id="user_123")
```

### Firestore Structure
```
users/{uid}/          # User profile
  └── fcmToken: "token"  (optional, direct field)

users/{uid}/fcmTokens/  # Subcollection for multiple devices
  └── {tokenId}/
      ├── token: "FCM token"
      ├── createdAt: timestamp
      └── isActive: true

rides/{rideId}/       # Ride data
  ├── status: "DRIVER_ASSIGNED"
  ├── driverId: "driver_uid"
  └── passengerId: "rider_uid"
```