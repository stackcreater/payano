import 'dart:convert';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:dio/dio.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:payano_mobile/core/services/notification_service.dart';
import 'package:payano_mobile/core/config/app_config.dart';

/// Service for handling FCM token registration with the FastAPI backend
class FcmTokenService {
  static final FcmTokenService _instance = FcmTokenService._internal();
  factory FcmTokenService() => _instance;
  FcmTokenService._internal();

  final _secureStorage = const FlutterSecureStorage();
  final NotificationService _notificationService = NotificationService();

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
      // Fall back to Firebase Messaging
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

      // Prepare the request
      final response = await dio.post(
        '/api/notifications/fcm-token',
        data: {
          'token': token,
          'userId': userId,
          'role': role,
        },
      );

      debugPrint('[FCM] Token sent to backend: ${response.statusCode}');
      return response.statusCode == 200 || response.statusCode == 201;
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
    // Get FCM token
    final fcmToken = await FirebaseMessaging.instance.getToken();

    if (fcmToken == null) {
      debugPrint('[FCM] No FCM token available for registration');
      return;
    }

    _notificationService.fcmToken = fcmToken;
    _notificationService.userId = userId;
    _notificationService.userRole = role;

    // Save to Firestore
    await _notificationService.saveTokenToFirestore(fcmToken, userId, role);

    // Save locally
    await saveTokenLocally(fcmToken);

    // Send to FastAPI backend
    final sent = await sendTokenToBackend(
      token: fcmToken,
      userId: userId,
      role: role,
    );

    if (sent && context != null && context.mounted) {
      // Show success message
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
    // Get new token
    final newToken = await FirebaseMessaging.instance.getToken();

    if (newToken != null) {
      // Update Firestore
      await _notificationService.saveTokenToFirestore(newToken, userId, role);

      // Update local storage
      await saveTokenLocally(newToken);

      // Send to backend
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
      // Remove from Firestore
      final fs = FirebaseFirestore.instance;
      await fs.collection('fcm_tokens').where('userId', isEqualTo: userId).get().then(
            (querySnapshot) {
          for (var doc in querySnapshot.docs) {
            doc.reference.delete();
          }
        },
      );

      // Remove from users/drivers collection
      await fs.collection('payani').doc(userId).update({
        'fcmToken': FieldValue.delete(),
      });
      await fs.collection('paakan').doc(userId).update({
        'fcmToken': FieldValue.delete(),
      });

      // Remove from local storage
      await _secureStorage.delete(key: 'fcm_token');

      debugPrint('[FCM] FCM token removed for user: $userId');
    } catch (e) {
      debugPrint('[FCM] Error removing FCM token: $e');
    }
  }
}