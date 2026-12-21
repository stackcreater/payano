import 'dart:async';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart' show debugPrint;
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
  final FlutterSecureStorage _storage = const FlutterSecureStorage();
  late final Timer _tokenRefreshTimer;

  VerificationUploadService() {
    // Initialize token refresh timer: refresh Firebase ID token every 55 minutes
    // (tokens are valid for 60 minutes, refresh with 5-min buffer)
    _tokenRefreshTimer = Timer.periodic(const Duration(minutes: 55), (_) async {
      try {
        final fbUser = FirebaseAuth.instance.currentUser;
        if (fbUser != null) {
          await fbUser.getIdToken(true); // force refresh
          debugPrint('[UploadService] Firebase ID token refreshed via timer');
        }
      } catch (e) {
        debugPrint('[UploadService] Token refresh timer error: $e');
      }
    });
  }

  void dispose() {
    _tokenRefreshTimer.cancel();
  }

  /// Get authenticated headers, automatically refreshing expired Firebase ID token.
  Future<Map<String, String>> _authHeaders() async {
    try {
      final fbUser = FirebaseAuth.instance.currentUser;
      if (fbUser != null) {
        // Force refresh the ID token to ensure it's valid
        final idToken = await fbUser.getIdToken(true);
        if (idToken != null && idToken.isNotEmpty) {
          return {'Authorization': 'Bearer $idToken'};
        }
      }
    } catch (e) {
      debugPrint('[UploadService] Failed to get fresh IDToken: $e');
    }

    // Fallback to stored JWT token
    try {
      final jwt = await _storage.read(key: 'jwt_token');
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
      final savedUid = await _storage.read(key: 'user_uid');
      if (savedUid != null && savedUid.isNotEmpty) return savedUid;
    } catch (_) {}
    return '';
  }

  /// Upload a single passenger document (`id_front` or `id_back`) to FastAPI -> Upstash Blob -> Firestore metadata.
  /// Reports real upload progress (0.0..1.0) and retries on transient network/timeout errors.
  /// On 401, automatically refreshes the Firebase ID token and retries once.
  Future<Map<String, dynamic>> uploadPassengerDocument({
    required String documentType,
    required XFile file,
    void Function(double progress)? onProgress,
  }) async {
    final Uint8List bytes = await file.readAsBytes();
    final filename = file.name.isNotEmpty ? file.name : '$documentType.jpg';

    // Step 1: Try upload with fresh auth token (with 401 retry)
    try {
      return await _uploadWithRetry(
        url: '${AppConfig.apiBaseUrl}/api/passenger/documents/upload',
        buildFormData: () => FormData.fromMap({
          'document_type': documentType,
          'file': MultipartFile.fromBytes(bytes, filename: filename),
        }),
        onProgress: onProgress,
        retryOn401: true,
      );
    } catch (e) {
      // Step 2: If still failing after retry or 401/404, try legacy fallback endpoint
      if (e.toString().contains('401') || e.toString().contains('404')) {
        final uid = await _currentUid();
        if (uid.isNotEmpty) {
          try {
            final legacyRes = await _uploadWithRetry(
              url: '${AppConfig.apiBaseUrl}/verifications/register-upload',
              buildFormData: () => FormData.fromMap({
                'role': 'payani',
                'user_id': uid,
                'doc_type': documentType,
                'file': MultipartFile.fromBytes(bytes, filename: filename),
              }),
              onProgress: onProgress,
              retryOn401: false,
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
          } catch (legacyError) {
            rethrow;
          }
        }
      }
      rethrow;
    }
  }

  /// Submit passenger documents after both `id_front` and `id_back` are confirmed in Upstash Blob.
  /// On 401, automatically refreshes the Firebase ID token and retries.
  Future<Map<String, dynamic>> submitPassengerDocuments() async {
    try {
      final headers = await _authHeaders();
      final response = await _dio.post(
        '${AppConfig.apiBaseUrl}/api/passenger/documents/submit',
        options: Options(headers: headers),
      );
      if (response.statusCode == 200 && response.data is Map) {
        return Map<String, dynamic>.from(response.data as Map);
      }
      throw Exception('Unexpected server response (${response.statusCode})');
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) {
        // Token expired - refresh and retry once
        try {
          final fbUser = FirebaseAuth.instance.currentUser;
          if (fbUser != null) {
            await fbUser.getIdToken(true);
            final newHeaders = await _authHeaders();
            final response = await _dio.post(
              '${AppConfig.apiBaseUrl}/api/passenger/documents/submit',
              options: Options(headers: newHeaders),
            );
            if (response.statusCode == 200 && response.data is Map) {
              return Map<String, dynamic>.from(response.data as Map);
            }
          }
        } catch (e) {
          debugPrint('[UploadService] Token refresh on submit failed: $e');
        }
      }
      if (e.response?.statusCode == 404) {
        // Legacy backend already saved verificationStatus: pending on register-upload
        return {'status': 'success', 'verificationStatus': 'PENDING'};
      }
      throw Exception(_parseDioError(e));
    }
  }

  /// Fetch passenger document metadata & verification status from FastAPI/Firestore.
  /// On 401, automatically refreshes the Firebase ID token and retries.
  Future<Map<String, dynamic>> getPassengerDocumentsStatus() async {
    try {
      final headers = await _authHeaders();
      final response = await _dio.get(
        '${AppConfig.apiBaseUrl}/api/passenger/documents/status',
        options: Options(headers: headers),
      );
      if (response.statusCode == 200 && response.data is Map) {
        return Map<String, dynamic>.from(response.data as Map);
      }
      throw Exception('Unexpected server response (${response.statusCode})');
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) {
        // Token expired - refresh and retry once
        try {
          final fbUser = FirebaseAuth.instance.currentUser;
          if (fbUser != null) {
            await fbUser.getIdToken(true);
            final newHeaders = await _authHeaders();
            final response = await _dio.get(
              '${AppConfig.apiBaseUrl}/api/passenger/documents/status',
              options: Options(headers: newHeaders),
            );
            if (response.statusCode == 200 && response.data is Map) {
              return Map<String, dynamic>.from(response.data as Map);
            }
          }
        } catch (e) {
          debugPrint('[UploadService] Token refresh on passenger status failed: $e');
        }
      }
      if (e.response?.statusCode == 404) {
        final uid = await _currentUid();
        if (uid.isNotEmpty) {
          final authHeaders = await _authHeaders();
          final fallback = await _dio.get(
            '${AppConfig.apiBaseUrl}/verifications/status/payani/$uid',
            options: Options(headers: authHeaders),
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
  /// Reports real upload progress (0.0..1.0) and retries on transient network/timeout errors.
  /// On 401, automatically refreshes the Firebase ID token and retries once.
  Future<Map<String, dynamic>> uploadDriverDocument({
    required String documentType,
    required XFile file,
    void Function(double progress)? onProgress,
  }) async {
    final Uint8List bytes = await file.readAsBytes();
    final filename = file.name.isNotEmpty ? file.name : '$documentType.jpg';

    // Step 1: Try upload with fresh auth token (with 401 retry)
    try {
      return await _uploadWithRetry(
        url: '${AppConfig.apiBaseUrl}/api/driver/documents/upload',
        buildFormData: () => FormData.fromMap({
          'document_type': documentType,
          'file': MultipartFile.fromBytes(bytes, filename: filename),
        }),
        onProgress: onProgress,
        retryOn401: true,
      );
    } catch (e) {
      // Step 2: If still failing after retry or 401/404, try legacy fallback endpoint
      if (e.toString().contains('401') || e.toString().contains('404')) {
        final uid = await _currentUid();
        if (uid.isNotEmpty) {
          try {
            final legacyRes = await _uploadWithRetry(
              url: '${AppConfig.apiBaseUrl}/verifications/register-upload',
              buildFormData: () => FormData.fromMap({
                'role': 'paakan',
                'user_id': uid,
                'doc_type': documentType,
                'file': MultipartFile.fromBytes(bytes, filename: filename),
              }),
              onProgress: onProgress,
              retryOn401: false,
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
          } catch (legacyError) {
            rethrow;
          }
        }
      }
      rethrow;
    }
  }

  /// Submit driver documents after all required files are confirmed in Upstash Blob.
  /// On 401, automatically refreshes the Firebase ID token and retries.
  Future<Map<String, dynamic>> submitDriverDocuments({
    String? upiId,
  }) async {
    try {
      final headers = await _authHeaders();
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
      if (e.response?.statusCode == 401) {
        // Token expired - refresh and retry once
        try {
          final fbUser = FirebaseAuth.instance.currentUser;
          if (fbUser != null) {
            await fbUser.getIdToken(true);
            final newHeaders = await _authHeaders();
            final response = await _dio.post(
              '${AppConfig.apiBaseUrl}/api/driver/documents/submit',
              data: upiId != null && upiId.trim().isNotEmpty
                  ? {'upiId': upiId.trim()}
                  : null,
              options: Options(headers: newHeaders),
            );
            if (response.statusCode == 200 && response.data is Map) {
              return Map<String, dynamic>.from(response.data as Map);
            }
          }
        } catch (e) {
          debugPrint('[UploadService] Token refresh on driver submit failed: $e');
        }
      }
      if (e.response?.statusCode == 404) {
        return {'status': 'success', 'verificationStatus': 'PENDING'};
      }
      throw Exception(_parseDioError(e));
    }
  }

  /// Fetch driver document metadata & verification status from FastAPI/Firestore.
  /// On 401, automatically refreshes the Firebase ID token and retries.
  Future<Map<String, dynamic>> getDriverDocumentsStatus() async {
    try {
      final headers = await _authHeaders();
      final response = await _dio.get(
        '${AppConfig.apiBaseUrl}/api/driver/documents/status',
        options: Options(headers: headers),
      );
      if (response.statusCode == 200 && response.data is Map) {
        return Map<String, dynamic>.from(response.data as Map);
      }
      throw Exception('Unexpected server response (${response.statusCode})');
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) {
        // Token expired - refresh and retry once
        try {
          final fbUser = FirebaseAuth.instance.currentUser;
          if (fbUser != null) {
            await fbUser.getIdToken(true);
            final newHeaders = await _authHeaders();
            final response = await _dio.get(
              '${AppConfig.apiBaseUrl}/api/driver/documents/status',
              options: Options(headers: newHeaders),
            );
            if (response.statusCode == 200 && response.data is Map) {
              return Map<String, dynamic>.from(response.data as Map);
            }
          }
        } catch (e) {
          debugPrint('[UploadService] Token refresh on driver status failed: $e');
        }
      }
      if (e.response?.statusCode == 404) {
        final uid = await _currentUid();
        if (uid.isNotEmpty) {
          final authHeaders = await _authHeaders();
          final fallback = await _dio.get(
            '${AppConfig.apiBaseUrl}/verifications/status/paakan/$uid',
            options: Options(headers: authHeaders),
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
  /// On 401, automatically refreshes the Firebase ID token and retries.
  Future<String> getSignedDocumentUrl(String key) async {
    try {
      final headers = await _authHeaders();
      final response = await _dio.get(
        '${AppConfig.apiBaseUrl}/api/documents/signed-url',
        queryParameters: {'key': key, 'expires_in': 600},
        options: Options(headers: headers),
      );
      final url = (response.data is Map) ? response.data['signed_url']?.toString() : null;
      if (url != null && url.isNotEmpty) return url;
      throw Exception('Signed URL missing in server response');
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) {
        // Token expired - refresh and retry once
        try {
          final fbUser = FirebaseAuth.instance.currentUser;
          if (fbUser != null) {
            await fbUser.getIdToken(true);
            final newHeaders = await _authHeaders();
            final response = await _dio.get(
              '${AppConfig.apiBaseUrl}/api/documents/signed-url',
              queryParameters: {'key': key, 'expires_in': 600},
              options: Options(headers: newHeaders),
            );
            final url = (response.data is Map) ? response.data['signed_url']?.toString() : null;
            if (url != null && url.isNotEmpty) return url;
          }
        } catch (e) {
          debugPrint('[UploadService] Token refresh on signed URL failed: $e');
        }
      }
      if (e.response?.statusCode == 404) {
        final authHeaders = await _authHeaders();
        final fallback = await _dio.get(
          '${AppConfig.apiBaseUrl}/verifications/signed-url',
          queryParameters: {'key': key, 'expires_in': 600},
          options: Options(headers: authHeaders),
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

    // Step 1: Try upload with fresh auth token (with 401 retry)
    try {
      return await _uploadWithRetry(
        url: '${AppConfig.apiBaseUrl}/api/documents/profile-image',
        buildFormData: buildData,
        retryOn401: true,
      );
    } catch (e) {
      // Step 2: If failing with 401/404, try legacy fallback endpoint
      if (e.toString().contains('401') || e.toString().contains('404')) {
        try {
          return await _uploadWithRetry(
            url: '${AppConfig.apiBaseUrl}/verifications/profile-image',
            buildFormData: buildData,
            retryOn401: false,
          );
        } catch (legacyError) {
          rethrow;
        }
      }
      rethrow;
    }
  }

  Future<Map<String, dynamic>> _uploadWithRetry({
    required String url,
    required FormData Function() buildFormData,
    void Function(double progress)? onProgress,
    bool retryOn401 = true,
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
      // Return the response status code so the caller can decide on retry
      return <String, dynamic>{
        'statusCode': response.statusCode,
        'data': response.data,
      };
    }

    try {
      final result = await attempt();
      if (result['statusCode'] as int == 200) {
        return result['data'] as Map<String, dynamic>;
      }

      // If 401 and retryOn401 is enabled, refresh token and retry once
      if (retryOn401 && (result['statusCode'] as int) == 401) {
        debugPrint('[UploadService] Received 401, refreshing token and retrying...');
        try {
          final fbUser = FirebaseAuth.instance.currentUser;
          if (fbUser != null) {
            await fbUser.getIdToken(true); // force refresh
            // Get new headers after refresh
            final newHeaders = await _authHeaders();
            // Retry the request with new headers
            final response = await _dio.post(
              url,
              data: buildFormData(),
              options: Options(
                contentType: 'multipart/form-data',
                headers: newHeaders,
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
          }
        } catch (e) {
          debugPrint('[UploadService] Token refresh failed: $e');
        }
      }

      throw Exception('Unexpected server response (${result['statusCode']})');
    } on DioException catch (e) {
      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.connectionError) {
        try {
          final result = await attempt();
          if (result['statusCode'] as int == 200) {
            return result['data'] as Map<String, dynamic>;
          }
          if (retryOn401 && (result['statusCode'] as int) == 401) {
            try {
              final fbUser = FirebaseAuth.instance.currentUser;
              if (fbUser != null) {
                await fbUser.getIdToken(true);
                final newHeaders = await _authHeaders();
                final response = await _dio.post(
                  url,
                  data: buildFormData(),
                  options: Options(
                    contentType: 'multipart/form-data',
                    headers: newHeaders,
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
              }
            } catch (e) {
              debugPrint('[UploadService] Token refresh on retry failed: $e');
            }
          }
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