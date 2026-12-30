import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:image_picker/image_picker.dart';
import '../config/app_config.dart';
import '../network/rate_limit_interceptor.dart';

class VerificationUploadService {
  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 30),
      receiveTimeout: const Duration(seconds: 30),
      sendTimeout: const Duration(seconds: 30),
    ),
  )..interceptors.add(RateLimitInterceptor());
  final FlutterSecureStorage _storage = const FlutterSecureStorage();

  /// Get Authorization header using a real Firebase ID token or backend JWT.
  /// Never returns legacy fake `payano_jwt_*` placeholder tokens.
  Future<Map<String, String>> _authHeaders({bool forceRefreshFirebase = false}) async {
    try {
      final fbUser = FirebaseAuth.instance.currentUser;
      if (fbUser != null) {
        final idToken = await fbUser.getIdToken(forceRefreshFirebase);
        if (idToken != null && idToken.isNotEmpty) {
          return {'Authorization': 'Bearer $idToken'};
        }
      }
    } catch (e) {
      debugPrint('[UploadService] Failed to get Firebase ID token: $e');
    }

    try {
      final jwt = await _storage.read(key: 'jwt_token');
      if (jwt != null && jwt.isNotEmpty && !jwt.startsWith('payano_jwt_')) {
        return {'Authorization': 'Bearer $jwt'};
      }
    } catch (_) {}

    return {};
  }

  Future<String> _currentUid() async {
    try {
      final fbUid = FirebaseAuth.instance.currentUser?.uid;
      if (fbUid != null && fbUid.isNotEmpty) return fbUid;
    } catch (_) {}
    try {
      final savedUid = await _storage.read(key: 'user_uid');
      if (savedUid != null && savedUid.isNotEmpty) return savedUid;
    } catch (_) {}
    return '';
  }

  /// Upload a single passenger document (`id_front` or `id_back`) to FastAPI -> Upstash Blob -> Firestore metadata.
  /// Reports real upload progress (0.0..1.0). Never bypasses 401 authentication errors.
  Future<Map<String, dynamic>> uploadPassengerDocument({
    required String documentType,
    required XFile file,
    void Function(double progress)? onProgress,
  }) async {
    final Uint8List bytes = await file.readAsBytes();
    final filename = file.name.isNotEmpty ? file.name : '$documentType.jpg';
    return _uploadWithRetry(
      url: '${AppConfig.apiBaseUrl}/api/passenger/documents/upload',
      buildFormData: () => FormData.fromMap({
        'document_type': documentType,
        'file': MultipartFile.fromBytes(bytes, filename: filename),
      }),
      onProgress: onProgress,
    );
  }

  /// Submit passenger documents after both `id_front` and `id_back` are confirmed in Upstash Blob.
  Future<Map<String, dynamic>> submitPassengerDocuments() async {
    return _requestWithAuthRetry(
      () async => _dio.post(
        '${AppConfig.apiBaseUrl}/api/passenger/documents/submit',
        options: Options(headers: await _authHeaders()),
      ),
      retryCall: () async => _dio.post(
        '${AppConfig.apiBaseUrl}/api/passenger/documents/submit',
        options: Options(headers: await _authHeaders(forceRefreshFirebase: true)),
      ),
    );
  }

  /// Fetch passenger document metadata & verification status from FastAPI/Firestore.
  Future<Map<String, dynamic>> getPassengerDocumentsStatus() async {
    return _requestWithAuthRetry(
      () async => _dio.get(
        '${AppConfig.apiBaseUrl}/api/passenger/documents/status',
        options: Options(headers: await _authHeaders()),
      ),
      retryCall: () async => _dio.get(
        '${AppConfig.apiBaseUrl}/api/passenger/documents/status',
        options: Options(headers: await _authHeaders(forceRefreshFirebase: true)),
      ),
    );
  }

  /// Upload a single driver document (`photo`, `aadhaar`, `license`, `vehicle_rc`, `insurance`)
  /// to FastAPI -> Upstash Blob -> Firestore metadata.
  Future<Map<String, dynamic>> uploadDriverDocument({
    required String documentType,
    required XFile file,
    void Function(double progress)? onProgress,
  }) async {
    final Uint8List bytes = await file.readAsBytes();
    final filename = file.name.isNotEmpty ? file.name : '$documentType.jpg';
    return _uploadWithRetry(
      url: '${AppConfig.apiBaseUrl}/api/driver/documents/upload',
      buildFormData: () => FormData.fromMap({
        'document_type': documentType,
        'file': MultipartFile.fromBytes(bytes, filename: filename),
      }),
      onProgress: onProgress,
    );
  }

  /// Submit driver documents after all required files are confirmed in Upstash Blob.
  Future<Map<String, dynamic>> submitDriverDocuments({String? upiId}) async {
    final body = (upiId != null && upiId.trim().isNotEmpty) ? {'upiId': upiId.trim()} : null;
    return _requestWithAuthRetry(
      () async => _dio.post(
        '${AppConfig.apiBaseUrl}/api/driver/documents/submit',
        data: body,
        options: Options(headers: await _authHeaders()),
      ),
      retryCall: () async => _dio.post(
        '${AppConfig.apiBaseUrl}/api/driver/documents/submit',
        data: body,
        options: Options(headers: await _authHeaders(forceRefreshFirebase: true)),
      ),
    );
  }

  /// Fetch driver document metadata & verification status from FastAPI/Firestore.
  Future<Map<String, dynamic>> getDriverDocumentsStatus() async {
    return _requestWithAuthRetry(
      () async => _dio.get(
        '${AppConfig.apiBaseUrl}/api/driver/documents/status',
        options: Options(headers: await _authHeaders()),
      ),
      retryCall: () async => _dio.get(
        '${AppConfig.apiBaseUrl}/api/driver/documents/status',
        options: Options(headers: await _authHeaders(forceRefreshFirebase: true)),
      ),
    );
  }

  /// Fetch a short-lived signed read URL for an uploaded document via FastAPI.
  Future<String> getSignedDocumentUrl(String key) async {
    final data = await _requestWithAuthRetry(
      () async => _dio.get(
        '${AppConfig.apiBaseUrl}/api/documents/signed-url',
        queryParameters: {'key': key, 'expires_in': 600},
        options: Options(headers: await _authHeaders()),
      ),
      retryCall: () async => _dio.get(
        '${AppConfig.apiBaseUrl}/api/documents/signed-url',
        queryParameters: {'key': key, 'expires_in': 600},
        options: Options(headers: await _authHeaders(forceRefreshFirebase: true)),
      ),
    );
    final url = data['signed_url']?.toString();
    if (url != null && url.isNotEmpty) return url;
    throw Exception('Signed URL missing in server response');
  }

  /// Upload a profile image to FastAPI -> Upstash Blob -> Firestore metadata.
  Future<Map<String, dynamic>> uploadProfileImage({
    required String role, // 'payani' or 'paakan'
    required String userId,
    required Uint8List bytes,
    required String filename,
  }) async {
    final safeName = filename.isNotEmpty ? filename : 'profile_photo.jpg';
    final effectiveUid = userId.isNotEmpty ? userId : await _currentUid();
    return _uploadWithRetry(
      url: '${AppConfig.apiBaseUrl}/api/documents/profile-image',
      buildFormData: () => FormData.fromMap({
        'role': role,
        'user_id': effectiveUid,
        'file': MultipartFile.fromBytes(bytes, filename: safeName),
      }),
    );
  }

  /// Legacy-compatible single-document upload helper (`/verifications/register-upload`).
  Future<Map<String, dynamic>> uploadDocument({
    required String role, // 'payani' or 'paakan'
    required String userId,
    required String docType,
    required XFile file,
    String? upiId,
    void Function(double progress)? onProgress,
  }) async {
    final Uint8List bytes = await file.readAsBytes();
    final filename = file.name.isNotEmpty ? file.name : '$docType.jpg';
    return _uploadWithRetry(
      url: '${AppConfig.apiBaseUrl}/verifications/register-upload',
      buildFormData: () => FormData.fromMap({
        'role': role,
        'user_id': userId,
        'doc_type': docType,
        if (upiId != null && upiId.trim().isNotEmpty) 'upi_id': upiId.trim(),
        'file': MultipartFile.fromBytes(bytes, filename: filename),
      }),
      onProgress: onProgress,
    );
  }

  Future<Map<String, dynamic>> _requestWithAuthRetry(
    Future<Response<dynamic>> Function() call, {
    required Future<Response<dynamic>> Function() retryCall,
  }) async {
    try {
      final response = await call();
      if (response.statusCode == 200 && response.data is Map) {
        return Map<String, dynamic>.from(response.data as Map);
      }
      throw Exception('Unexpected server response (${response.statusCode})');
    } on DioException catch (e) {
      if (e.response?.statusCode == 401 && FirebaseAuth.instance.currentUser != null) {
        try {
          final retryRes = await retryCall();
          if (retryRes.statusCode == 200 && retryRes.data is Map) {
            return Map<String, dynamic>.from(retryRes.data as Map);
          }
        } on DioException catch (retryErr) {
          throw Exception(_parseDioError(retryErr));
        }
      }
      throw Exception(_parseDioError(e));
    }
  }

  Future<Map<String, dynamic>> _uploadWithRetry({
    required String url,
    required FormData Function() buildFormData,
    void Function(double progress)? onProgress,
  }) async {
    Future<Map<String, dynamic>> attempt({bool forceRefreshFirebase = false}) async {
      final headers = await _authHeaders(forceRefreshFirebase: forceRefreshFirebase);
      final response = await _dio.post(
        url,
        data: buildFormData(),
        options: Options(
          contentType: 'multipart/form-data',
          headers: headers,
        ),
        onSendProgress: (sent, total) {
          if (onProgress != null && total > 0) {
            onProgress((sent / total).clamp(0.0, 1.0));
          }
        },
      );
      if (response.statusCode == 200 && response.data is Map) {
        onProgress?.call(1.0);
        return Map<String, dynamic>.from(response.data as Map);
      }
      throw Exception('Unexpected server response (${response.statusCode})');
    }

    try {
      return await attempt();
    } on DioException catch (e) {
      // On 401, refresh Firebase ID token once and retry (never bypass auth)
      if (e.response?.statusCode == 401 && FirebaseAuth.instance.currentUser != null) {
        try {
          return await attempt(forceRefreshFirebase: true);
        } on DioException catch (retryErr) {
          throw Exception(_parseDioError(retryErr));
        }
      }
      // On transient network/timeout error, retry once
      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.connectionError) {
        try {
          return await attempt();
        } on DioException catch (retryErr) {
          throw Exception(_parseDioError(retryErr));
        }
      }
      throw Exception(_parseDioError(e));
    }
  }

  String _parseDioError(DioException e) {
    final status = e.response?.statusCode;
    final data = e.response?.data;
    if (data is Map && data['detail'] != null) {
      return 'HTTP $status: ${data['detail']}';
    }
    if (status == 401) {
      return 'HTTP 401: Session expired or invalid. Please log out and log in again.';
    }
    if (e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout) {
      return 'Upload timed out. Server may be waking up—please tap Retry.';
    }
    if (e.type == DioExceptionType.connectionError) {
      return 'Network error: Unable to reach ${AppConfig.apiBaseUrl}.';
    }
    return 'Upload failed (${status ?? 'network'}): ${e.message}';
  }
}
