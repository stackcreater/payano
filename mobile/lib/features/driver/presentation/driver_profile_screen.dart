import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:dio/dio.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/config/app_config.dart';
import '../../../core/services/auth_service.dart';
import '../../../core/services/verification_upload_service.dart';
import '../../../core/providers/auth_state_provider.dart';
import '../../../shared/models/user_model.dart';
import 'providers/driver_flow_provider.dart';

class DriverProfileScreen extends ConsumerStatefulWidget {
  const DriverProfileScreen({super.key});

  @override
  ConsumerState<DriverProfileScreen> createState() => _DriverProfileScreenState();
}

class _DriverProfileScreenState extends ConsumerState<DriverProfileScreen> {
  final VerificationUploadService _uploadService = VerificationUploadService();
  final FlutterSecureStorage _secureStorage = const FlutterSecureStorage();

  bool _isLoading = true;
  bool _isUploadingPhoto = false;
  String? _loadError;

  String _fullName = '';
  String _email = '';
  String _phone = '';
  String _paakanId = '';
  String _profileImageUrl = '';
  Uint8List? _cachedAvatarBytes;

  String _vehicleType = '';
  String _vehicleModel = '';
  String _vehicleRegNo = '';
  String _vehicleColor = '';
  bool _hasVehicleDetails = false;

  double? _rating;
  int _reviewCount = 0;
  int? _ridesCompleted;
  double? _monthlyEarnings;
  int? _monthlyRides;
  String? _monthlyOnlineTime;

  @override
  void initState() {
    super.initState();
    Future.microtask(_loadPaakanProfile);
  }

  Future<void> _loadPaakanProfile() async {
    if (mounted) {
      setState(() {
        _isLoading = true;
        _loadError = null;
      });
    }

    try {
      final authUser = ref.read(currentUserProvider) ?? ref.read(authServiceProvider).currentUser;
      final uid = authUser?.uid ?? FirebaseAuth.instance.currentUser?.uid ?? '';
      if (uid.isEmpty) {
        throw Exception('Not authenticated. Please log in again.');
      }

      await _loadCachedAvatar(uid);

      // 1. Primary: Fetch profile via FastAPI /auth/me (Firebase Admin SDK - avoids client permission-denied)
      Map<String, dynamic> backendUser = <String, dynamic>{};
      try {
        String? token;
        final fbUser = FirebaseAuth.instance.currentUser;
        if (fbUser != null) {
          token = await fbUser.getIdToken();
        }
        token ??= await _secureStorage.read(key: 'jwt_token');
        if (token != null && token.isNotEmpty && !token.startsWith('payano_jwt_')) {
          final resp = await Dio(BaseOptions(
            connectTimeout: const Duration(seconds: 10),
            receiveTimeout: const Duration(seconds: 10),
          )).get(
            '${AppConfig.apiBaseUrl}/auth/me',
            options: Options(headers: {'Authorization': 'Bearer $token'}),
          );
          if (resp.data is Map && (resp.data as Map)['user'] is Map) {
            backendUser = Map<String, dynamic>.from((resp.data as Map)['user'] as Map);
          }
        }
      } catch (_) {}

      await ref.read(authServiceProvider).reloadUser(uid, preferredRole: UserRole.driver);
      final refreshedUser = ref.read(currentUserProvider) ?? ref.read(authServiceProvider).currentUser;

      // 2. Secondary: Direct Firestore reads only when FirebaseAuth session is active
      final firestore = FirebaseFirestore.instance;
      Map<String, dynamic> paakanData = <String, dynamic>{...backendUser};
      Map<String, dynamic> regData = <String, dynamic>{};
      if (FirebaseAuth.instance.currentUser != null) {
        try {
          final paakanSnap = await firestore.collection('paakan').doc(uid).get();
          if (paakanSnap.data() != null) {
            paakanData = {...paakanData, ...paakanSnap.data()!};
          }
        } catch (_) {}
        try {
          final regSnap = await firestore.collection('driver_registrations').doc(uid).get();
          if (regSnap.data() != null) {
            regData = regSnap.data()!;
          }
        } catch (_) {}
      }

      String resolvedPaakanId = (paakanData['driverCode'] ?? refreshedUser?.driverCode ?? '').toString().trim();
      if (!RegExp(r'^PAY\d{4}$').hasMatch(resolvedPaakanId)) {
        final backendCode = await _syncPaakanCodeFromBackend();
        if (backendCode.isNotEmpty) {
          resolvedPaakanId = backendCode;
        }
      }

      String resolvedImageUrl = (paakanData['profileImage'] ?? refreshedUser?.profileImage ?? '').toString().trim();
      if (resolvedImageUrl.isEmpty) {
        final docs = paakanData['documents'] is Map
            ? Map<String, dynamic>.from(paakanData['documents'] as Map)
            : <String, dynamic>{};
        final photoDoc = docs['photo'] is Map
            ? Map<String, dynamic>.from(docs['photo'] as Map)
            : <String, dynamic>{};
        final directDocUrl = (photoDoc['url'] ?? photoDoc['blobUrl'] ?? paakanData['photoUrl'] ?? '').toString().trim();
        if (directDocUrl.isNotEmpty) {
          resolvedImageUrl = directDocUrl;
        } else {
          final storageKey = (photoDoc['storageKey'] ?? photoDoc['key'] ?? '').toString().trim();
          if (storageKey.isNotEmpty) {
            try {
              resolvedImageUrl = await _uploadService.getSignedDocumentUrl(storageKey);
            } catch (_) {}
          }
        }
      }

      if (resolvedImageUrl.isNotEmpty) {
        await _refreshAvatarCacheIfNeeded(uid, resolvedImageUrl);
      }

      final vehicleMap = paakanData['vehicle'] is Map
          ? Map<String, dynamic>.from(paakanData['vehicle'] as Map)
          : <String, dynamic>{};
      final vType = (vehicleMap['vehicleType'] ?? regData['vehicleType'] ?? '').toString().trim();
      final vModel = (vehicleMap['modelName'] ?? vehicleMap['makeModel'] ?? regData['makeModel'] ?? '').toString().trim();
      final vReg = (vehicleMap['registrationNumber'] ?? regData['registrationNumber'] ?? '').toString().trim();
      final vColor = (vehicleMap['color'] ?? regData['color'] ?? '').toString().trim();
      final hasVehicle = vModel.isNotEmpty || vReg.isNotEmpty || vType.isNotEmpty;

      double? realRating = _asDouble(paakanData['rating']);
      int realReviewCount = _asInt(paakanData['reviewCount']) ?? 0;
      int? totalCompleted = _asInt(paakanData['ridesCompleted']);
      double? monthEarn = _asDouble(paakanData['monthlyEarnings']);
      int? monthRides = _asInt(paakanData['monthlyRides']);
      String? monthOnline = _nonEmptyString(paakanData['monthlyOnlineTime'] ?? paakanData['onlineDuration']);

      try {
        final ridesSnap = await firestore
            .collection('rides')
            .where('driverId', isEqualTo: uid)
            .get();
        if (ridesSnap.docs.isNotEmpty) {
          final now = DateTime.now();
          int completedCount = 0;
          int currentMonthCount = 0;
          double currentMonthEarn = 0.0;
          double ratingSum = 0.0;
          int ratingItems = 0;

          for (final doc in ridesSnap.docs) {
            final r = doc.data();
            final status = (r['status'] ?? '').toString().trim().toLowerCase();
            if (status == 'completed' || status == 'paid') {
              completedCount++;
              final fare = _asDouble(r['driverEarnings']) ?? _asDouble(r['fare']) ?? _asDouble(r['finalFare']) ?? 0.0;
              final created = _parseAnyDate(r['completedAt'] ?? r['createdAt']);
              if (created != null && created.year == now.year && created.month == now.month) {
                currentMonthCount++;
                currentMonthEarn += fare;
              }
              final rideRating = _asDouble(r['driverRating'] ?? r['rating']);
              if (rideRating != null && rideRating > 0) {
                ratingSum += rideRating;
                ratingItems++;
              }
            }
          }

          totalCompleted = completedCount;
          monthRides = currentMonthCount;
          monthEarn = currentMonthEarn;
          if (ratingItems > 0) {
            realRating = double.parse((ratingSum / ratingItems).toStringAsFixed(1));
            realReviewCount = ratingItems;
          }
        }
      } catch (_) {}

      if (!mounted) return;
      setState(() {
        _fullName = (paakanData['name'] ?? refreshedUser?.name ?? '').toString().trim();
        _email = (paakanData['email'] ?? refreshedUser?.email ?? '').toString().trim();
        _phone = (paakanData['phone'] ?? refreshedUser?.phone ?? '').toString().trim();
        _paakanId = resolvedPaakanId;
        _profileImageUrl = resolvedImageUrl;
        _vehicleType = vType;
        _vehicleModel = vModel;
        _vehicleRegNo = vReg;
        _vehicleColor = vColor;
        _hasVehicleDetails = hasVehicle;
        _rating = realRating;
        _reviewCount = realReviewCount;
        _ridesCompleted = totalCompleted;
        _monthlyEarnings = monthEarn;
        _monthlyRides = monthRides;
        _monthlyOnlineTime = monthOnline;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadError = e.toString().replaceFirst('Exception: ', '');
        _isLoading = false;
      });
    }
  }

  Future<String> _syncPaakanCodeFromBackend() async {
    try {
      String? token;
      final fbUser = FirebaseAuth.instance.currentUser;
      if (fbUser != null) {
        token = await fbUser.getIdToken();
      }
      token ??= await _secureStorage.read(key: 'jwt_token');
      if (token == null || token.isEmpty || token.startsWith('payano_jwt_')) return '';

      final dio = Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 10),
      ));
      final resp = await dio.get(
        '${AppConfig.apiBaseUrl}/auth/me',
        options: Options(headers: {'Authorization': 'Bearer $token'}),
      );
      if (resp.data is Map && (resp.data as Map)['user'] is Map) {
        final userMap = Map<String, dynamic>.from((resp.data as Map)['user'] as Map);
        return (userMap['driverCode'] ?? '').toString().trim();
      }
    } catch (_) {}
    return '';
  }

  Future<void> _loadCachedAvatar(String uid) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final cachedB64 = prefs.getString('paakan_avatar_b64_$uid');
      final cachedUrl = prefs.getString('paakan_avatar_url_$uid') ?? '';
      if (cachedB64 != null && cachedB64.isNotEmpty) {
        final bytes = base64Decode(cachedB64);
        if (mounted) {
          setState(() {
            _cachedAvatarBytes = bytes;
            if (_profileImageUrl.isEmpty && cachedUrl.isNotEmpty) {
              _profileImageUrl = cachedUrl;
            }
          });
        }
      }
    } catch (_) {}
  }

  Future<void> _refreshAvatarCacheIfNeeded(String uid, String url) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final prevUrl = prefs.getString('paakan_avatar_url_$uid') ?? '';
      final hasBytes = (prefs.getString('paakan_avatar_b64_$uid') ?? '').isNotEmpty;
      if (prevUrl == url && hasBytes) {
        return;
      }
      final resp = await Dio().get<List<int>>(
        url,
        options: Options(responseType: ResponseType.bytes, receiveTimeout: const Duration(seconds: 15)),
      );
      if (resp.data != null && resp.data!.isNotEmpty) {
        final bytes = Uint8List.fromList(resp.data!);
        await prefs.setString('paakan_avatar_url_$uid', url);
        await prefs.setString('paakan_avatar_b64_$uid', base64Encode(bytes));
        if (mounted) {
          setState(() => _cachedAvatarBytes = bytes);
        }
      }
    } catch (_) {}
  }

  Future<void> _pickAndUploadProfileImage() async {
    final authUser = ref.read(currentUserProvider) ?? ref.read(authServiceProvider).currentUser;
    final uid = authUser?.uid ?? FirebaseAuth.instance.currentUser?.uid ?? '';
    if (uid.isEmpty) return;

    try {
      final picker = ImagePicker();
      final picked = await picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 1024,
        maxHeight: 1024,
        imageQuality: 85,
      );
      if (picked == null) return;

      final bytes = await picked.readAsBytes();
      if (!mounted) return;

      setState(() {
        _cachedAvatarBytes = bytes;
        _isUploadingPhoto = true;
      });

      final result = await _uploadService.uploadProfileImage(
        role: 'paakan',
        userId: uid,
        bytes: bytes,
        filename: picked.name.isNotEmpty ? picked.name : 'paakan_profile.jpg',
      );

      final uploadedUrl = (result['profileImage'] ?? result['url'] ?? '').toString().trim();
      if (uploadedUrl.isNotEmpty) {
        await FirebaseFirestore.instance.collection('paakan').doc(uid).set(
          {'profileImage': uploadedUrl},
          SetOptions(merge: true),
        );
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('paakan_avatar_url_$uid', uploadedUrl);
        await prefs.setString('paakan_avatar_b64_$uid', base64Encode(bytes));
        await ref.read(authServiceProvider).reloadUser(uid, preferredRole: UserRole.driver);
        if (mounted) {
          setState(() => _profileImageUrl = uploadedUrl);
        }
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Paakan profile photo updated successfully')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Profile photo upload failed: ${e.toString().replaceFirst('Exception: ', '')}')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isUploadingPhoto = false);
      }
    }
  }

  double? _asDouble(dynamic v) {
    if (v == null) return null;
    if (v is num) return v.toDouble();
    return double.tryParse(v.toString());
  }

  int? _asInt(dynamic v) {
    if (v == null) return null;
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse(v.toString());
  }

  String? _nonEmptyString(dynamic v) {
    final s = v?.toString().trim() ?? '';
    return s.isEmpty ? null : s;
  }

  DateTime? _parseAnyDate(dynamic raw) {
    if (raw == null) return null;
    if (raw is DateTime) return raw;
    if (raw is String) return DateTime.tryParse(raw);
    try {
      return (raw as dynamic).toDate() as DateTime?;
    } catch (_) {
      return null;
    }
  }

  String _initialsFromName(String name) {
    final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return 'P';
    if (parts.length == 1) return parts[0][0].toUpperCase();
    return '${parts[0][0]}${parts[1][0]}'.toUpperCase();
  }

  Widget _buildProfileAvatar(bool isDark) {
    Widget inner;
    if (_cachedAvatarBytes != null && _cachedAvatarBytes!.isNotEmpty) {
      inner = ClipOval(
        child: Image.memory(
          _cachedAvatarBytes!,
          width: 68,
          height: 68,
          fit: BoxFit.cover,
        ),
      );
    } else if (_profileImageUrl.isNotEmpty) {
      inner = ClipOval(
        child: Image.network(
          _profileImageUrl,
          width: 68,
          height: 68,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => _buildInitialsAvatar(isDark),
        ),
      );
    } else {
      inner = _buildInitialsAvatar(isDark);
    }

    return Stack(
      clipBehavior: Clip.none,
      children: [
        Container(
          width: 68,
          height: 68,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: const Color(0xFF2563EB), width: 2),
          ),
          child: inner,
        ),
        Positioned(
          right: -2,
          bottom: -2,
          child: InkWell(
            onTap: _isUploadingPhoto ? null : _pickAndUploadProfileImage,
            borderRadius: BorderRadius.circular(14),
            child: Container(
              width: 26,
              height: 26,
              decoration: BoxDecoration(
                color: const Color(0xFF2563EB),
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 2),
              ),
              child: _isUploadingPhoto
                  ? const Padding(
                      padding: EdgeInsets.all(5),
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.camera_alt_rounded, size: 13, color: Colors.white),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildInitialsAvatar(bool isDark) {
    final initials = _initialsFromName(_fullName);
    return Container(
      width: 68,
      height: 68,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: isDark ? const Color(0xFF1E3A8A) : const Color(0xFFEFF6FF),
      ),
      child: Center(
        child: Text(
          initials,
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w800,
            color: isDark ? Colors.white : const Color(0xFF2563EB),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final driverState = ref.watch(driverFlowProvider);
    final authUser = ref.watch(currentUserProvider) ?? ref.read(authServiceProvider).currentUser;
    final displayPaakanId = _paakanId.isNotEmpty
        ? _paakanId
        : (authUser?.driverCode.isNotEmpty == true ? authUser!.driverCode : 'Not assigned yet');
    final displayName = _fullName.isNotEmpty
        ? _fullName
        : (authUser?.name.isNotEmpty == true ? authUser!.name : 'Not added yet');
    final displayEmail = _email.isNotEmpty
        ? _email
        : (authUser?.email.isNotEmpty == true ? authUser!.email : 'Not added yet');
    final displayPhone = _phone.isNotEmpty
        ? _phone
        : (authUser?.phone.isNotEmpty == true ? authUser!.phone : 'Not added yet');
    final isApproved = authUser?.isVerificationApproved == true;
    final isPending = authUser?.isVerificationPending == true;
    final isRejected = authUser?.isVerificationRejected == true;

    return Scaffold(
      backgroundColor: isDark ? const Color(0xFF0B111E) : const Color(0xFFF8FAFC),
      body: SafeArea(
        child: Column(
          children: [
            // Top Bar
            _buildTopBar(context, isDark, driverState.isOnline),

            // Scrollable Profile Content
            Expanded(
              child: Builder(
                builder: (context) {
                  if (_isLoading) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (_loadError != null) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.error_outline_rounded, color: Color(0xFFEF4444), size: 42),
                            const SizedBox(height: 12),
                            Text(
                              _loadError!,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: isDark ? Colors.white70 : const Color(0xFF475569),
                                fontSize: 14,
                              ),
                            ),
                            const SizedBox(height: 16),
                            ElevatedButton.icon(
                              onPressed: _loadPaakanProfile,
                              icon: const Icon(Icons.refresh_rounded),
                              label: const Text('Retry'),
                            ),
                          ],
                        ),
                      ),
                    );
                  }
                  return RefreshIndicator(
                    onRefresh: _loadPaakanProfile,
                    child: SingleChildScrollView(
                            physics: const AlwaysScrollableScrollPhysics(),
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Paakan Profile',
                      style: TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w800,
                        color: isDark ? Colors.white : const Color(0xFF0F172A),
                        letterSpacing: -0.5,
                      ),
                    ),
                    const SizedBox(height: 16),

                    // 1. Driver Identity Card
                    Container(
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        color: isDark ? const Color(0xFF1E293B) : Colors.white,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0),
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: isDark ? 0.2 : 0.03),
                            blurRadius: 10,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                      child: Column(
                        children: [
                          Row(
                            children: [
                              _buildProfileAvatar(isDark),
                              const SizedBox(width: 14),

                              // Name & ID
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      displayName,
                                      style: TextStyle(
                                        fontSize: 20,
                                        fontWeight: FontWeight.w800,
                                        color: isDark ? Colors.white : const Color(0xFF0F172A),
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Row(
                                      children: [
                                        Flexible(
                                          child: Text(
                                            'Paakan ID: $displayPaakanId',
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 12,
                                              color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                        if (RegExp(r'^PAY\d{4}$').hasMatch(displayPaakanId)) ...[
                                          const SizedBox(width: 6),
                                          InkWell(
                                            onTap: () {
                                              Clipboard.setData(ClipboardData(text: displayPaakanId));
                                              ScaffoldMessenger.of(context).showSnackBar(
                                                SnackBar(content: Text('Paakan ID $displayPaakanId copied')),
                                              );
                                            },
                                            borderRadius: BorderRadius.circular(6),
                                            child: Padding(
                                              padding: const EdgeInsets.all(2),
                                              child: Icon(
                                                Icons.copy_rounded,
                                                size: 14,
                                                color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF2563EB),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                    const SizedBox(height: 6),
                                    Row(
                                      children: [
                                        Icon(
                                          isApproved
                                              ? Icons.check_circle
                                              : (isRejected
                                                  ? Icons.cancel_rounded
                                                  : Icons.schedule_rounded),
                                          color: isApproved
                                              ? const Color(0xFF16A34A)
                                              : (isRejected
                                                  ? const Color(0xFFDC2626)
                                                  : Colors.orange),
                                          size: 16,
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          isApproved
                                              ? 'Verified Paakan'
                                              : (isPending
                                                  ? 'Verification Pending'
                                                  : (isRejected
                                                      ? 'Verification Rejected'
                                                      : 'Not Verified')),
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w700,
                                            color: isApproved
                                                ? const Color(0xFF16A34A)
                                                : (isRejected
                                                    ? const Color(0xFFDC2626)
                                                    : Colors.orange),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 18),
                          Divider(color: isDark ? const Color(0xFF334155) : const Color(0xFFF1F5F9), height: 1),
                          const SizedBox(height: 14),

                          // 3 Stats in Driver Card
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceAround,
                            children: [
                              // Rating
                              Column(
                                children: [
                                  Row(
                                    children: [
                                      const Icon(Icons.star_rounded, color: Color(0xFFF59E0B), size: 18),
                                      const SizedBox(width: 4),
                                      Text(
                                        _rating != null ? _rating!.toStringAsFixed(1) : 'N/A',
                                        style: TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.w800,
                                          color: isDark ? Colors.white : const Color(0xFF0F172A),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    _reviewCount > 0 ? 'Rating ($_reviewCount)' : 'Rating',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                                    ),
                                  ),
                                ],
                              ),
                              Container(height: 28, width: 1, color: isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0)),

                              // Rides Completed
                              Column(
                                children: [
                                  Text(
                                    _ridesCompleted != null ? _ridesCompleted.toString() : 'Not available',
                                    style: TextStyle(
                                      fontSize: _ridesCompleted != null ? 16 : 12,
                                      fontWeight: FontWeight.w800,
                                      color: isDark ? Colors.white : const Color(0xFF0F172A),
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    'Rides Completed',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                                    ),
                                  ),
                                ],
                              ),
                              Container(height: 28, width: 1, color: isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0)),

                              // Verification Status
                              Column(
                                children: [
                                  Icon(
                                    isApproved ? Icons.verified_user_rounded : Icons.shield_outlined,
                                    color: isApproved ? const Color(0xFF10B981) : Colors.orange,
                                    size: 18,
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    isApproved ? 'Verified' : (isPending ? 'Pending' : 'Not Verified'),
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),

                    // 2. Vehicle Details Section
                    Text(
                      'Vehicle Details',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: isDark ? Colors.white : const Color(0xFF0F172A),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: isDark ? const Color(0xFF1E293B) : Colors.white,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0),
                        ),
                      ),
                      child: !_hasVehicleDetails
                          ? Row(
                              children: [
                                Container(
                                  width: 48,
                                  height: 48,
                                  decoration: BoxDecoration(
                                    color: isDark ? const Color(0xFF0F172A) : const Color(0xFFF1F5F9),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: const Icon(Icons.two_wheeler_rounded, color: Color(0xFF64748B), size: 24),
                                ),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: Text(
                                    'Vehicle details not added',
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                      color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                                    ),
                                  ),
                                ),
                              ],
                            )
                          : Row(
                              children: [
                                Container(
                                  width: 52,
                                  height: 52,
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFEFF6FF),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: const Center(
                                    child: Icon(Icons.two_wheeler_rounded, color: Color(0xFF2563EB), size: 28),
                                  ),
                                ),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        _vehicleModel.isNotEmpty
                                            ? _vehicleModel
                                            : (_vehicleType.isNotEmpty ? _vehicleType : 'Not added yet'),
                                        style: TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.w800,
                                          color: isDark ? Colors.white : const Color(0xFF0F172A),
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        _vehicleRegNo.isNotEmpty ? _vehicleRegNo : 'Registration not added',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                      if (_vehicleColor.isNotEmpty)
                                        Text(
                                          _vehicleColor,
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: isApproved ? const Color(0xFFEFF6FF) : const Color(0xFFFEF3C7),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    isApproved ? 'Verified' : (isPending ? 'Pending' : 'Unverified'),
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: isApproved ? const Color(0xFF2563EB) : const Color(0xFFD97706),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                    ),
                    const SizedBox(height: 20),

                    // 3. Earnings Summary (This Month)
                    Text(
                      'Earnings Summary (This Month)',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: isDark ? Colors.white : const Color(0xFF0F172A),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(vertical: 18, horizontal: 16),
                      decoration: BoxDecoration(
                        color: isDark ? const Color(0xFF1E293B) : Colors.white,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0),
                        ),
                      ),
                      child: (_monthlyEarnings == null && _monthlyRides == null && _monthlyOnlineTime == null)
                          ? Center(
                              child: Text(
                                'No earnings recorded this month yet',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                  color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                                ),
                              ),
                            )
                          : Row(
                              mainAxisAlignment: MainAxisAlignment.spaceAround,
                              children: [
                                _buildSummaryStat(
                                  icon: Icons.account_balance_wallet_rounded,
                                  value: _monthlyEarnings != null
                                      ? '₹${_monthlyEarnings!.toStringAsFixed(0)}'
                                      : 'Not available',
                                  label: 'Total Earnings',
                                  isDark: isDark,
                                ),
                                Container(height: 32, width: 1, color: isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0)),
                                _buildSummaryStat(
                                  icon: Icons.two_wheeler_rounded,
                                  value: _monthlyRides != null ? _monthlyRides.toString() : 'Not available',
                                  label: 'Rides',
                                  isDark: isDark,
                                ),
                                Container(height: 32, width: 1, color: isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0)),
                                _buildSummaryStat(
                                  icon: Icons.access_time_rounded,
                                  value: _monthlyOnlineTime ?? 'Not available',
                                  label: 'Online Time',
                                  isDark: isDark,
                                ),
                              ],
                            ),
                    ),
                    const SizedBox(height: 24),

                    // 4. Account Section
                    Text(
                      'Account',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: isDark ? Colors.white : const Color(0xFF0F172A),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Container(
                      decoration: BoxDecoration(
                        color: isDark ? const Color(0xFF1E293B) : Colors.white,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0),
                        ),
                      ),
                      child: Column(
                        children: [
                          _buildAccountTile(
                            icon: Icons.badge_outlined,
                            title: 'Paakan ID',
                            subtitle: displayPaakanId,
                            trailing: RegExp(r'^PAY\d{4}$').hasMatch(displayPaakanId)
                                ? Icon(
                                    Icons.copy_rounded,
                                    size: 18,
                                    color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF2563EB),
                                  )
                                : null,
                            onTap: () {
                              if (RegExp(r'^PAY\d{4}$').hasMatch(displayPaakanId)) {
                                Clipboard.setData(ClipboardData(text: displayPaakanId));
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text('Paakan ID $displayPaakanId copied')),
                                );
                              }
                            },
                            isDark: isDark,
                          ),
                          Divider(height: 1, color: isDark ? const Color(0xFF334155) : const Color(0xFFF1F5F9)),
                          _buildAccountTile(
                            icon: Icons.email_outlined,
                            title: 'Email & Phone',
                            subtitle: '$displayEmail • $displayPhone',
                            onTap: () {},
                            isDark: isDark,
                          ),
                          Divider(height: 1, color: isDark ? const Color(0xFF334155) : const Color(0xFFF1F5F9)),
                          _buildAccountTile(
                            icon: Icons.verified_user_outlined,
                            title: 'Paakan Verification',
                            subtitle: isApproved
                                ? 'Status: Verified'
                                : (isPending
                                    ? 'Status: Pending review'
                                    : (isRejected
                                        ? 'Status: Rejected • Tap to resubmit'
                                        : 'Upload your Paakan documents')),
                            trailing: isApproved
                                ? const Icon(Icons.check_circle,
                                    color: Color(0xFF16A34A), size: 22)
                                : (isPending
                                    ? const Icon(Icons.schedule_rounded,
                                        color: Colors.orange, size: 20)
                                    : (isRejected
                                        ? const Icon(Icons.cancel_rounded,
                                            color: Color(0xFFDC2626), size: 20)
                                        : null)),
                            onTap: () => context.push('/verify-documents'),
                            isDark: isDark,
                          ),
                          Divider(height: 1, color: isDark ? const Color(0xFF334155) : const Color(0xFFF1F5F9)),
                          _buildAccountTile(
                            icon: Icons.headset_mic_outlined,
                            title: 'Help & Support',
                            subtitle: 'Get help and contact support',
                            onTap: () => context.push('/driver/support'),
                            isDark: isDark,
                          ),
                          Divider(height: 1, color: isDark ? const Color(0xFF334155) : const Color(0xFFF1F5F9)),
                          _buildAccountTile(
                            icon: Icons.settings_outlined,
                            title: 'Settings',
                            subtitle: 'App preferences and privacy',
                            onTap: () => context.push('/driver/settings'),
                            isDark: isDark,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 24),

                    // 5. Other Section
                    Text(
                      'Other',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: isDark ? Colors.white : const Color(0xFF0F172A),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Container(
                      decoration: BoxDecoration(
                        color: isDark ? const Color(0xFF1E293B) : Colors.white,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0),
                        ),
                      ),
                      child: Column(
                        children: [
                          _buildAccountTile(
                            icon: Icons.swap_horiz_rounded,
                            title: 'Switch to Student Mode',
                            subtitle: 'Book rides as a student',
                            onTap: () {
                              ref.read(authServiceProvider).switchRole(UserRole.rider);
                              context.go('/home');
                            },
                            isDark: isDark,
                          ),
                          Divider(height: 1, color: isDark ? const Color(0xFF334155) : const Color(0xFFF1F5F9)),
                          _buildAccountTile(
                            icon: Icons.shield_outlined,
                            title: 'Terms & Policies',
                            subtitle: 'Terms of service and privacy policy',
                            onTap: () => context.push('/privacy-policy'),
                            isDark: isDark,
                          ),
                          Divider(height: 1, color: isDark ? const Color(0xFF334155) : const Color(0xFFF1F5F9)),
                          _buildAccountTile(
                            icon: Icons.logout_rounded,
                            title: 'Log out',
                            subtitle: 'Sign out from your Paakan account',
                            isDestructive: true,
                            onTap: () => _showLogoutConfirmation(context, ref, isDark),
                            isDark: isDark,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 30),
                  ],
                ),
              ),
            );
                },
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: _buildBottomNav(context, isDark),
    );
  }

  void _showLogoutConfirmation(BuildContext context, WidgetRef ref, bool isDark) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF1E293B) : Colors.white,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 40,
              height: 4,
              margin: const EdgeInsets.only(bottom: 20),
              decoration: BoxDecoration(
                color: Colors.grey.shade400,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Container(
              width: 56,
              height: 56,
              decoration: const BoxDecoration(
                color: Color(0xFFFFEBEB),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.logout, color: Color(0xFFEF4444), size: 28),
            ),
            const SizedBox(height: 16),
            Text(
              'Log Out',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                color: isDark ? Colors.white : const Color(0xFF0F172A),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Are you sure you want to log out\nfrom your Paakan account?',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14,
                height: 1.5,
                color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
              ),
            ),
            const SizedBox(height: 28),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      side: BorderSide(
                        color: isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0),
                      ),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    onPressed: () => Navigator.pop(ctx),
                    child: Text(
                      'Cancel',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: isDark ? Colors.white70 : const Color(0xFF475569),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFEF4444),
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      elevation: 0,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    onPressed: () async {
                      Navigator.pop(ctx);
                      await ref.read(authServiceProvider).signOut();
                      if (context.mounted) context.go('/login');
                    },
                    child: const Text(
                      'Log Out',
                      style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar(BuildContext context, bool isDark, bool isOnline) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'PAYANO',
                style: TextStyle(
                  color: Color(0xFF2563EB),
                  fontWeight: FontWeight.w900,
                  fontSize: 20,
                  letterSpacing: 2.0,
                ),
              ),
              const SizedBox(height: 2),
              Row(
                children: [
                  Text(
                    'Paakan',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: const Color(0xFFDCFCE7),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 6,
                          height: 6,
                          decoration: const BoxDecoration(
                            color: Color(0xFF10B981),
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 4),
                        const Text(
                          'Online',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF10B981),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
          Row(
            children: [
              IconButton(
                icon: const Icon(Icons.notifications_none_outlined),
                onPressed: () => context.push('/notifications'),
                style: IconButton.styleFrom(
                  backgroundColor: isDark ? const Color(0xFF1E293B) : const Color(0xFFF1F5F9),
                ),
              ),
              const SizedBox(width: 8),
              const CircleAvatar(
                radius: 18,
                backgroundColor: Color(0xFFEFF6FF),
                child: Icon(Icons.person, color: Color(0xFF2563EB), size: 20),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSummaryStat({
    required IconData icon,
    required String value,
    required String label,
    required bool isDark,
  }) {
    return Column(
      children: [
        Icon(icon, color: const Color(0xFF2563EB), size: 22),
        const SizedBox(height: 6),
        Text(
          value,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w800,
            color: isDark ? Colors.white : const Color(0xFF0F172A),
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: TextStyle(
            fontSize: 11,
            color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
          ),
        ),
      ],
    );
  }

  Widget _buildAccountTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    required bool isDark,
    bool isDestructive = false,
    Widget? trailing,
  }) {
    return ListTile(
      onTap: onTap,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: isDestructive
              ? const Color(0xFFFEE2E2)
              : (isDark ? const Color(0xFF334155) : const Color(0xFFEFF6FF)),
          shape: BoxShape.circle,
        ),
        child: Icon(
          icon,
          color: isDestructive ? const Color(0xFFDC2626) : const Color(0xFF2563EB),
          size: 20,
        ),
      ),
      title: Text(
        title,
        style: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w700,
          color: isDestructive
              ? const Color(0xFFDC2626)
              : (isDark ? Colors.white : const Color(0xFF0F172A)),
        ),
      ),
      subtitle: Text(
        subtitle,
        style: TextStyle(
          fontSize: 12,
          color: isDestructive
              ? const Color(0xFFEF4444)
              : (isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B)),
        ),
      ),
      trailing: trailing ??
          Icon(
            Icons.chevron_right_rounded,
            size: 20,
            color: isDestructive ? const Color(0xFFDC2626) : const Color(0xFF94A3B8),
          ),
    );
  }

  Widget _buildBottomNav(BuildContext context, bool isDark) {
    return Container(
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1E293B) : Colors.white,
        border: Border(
          top: BorderSide(
            color: isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0),
            width: 1,
          ),
        ),
      ),
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceAround,
        children: [
          _navItem(context, Icons.home_rounded, 'Home', false, () => context.go('/driver/home')),
          _navItem(context, Icons.two_wheeler_rounded, 'Rides', false, () => context.go('/driver/rides')),
          _navItem(context, Icons.account_balance_wallet_rounded, 'Earnings', false, () => context.go('/driver/earnings')),
          _navItem(context, Icons.person_rounded, 'Profile', true, () {}),
        ],
      ),
    );
  }

  Widget _navItem(BuildContext context, IconData icon, String label, bool active, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: 24,
            color: active ? const Color(0xFF2563EB) : const Color(0xFF94A3B8),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: active ? FontWeight.bold : FontWeight.w500,
              color: active ? const Color(0xFF2563EB) : const Color(0xFF94A3B8),
            ),
          ),
        ],
      ),
    );
  }
}
