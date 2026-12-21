import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:image_picker/image_picker.dart';
import '../config/app_config.dart';

class VerificationUploadService {
  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 30),
      receiveTimeout: const Duration(seconds: 30),
      sendTimeout: const Duration(seconds: 30),
    ),
  );

  Future<Map<String, String>> _authHeaders() async {
    try {
      final fbUser = FirebaseAuth.instance.currentUser;
      if (fbUser != null) {
        final idToken = await fbUser.getIdToken();
        if (idToken != null && idToken.isNotEmpty) {
          return {'Authorization': 'Bearer $idToken'};
        }
      }
    } catch (_) {}

    try {
      const storage = FlutterSecureStorage();
      final jwt = await storage.read(key: 'jwt_token');
      if (jwt != null && jwt.isNotEmpty) {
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
      const storage = FlutterSecureStorage();
      final savedUid = await storage.read(key: 'user_uid');
      if (savedUid != null && savedUid.isNotEmpty) return savedUid;
    } catch (_) {}
    return '';
  }

  /// Upload a single passenger document (`id_front` or `id_back`) to FastAPI -> Upstash Blob -> Firestore metadata.
  /// Reports real upload progress (0.0..1.0) and retries once on transient network/timeout errors.
  Future<Map<String, dynamic>> uploadPassengerDocument({
    required String documentType,
    required XFile file,
    void Function(double progress)? onProgress,
  }) async {
    final Uint8List bytes = await file.readAsBytes();
    final filename = file.name.isNotEmpty ? file.name : '$documentType.jpg';
    try {
      return await _uploadWithRetry(
        url: '${AppConfig.apiBaseUrl}/api/passenger/documents/upload',
        buildFormData: () => FormData.fromMap({
          'document_type': documentType,
          'file': MultipartFile.fromBytes(bytes, filename: filename),
        }),
        onProgress: onProgress,
      );
    } catch (e) {
      if (e.toString().contains('404')) {
        final uid = await _currentUid();
        if (uid.isNotEmpty) {
          final legacyRes = await _uploadWithRetry(
            url: '${AppConfig.apiBaseUrl}/verifications/register-upload',
            buildFormData: () => FormData.fromMap({
              'role': 'payani',
              'user_id': uid,
              'doc_type': documentType,
              'file': MultipartFile.fromBytes(bytes, filename: filename),
            }),
            onProgress: onProgress,
          );
          final docs = legacyRes['documents'] as List?;
          if (docs != null && docs.isNotEmpty && docs.first is Map) {
            return {
              'status': 'success',
              'documentId': docs.first['key']?.toString() ?? '',
              'document': Map<String, dynamic>.from(docs.first as Map),
            };
          }
          return legacyRes;
        }
      }
      rethrow;
    }
  }

  /// Submit passenger documents after both `id_front` and `id_back` are confirmed in Upstash Blob.
  Future<Map<String, dynamic>> submitPassengerDocuments() async {
    final headers = await _authHeaders();
    try {
      final response = await _dio.post(
        '${AppConfig.apiBaseUrl}/api/passenger/documents/submit',
        options: Options(headers: headers),
      );
      if (response.statusCode == 200 && response.data is Map) {
        return Map<String, dynamic>.from(response.data as Map);
      }
      throw Exception('Unexpected server response (${response.statusCode})');
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) {
        // Legacy backend already saved verificationStatus: pending on register-upload
        return {'status': 'success', 'verificationStatus': 'PENDING'};
      }
      throw Exception(_parseDioError(e));
    }
  }

  /// Fetch passenger document metadata & verification status from FastAPI/Firestore.
  Future<Map<String, dynamic>> getPassengerDocumentsStatus() async {
    final headers = await _authHeaders();
    try {
      final response = await _dio.get(
        '${AppConfig.apiBaseUrl}/api/passenger/documents/status',
        options: Options(headers: headers),
      );
      if (response.statusCode == 200 && response.data is Map) {
        return Map<String, dynamic>.from(response.data as Map);
      }
      throw Exception('Unexpected server response (${response.statusCode})');
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) {
        final uid = await _currentUid();
        if (uid.isNotEmpty) {
          final fallback = await _dio.get(
            '${AppConfig.apiBaseUrl}/verifications/status/payani/$uid',
            options: Options(headers: headers),
          );
          if (fallback.statusCode == 200 && fallback.data is Map) {
            final data = Map<String, dynamic>.from(fallback.data as Map);
            data['documents'] = data['verificationFiles'] ?? {};
            return data;
          }
        }
      }
      throw Exception(_parseDioError(e));
    }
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
    try {
      return await _uploadWithRetry(
        url: '${AppConfig.apiBaseUrl}/api/driver/documents/upload',
        buildFormData: () => FormData.fromMap({
          'document_type': documentType,
          'file': MultipartFile.fromBytes(bytes, filename: filename),
        }),
        onProgress: onProgress,
      );
    } catch (e) {
      if (e.toString().contains('404')) {
        final uid = await _currentUid();
        if (uid.isNotEmpty) {
          final legacyRes = await _uploadWithRetry(
            url: '${AppConfig.apiBaseUrl}/verifications/register-upload',
            buildFormData: () => FormData.fromMap({
              'role': 'paakan',
              'user_id': uid,
              'doc_type': documentType,
              'file': MultipartFile.fromBytes(bytes, filename: filename),
            }),
            onProgress: onProgress,
          );
          final docs = legacyRes['documents'] as List?;
          if (docs != null && docs.isNotEmpty && docs.first is Map) {
            return {
              'status': 'success',
              'documentId': docs.first['key']?.toString() ?? '',
              'document': Map<String, dynamic>.from(docs.first as Map),
            };
          }
          return legacyRes;
        }
      }
      rethrow;
    }
  }

  /// Submit driver documents after all required files are confirmed in Upstash Blob.
  Future<Map<String, dynamic>> submitDriverDocuments({
    String? upiId,
  }) async {
    final headers = await _authHeaders();
    try {
      final response = await _dio.post(
        '${AppConfig.apiBaseUrl}/api/driver/documents/submit',
        data: upiId != null && upiId.trim().isNotEmpty
            ? {'upiId': upiId.trim()}
            : null,
        options: Options(headers: headers),
      );
      if (response.statusCode == 200 && response.data is Map) {
        return Map<String, dynamic>.from(response.data as Map);
      }
      throw Exception('Unexpected server response (${response.statusCode})');
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) {
        return {'status': 'success', 'verificationStatus': 'PENDING'};
      }
      throw Exception(_parseDioError(e));
    }
  }

  /// Fetch driver document metadata & verification status from FastAPI/Firestore.
  Future<Map<String, dynamic>> getDriverDocumentsStatus() async {
    final headers = await _authHeaders();
    try {
      final response = await _dio.get(
        '${AppConfig.apiBaseUrl}/api/driver/documents/status',
        options: Options(headers: headers),
      );
      if (response.statusCode == 200 && response.data is Map) {
        return Map<String, dynamic>.from(response.data as Map);
      }
      throw Exception('Unexpected server response (${response.statusCode})');
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) {
        final uid = await _currentUid();
        if (uid.isNotEmpty) {
          final fallback = await _dio.get(
            '${AppConfig.apiBaseUrl}/verifications/status/paakan/$uid',
            options: Options(headers: headers),
          );
          if (fallback.statusCode == 200 && fallback.data is Map) {
            final data = Map<String, dynamic>.from(fallback.data as Map);
            data['documents'] = data['verificationFiles'] ?? {};
            return data;
          }
        }
      }
      throw Exception(_parseDioError(e));
    }
  }

  /// Fetch a short-lived signed read URL for an uploaded document via FastAPI.
  Future<String> getSignedDocumentUrl(String key) async {
    final headers = await _authHeaders();
    try {
      final response = await _dio.get(
        '${AppConfig.apiBaseUrl}/api/documents/signed-url',
        queryParameters: {'key': key, 'expires_in': 600},
        options: Options(headers: headers),
      );
      final url = (response.data is Map) ? response.data['signed_url']?.toString() : null;
      if (url != null && url.isNotEmpty) return url;
      throw Exception('Signed URL missing in server response');
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) {
        final fallback = await _dio.get(
          '${AppConfig.apiBaseUrl}/verifications/signed-url',
          queryParameters: {'key': key, 'expires_in': 600},
          options: Options(headers: headers),
        );
        final url = (fallback.data is Map) ? fallback.data['signed_url']?.toString() : null;
        if (url != null && url.isNotEmpty) return url;
      }
      throw Exception(_parseDioError(e));
    }
  }

  /// Legacy-compatible single-document upload endpoint (`/verifications/register-upload`).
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

  /// Upload a profile image to FastAPI -> Upstash Blob -> Firestore metadata.
  Future<Map<String, dynamic>> uploadProfileImage({
    required String role, // 'payani' or 'paakan'
    required String userId,
    required Uint8List bytes,
    required String filename,
  }) async {
    final safeName = filename.isNotEmpty ? filename : 'profile_photo.jpg';
    FormData buildData() => FormData.fromMap({
          'role': role,
          'user_id': userId,
          'file': MultipartFile.fromBytes(bytes, filename: safeName),
        });

    try {
      return await _uploadWithRetry(
        url: '${AppConfig.apiBaseUrl}/api/documents/profile-image',
        buildFormData: buildData,
      );
    } catch (e) {
      if (e.toString().contains('404')) {
        return await _uploadWithRetry(
          url: '${AppConfig.apiBaseUrl}/verifications/profile-image',
          buildFormData: buildData,
        );
      }
      rethrow;
    }
  }

  Future<Map<String, dynamic>> _uploadWithRetry({
    required String url,
    required FormData Function() buildFormData,
    void Function(double progress)? onProgress,
  }) async {
    final headers = await _authHeaders();

    Future<Map<String, dynamic>> attempt() async {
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
    if (e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout) {
      return 'Upload timed out. Server may be waking up—please tap Submit again.';
    }
    if (e.type == DioExceptionType.connectionError) {
      return 'Network error: Unable to reach ${AppConfig.apiBaseUrl}.';
    }
    return 'Upload failed (${status ?? 'network'}): ${e.message}';
  }
}
