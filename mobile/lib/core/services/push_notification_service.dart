import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;

class PushNotificationService {
  static final FirebaseMessaging _messaging = FirebaseMessaging.instance;

  static Future<void> init() async {
    try {
      await _messaging.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );

      if (!kIsWeb) {
        final token = await _messaging.getToken();
        if (token != null) {
          await _saveTokenToFirestore(token);
        }
      }

      _messaging.onTokenRefresh.listen((newToken) {
        _saveTokenToFirestore(newToken);
      });

      FirebaseMessaging.onMessage.listen((RemoteMessage message) {
        debugPrint('[FCM] Foreground message: ${message.notification?.title}');
      });
    } catch (e) {
      debugPrint('[FCM] Init skipped/error: $e');
    }
  }

  static Future<void> _saveTokenToFirestore(String token) async {
    try {
      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid == null) return;
      final fs = FirebaseFirestore.instance;
      final userDoc = await fs.collection('payani').doc(uid).get();
      if (userDoc.exists) {
        await fs.collection('payani').doc(uid).set({'fcmToken': token}, SetOptions(merge: true));
      } else {
        await fs.collection('paakan').doc(uid).set({'fcmToken': token}, SetOptions(merge: true));
      }
    } catch (_) {}
  }
}
