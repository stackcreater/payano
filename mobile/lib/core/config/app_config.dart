import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:dio/dio.dart';

class AppConfig {
  static Future<void> init() async {
    try {
      await dotenv.load(fileName: ".env");
    } catch (_) {
      // Fallback if .env is missing during build tests
    }
  }

  static String _getEnv(String key, String fallback) {
    try {
      if (dotenv.isInitialized) {
        return dotenv.env[key] ?? fallback;
      }
    } catch (_) {}
    return fallback;
  }

  static String get appName => _getEnv('APP_NAME', 'Payano');
  static String get appEnv => _getEnv('APP_ENV', 'development');

  static const String defaultBackendUrl = 'https://payanobackend.onrender.com';

  static String _normalizeUrl(String raw) {
    var url = raw.trim().replaceAll(RegExp(r'/+$'), '');
    if (url.isEmpty) {
      url = defaultBackendUrl;
    }
    if (url.contains(':5000')) {
      url = url.replaceAll(':5000', ':8000');
    }
    if (kIsWeb ||
        defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.linux) {
      return url.replaceAll('10.0.2.2', 'localhost');
    }
    if (defaultTargetPlatform == TargetPlatform.android) {
      return url.replaceAll('localhost', '10.0.2.2').replaceAll('127.0.0.1', '10.0.2.2');
    }
    return url;
  }

  static String get apiBaseUrl {
    final raw = _getEnv('API_BASE_URL', defaultBackendUrl);
    return _normalizeUrl(raw);
  }

  static String get localApiUrl {
    final raw = _getEnv('LOCAL_API_URL', defaultBackendUrl);
    return _normalizeUrl(raw);
  }

  static String get wsBaseUrl {
    final base = apiBaseUrl;
    if (base.startsWith('https://')) {
      return base.replaceFirst('https://', 'wss://');
    }
    if (base.startsWith('http://')) {
      return base.replaceFirst('http://', 'ws://');
    }
    return 'wss://payanobackend.onrender.com';
  }

  static String get mapplsRestApiKey =>
      _getEnv('MAPPLS_REST_API_KEY', 'lysefwrspgoakwmvfjbtodnlymvhkbyrsjwg');

  static String get firebaseApiKey => _getEnv('FIREBASE_API_KEY', '');
  static String get firebaseAppId => _getEnv('FIREBASE_APP_ID', '');
  static String get firebaseMessagingSenderId => _getEnv('FIREBASE_MESSAGING_SENDER_ID', '');
  static String get firebaseProjectId => _getEnv('FIREBASE_PROJECT_ID', '');
  static String get firebaseStorageBucket => _getEnv('FIREBASE_STORAGE_BUCKET', '');

  static String get paymentGateway => _getEnv('PAYMENT_GATEWAY', 'RAZORPAY');
  static String get razorpayKeyId => _getEnv('RAZORPAY_KEY_ID', '');

  static String get defaultCurrency => _getEnv('DEFAULT_CURRENCY', '₹');
  static String get defaultCountryCode => _getEnv('DEFAULT_COUNTRY_CODE', '+91');
  static bool get mockLocationEnabled => _getEnv('MOCK_LOCATION_ENABLED', 'true') == 'true';

  // Admin credentials from .env
  static String get adminUsername => _getEnv('ADMIN_USERNAME', 'admin');
  static String get adminPassword => _getEnv('ADMIN_PASSWORD', 'Admin@5645');

  /// Dio client for API requests
  static Dio get dio => _dio ??= _initDio();
  static Dio _dio = Dio();

  static Dio _initDio() {
    final baseUrl = apiBaseUrl;
    final dio = Dio(BaseOptions(
      baseUrl: baseUrl,
      connectTimeout: const Duration(seconds: 30),
      receiveTimeout: const Duration(seconds: 30),
      sendTimeout: const Duration(seconds: 30),
      headers: {
        'Content-Type': 'application/json',
        'Accept': 'application/json',
      },
    ));
    return dio;
  }
}
