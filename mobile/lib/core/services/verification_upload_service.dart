import 'dart:typed_data';
import 'package:dio/dio.dart';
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

  /// Upload a single verification document (JPG, PNG, PDF) to FastAPI -> Upstash Blob -> Firestore.
  /// Retries once automatically on transient network/timeout errors.
  Future<Map<String, dynamic>> uploadDocument({
    required String role, // 'payani' or 'paakan'
    required String userId,
    required String docType,
    required XFile file,
    String? upiId,
  }) async {
    final Uint8List bytes = await file.readAsBytes();
    final filename = file.name.isNotEmpty ? file.name : '$docType.jpg';

    Future<Map<String, dynamic>> attempt() async {
      final formData = FormData.fromMap({
        'role': role,
        'user_id': userId,
        'doc_type': docType,
        if (upiId != null && upiId.trim().isNotEmpty) 'upi_id': upiId.trim(),
        'file': MultipartFile.fromBytes(bytes, filename: filename),
      });

      final response = await _dio.post(
        '${AppConfig.apiBaseUrl}/verifications/register-upload',
        data: formData,
        options: Options(contentType: 'multipart/form-data'),
      );

      if (response.statusCode == 200 && response.data is Map) {
        return Map<String, dynamic>.from(response.data as Map);
      }
      throw Exception('Unexpected server response (${response.statusCode})');
    }

    try {
      return await attempt();
    } on DioException catch (e) {
      // Retry once on connection/timeout error (e.g. Render cold start)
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

  /// Upload a profile image to FastAPI -> Upstash Blob -> Firestore metadata.
  Future<Map<String, dynamic>> uploadProfileImage({
    required String role, // 'payani' or 'paakan'
    required String userId,
    required Uint8List bytes,
    required String filename,
  }) async {
    final safeName = filename.isNotEmpty ? filename : 'profile_photo.jpg';
    final formData = FormData.fromMap({
      'role': role,
      'user_id': userId,
      'file': MultipartFile.fromBytes(bytes, filename: safeName),
    });

    try {
      final response = await _dio.post(
        '${AppConfig.apiBaseUrl}/verifications/profile-image',
        data: formData,
        options: Options(contentType: 'multipart/form-data'),
      );
      if (response.statusCode == 200 && response.data is Map) {
        return Map<String, dynamic>.from(response.data as Map);
      }
      throw Exception('Unexpected server response (${response.statusCode})');
    } on DioException catch (e) {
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
