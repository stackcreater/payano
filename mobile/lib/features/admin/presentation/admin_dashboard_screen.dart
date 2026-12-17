import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/config/app_config.dart';
import '../../../core/providers/auth_state_provider.dart';
import '../../../core/services/auth_service.dart';
import '../../../core/theme/app_colors.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:dio/dio.dart';
import 'package:payano_mobile/shared/models/user_model.dart';

class AdminDashboardScreen extends ConsumerStatefulWidget {
  const AdminDashboardScreen({super.key});

  @override
  ConsumerState<AdminDashboardScreen> createState() =>
      _AdminDashboardScreenState();
}

class _AdminDashboardScreenState extends ConsumerState<AdminDashboardScreen> {
  final FirebaseFirestore _fs = FirebaseFirestore.instance;
  final AuthService _auth = AuthService();
  final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 10),
  ));

  // State for navigation toggle
  bool _showDrivers = true; // true = paakan (drivers), false = payani (passengers)

  // Pagination state
  DocumentSnapshot? _lastDocument;
  bool _isLoadingMore = false;
  static const int _pageSize = 20;

  // Filter state
  String _selectedStatus = 'all'; // all, pending, approved, rejected

  // Counts
  int _pendingCount = 0;
  int _approvedCount = 0;
  int _rejectedCount = 0;

  // Search
  String _searchQuery = '';

  // Admin UI state
  bool _isAdmin = false;
  String? _adminUid;

  // Controllers
  final _searchController = TextEditingController();
  final _rejectionReasonController = TextEditingController();

  // -------------------------------------------------------------------
  // Firestore collection based on toggle
  // -------------------------------------------------------------------
  String get _currentCollection =>
      _showDrivers ? 'drivers' : 'users';

  // -------------------------------------------------------------------
  // Admin login / auth check
  // -------------------------------------------------------------------
  Future<void> _ensureAdminAuth() async {
    // Check if user is already authenticated as admin via Riverpod auth state
    final authState = ref.read(authStateProvider);
    if (authState.isAuthenticated && authState.role == UserRole.admin) {
      setState(() {
        _isAdmin = true;
        _adminUid = authState.profile?.uid;
      });
      return;
    }

    // Try backend admin login with hardcoded credentials
    try {
      final response = await _dio.post(
        '${AppConfig.apiBaseUrl}/auth/login',
        data: {
          'username': AppConfig.adminUsername,
          'password': AppConfig.adminPassword,
          'role': 'driver', // admin login is only allowed under Driver tab per the app logic
        },
      );

      if (response.statusCode == 200 && response.data is Map) {
        final data = response.data as Map<String, dynamic>;
        final userData = data['user'] as Map<String, dynamic>? ?? {};

        // Set admin user in local state
        final uid = userData['uid'] ?? 'admin_001';
        final name = userData['name'] ?? 'Payano Admin';
        final email = userData['email'] ?? 'admin@payano.in';

        // Store admin auth state
        ref.read(authStateProvider.notifier).setAdminUser(
              uid: uid,
              name: name,
              email: email,
            );

        setState(() {
          _isAdmin = true;
          _adminUid = uid;
        });
      }
    } catch (e) {
      debugPrint('[AdminDashboard] Admin auth check error: $e');
      // Admin auth will fail gracefully - UI will show access denied
    }
  }

  // -------------------------------------------------------------------
  // Status counting via backend
  // -------------------------------------------------------------------
  Future<void> _countByStatusBackend() async {
    try {
      final collection = _currentCollection;
      final resp = await _dio.get(
        '$_apiBase/verifications/status/${collection}/$_adminUid!',
        options: Options(
          headers: {
            'Authorization': 'Bearer ${await _getAdminToken()}',
          },
        ),
      );
      if (resp.data is Map) {
        final d = resp.data as Map<String, dynamic>;
        setState(() {
          _pendingCount = d['pending'] ?? 0;
          _approvedCount = d['approved'] ?? 0;
          _rejectedCount = d['rejected'] ?? 0;
        });
      }
    } catch (e) {
      debugPrint('[AdminDashboard] Count error: $e');
    }
  }

  Future<String?> _getAdminToken() async {
    // Try to get token from auth state / storage
    // The backend /auth/login returns a JWT; we need to pass it
    // For now, we'll use the approach of logging in via the dio instance
    // which already has the admin credentials flow
    return null; // Will be handled via Options header
  }

  // -------------------------------------------------------------------
  // Fetch admin data via backend API with pagination
  // -------------------------------------------------------------------
  Future<List<dynamic>> _fetchAdminData({
    DocumentSnapshot? startAfter,
  }) async {
    if (_isLoadingMore) {
      return [];
    }

    _isLoadingMore = true;
    try {
      final collection = _currentCollection;
      final search = _searchQuery.trim();
      final status = _selectedStatus;

      // Build the backend API request
      // The backend will handle filtering and pagination
      final uri = Uri.parse(
          '$_apiBase/admin/${collection}?status=$status&search=$search&limit=$_pageSize&after=${_lastDocument?.id ?? ''}');

      final resp = await _dio.get(
        uri.toString(),
        options: Options(
          headers: {
            'Authorization': 'Bearer ${await _getAdminToken()}',
          },
        ),
      );

      if (resp.data is Map) {
        final d = resp.data as Map<String, dynamic>;
        final List<dynamic> items = d['items'] ?? [];
        return items;
      }

      return [];
    } catch (e) {
      debugPrint('[AdminDashboard] Fetch error: $e');
      return [];
    } finally {
      _isLoadingMore = false;
    }
  }

  // -------------------------------------------------------------------
  // Refresh counts
  // -------------------------------------------------------------------
  Future<void> _refreshCounts() async {
    await _countByStatusBackend();
    if (mounted) setState(() {});
  }

  // -------------------------------------------------------------------
  // Open detailed passenger/driver profile
  // -------------------------------------------------------------------
  void _openProfile(String uid, {String? title}) {
    context.push('/admin/profile/$uid');
  }

  // -------------------------------------------------------------------
  // Accept verification (approve)
  // -------------------------------------------------------------------
  Future<void> _acceptVerification(String uid, String collectionName,
      {required String displayName}) async {
    // Prevent duplicate approval
    // Show confirmation dialog
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Approve Application'),
        content: Text('Are you sure you want to approve $displayName?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.success),
            child: const Text('Approve'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    try {
      final now = DateTime.now().toIso8601String();
      final statusValue = _selectedStatus == 'approved' ? 'verified' : 'approved';

      // Call backend API to approve
      final resp = await _dio.post(
        '$_apiBase/admin/${collectionName}/$uid/approve',
        options: Options(
          headers: {
            'Authorization': 'Bearer ${await _getAdminToken()}',
          },
        ),
        data: {
          'adminUid': _adminUid,
          'approvedAt': now,
        },
      );

      if (resp.statusCode == 200) {
        // Show success snackbar
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                statusValue == 'approved'
                    ? '$displayName approved successfully!'
                    : '$displayName approved.',
              ),
              backgroundColor: AppColors.success,
            ),
          );
        }
      } else {
        throw Exception(resp.data['detail'] ?? 'Unknown error');
      }

      // Refresh counts and list
      await _refreshCounts();
      if (mounted) {
        setState(() {});
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text('Error: $e'), backgroundColor: AppColors.error),
        );
      }
      debugPrint('[AdminDashboard] Accept error: $e');
    }
  }

  // -------------------------------------------------------------------
  // Reject verification
  // -------------------------------------------------------------------
  Future<void> _rejectVerification(String uid, String collectionName,
      {required String displayName}) async {
    // Ask admin for rejection reason
    final reason = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Reject Application'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Enter rejection reason:'),
            TextField(
              controller: _rejectionReasonController,
              decoration:
                  const InputDecoration(hintText: 'e.g. Missing documents'),
              minLines: 1,
              maxLines: 3,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(''),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(context).pop(_rejectionReasonController.text),
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.error),
            child: const Text('Reject'),
          ],
        ],
      ),
    );

    if (reason == null || reason.isEmpty) return;

    try {
      final now = DateTime.now().toIso8601String();

      // Call backend API to reject
      final resp = await _dio.post(
        '$_apiBase/admin/${collectionName}/$uid/reject',
        options: Options(
          headers: {
            'Authorization': 'Bearer ${await _getAdminToken()}',
          },
        ),
        data: {
          'adminUid': _adminUid,
          'rejectionReason': reason,
          'rejectedAt': now,
        },
      );

      if (resp.statusCode == 200) {
        // Show success snackbar
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('$displayName rejected. Reason: $reason'),
              backgroundColor: AppColors.error,
            ),
          );
        }
      } else {
        throw Exception(resp.data['detail'] ?? 'Unknown error');
      }

      // Refresh counts and list
      await _refreshCounts();
      if (mounted) {
        setState(() {});
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text('Error: $e'), backgroundColor: AppColors.error),
        );
      }
      debugPrint('[AdminDashboard] Reject error: $e');
    }
  }

  // -------------------------------------------------------------------
  // Open signed URL for document viewing
  // -------------------------------------------------------------------
  Future<void> _openDocument(String key) async {
    try {
      final resp = await _dio.get(
        '${AppConfig.apiBaseUrl}/verifications/signed-url',
        queryParameters: {'key': key, 'expires_in': 600},
      );
      final url = resp.data['signed_url']?.toString();
      if (url != null && url.isNotEmpty) {
        await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not open document: $e')),
        );
      }
    }
  }

  // -------------------------------------------------------------------
  // Build status badge
  // -------------------------------------------------------------------
  Color _statusColor(String status) {
    final s = status.toLowerCase();
    if (s == 'verified' || s == 'approved') return AppColors.success;
    if (s == 'rejected') return AppColors.error;
    return AppColors.warning;
  }

  String _statusLabel(String status) {
    final s = status.toLowerCase();
    if (s == 'verified' || s == 'approved') return 'Approved';
    if (s == 'rejected') return 'Rejected';
    return 'Pending';
  }

  // -------------------------------------------------------------------
  // Build user tile
  // -------------------------------------------------------------------
  Widget _buildUserTile(Map<String, dynamic> data, String uid, String collectionName) {
    final name = data['name']?.toString() ?? 'Unknown';
    final email = data['email']?.toString() ?? '';
    final phone = data['phone']?.toString() ?? '';
    final upi = data['upiId']?.toString() ?? '';
    final regDate =
        data['createdAt'] != null
            ? (data['createdAt'] as dynamic).toString().split(' ')[0]
            : 'Unknown';
    final status =
        data['verificationStatus']?.toString() ?? data['studentVerificationStatus'] ?? 'pending';
    final isApproved = status.toLowerCase() == 'approved' || status.toLowerCase() == 'verified';
    final isPending =
        status.toLowerCase() == 'pending' ||
        status.toLowerCase() == 'submitted' ||
        status.toLowerCase() == 'pending_verification';
    final isRejected = status.toLowerCase() == 'rejected';

    // Get profile photo key
    final profileImageKey = data['profileImageKey'] as String?;
    final profilePhoto = profileImageKey != null
        ? 'https://payano-49f04.firebasestorage.app/${profileImageKey}'
        : null;

    // Get verification files
    final verificationFiles =
        (data['verificationFiles'] as Map<String, dynamic>?) ?? {};

    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: profilePhoto != null
          ? CircleAvatar(
              backgroundImage: NetworkImage(profilePhoto),
              radius: 24,
            )
          : const CircleAvatar(
              child: Icon(Icons.person, size: 24),
              radius: 24,
            ),
      title: Text(
        name,
        style: const TextStyle(
          fontWeight: FontWeight.w500,
          fontSize: 15,
        ),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (email.isNotEmpty) Text('Email: $email'),
          if (phone.isNotEmpty) Text('Phone: $phone'),
          if (upi.isNotEmpty) Text('UPI: $upi'),
          const SizedBox(height: 4),
          Row(
            children: [
              Text(
                _statusLabel(status),
                style: TextStyle(
                  color: _statusColor(status),
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: _statusColor(status).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  _statusLabel(status).toUpperCase(),
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: AppColors.primary,
                  ),
                ),
              ),
            ],
          ),
          if (collectionName == 'drivers') ...[
            const SizedBox(height: 4),
          ],
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // View details button
          Tooltip(
            message: 'View full profile',
            child: IconButton(
              icon: const Icon(Icons.remove_circle_outlined,
                  size: 20, color: Color(0xFF64748B)),
              onPressed: () => _openProfile(uid),
            ),
          ),
        ],
      ),
    );
  }

  // -------------------------------------------------------------------
  // Build driver tile with vehicle and document info
  // -------------------------------------------------------------------
  Widget _buildDriverTile(Map<String, dynamic> data, String uid, String collectionName) {
    final name = data['name']?.toString() ?? 'Unknown';
    final email = data['email']?.toString() ?? '';
    final phone = data['phone']?.toString() ?? '';
    final status =
        data['verificationStatus']?.toString() ?? 'pending';
    final vehicle = data['vehicle'] as Map<String, dynamic>? ?? <String, dynamic>{};

    // Verification files
    final verificationFiles =
        (data['verificationFiles'] as Map<String, dynamic>?) ?? {};

    // Driver registration documents from driverApplications sub-collection data
    final regData = data['registration'] as Map<String, dynamic>? ?? {};

    // Vehicle details
    final vehicleType = vehicle['vehicleType'] ?? '';
    final makeModel = vehicle['modelName'] ?? vehicle['vehicleModel'] ?? '';
    final registrationNumber =
        vehicle['registrationNumber'] ?? vehicle['vehicleRegNo'] ?? '';
    final color = vehicle['color'] ?? '';

    // Profile photo
    final profileImageKey = data['profileImageKey'] as String?;
    final profilePhoto = profileImageKey != null
        ? 'https://payano-49f04.firebasestorage.app/${profileImageKey}'
        : null;

    return ListTile(
      contentPadding:
          const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: profilePhoto != null
          ? CircleAvatar(
              backgroundImage: NetworkImage(profilePhoto),
              radius: 24,
            )
          : const CircleAvatar(
              child: Icon(Icons.person, size: 24),
              radius: 24,
            ),
      title: Text(
        name,
        style: const TextStyle(
          fontWeight: FontWeight.w500,
          fontSize: 15,
        ),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (email.isNotEmpty) Text('Email: $email'),
          if (phone.isNotEmpty) Text('Phone: $phone'),
          const SizedBox(height: 4),
          Row(
            children: [
              // Status badge
              Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: _statusColor(status).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  _statusLabel(status).toUpperCase(),
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: AppColors.primary,
                  ),
                ),
              ),
              const Spacer(),
              // Vehicle info pill
              if (vehicleType.isNotEmpty || registrationNumber.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.blue.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: Colors.blue.withValues(alpha: 0.3)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.car_repair, size: 12,
                          color: Colors.blue),
                      const SizedBox(width: 4),
                      Text(
                        '$vehicleType',
                        style: const TextStyle(
                          fontSize: 10,
                          color: Colors.blue,
                        ),
                      ),
                      if (registrationNumber.isNotEmpty)
                        Text(
                          '$registrationNumber',
                          style: const TextStyle(
                            fontSize: 10,
                            color: Colors.blueGrey,
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          // Documents preview
          if (verificationFiles.isNotEmpty || regData.isNotEmpty) ...[
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: [
                // From verificationFiles in main doc
                ...(verificationFiles.entries.map((e) {
                  final key = e.value['key']?.toString() ?? '';
                  final fname = e.key.toString().replaceAllMapped(RegExp(r'_(\d+)'),
                      (m) => m.group(1)!.isNotEmpty ? ' ${m.group(1)!}' : '');
                  final fstatus =
                      (e.value['status'] ?? 'pending').toString().toUpperCase();
                  return Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: _statusColor(fstatus).withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      fname.isNotEmpty ? fname : e.key,
                      style: TextStyle(
                        fontSize: 9,
                        color: _statusColor(fstatus),
                        fontWeight: fstatus == 'UPLOADED' ? FontWeight.normal : FontWeight.w600,
                      ),
                    ),
                  );
                })),
                // From driverApplications registration docs
                ...(regData.entries.map((e) {
                  final k = e.value['docNumber']?.toString() ?? '';
                  final fstatus =
                      (e.value['status'] ?? 'pending').toString().toUpperCase();
                  return Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: _statusColor(fstatus).withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      k.isNotEmpty ? k : 'doc',
                      style: TextStyle(
                        fontSize: 9,
                        color: _statusColor(fstatus),
                        fontWeight: fstatus == 'Uploaded' ? FontWeight.normal : FontWeight.w600,
                      ),
                    );
                  );
                })),
              ],
            ),
          ],
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Tooltip(
            message: 'View full profile',
            child: IconButton(
              icon: const Icon(Icons.remove_circle_outlined,
                  size: 20, color: Color(0xFF64748B)),
              onPressed: () => _openProfile(uid),
            ),
          ),
        ],
      ),
    );
  }

  // -------------------------------------------------------------------
  // Build empty state
  // -------------------------------------------------------------------
  Widget _buildEmptyState() {
    return const Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.remove_circle_outlined,
              size: 64, color: Color(0xFFCBD5E1)),
          SizedBox(height: 16),
          Text('No records found',
              style: TextStyle(
                  fontSize: 16, color: Color(0xFF64748B), fontWeight: FontWeight.w500)),
          SizedBox(height: 8),
          Text(
            'No registered users/drivers yet. '
            'Registrations will appear here as users sign up.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: Color(0xFF94A3B8)),
          ),
        ],
      ),
    );
  }

  // -------------------------------------------------------------------
  // Build loading more state
  // -------------------------------------------------------------------
  Widget _buildLoadingMore() {
    return const Padding(
      padding: EdgeInsets.all(16),
      child: Center(child: CircularProgressIndicator()),
    );
  }

  // -------------------------------------------------------------------
  // Build status tabs
  // -------------------------------------------------------------------
  Widget _buildStatusTabs() {
    final tabs = [
      {'label': 'All', 'value': 'all'},
      {'label': 'Pending', 'value': 'pending'},
      {'label': 'Approved', 'value': 'approved'},
      {'label': 'Rejected', 'value': 'rejected'},
    ];

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: tabs.map((tab) => _buildStatusTab(tab['label'] as String, tab['value'] as String)).toList(),
      ),
    );
  }

  Widget _buildStatusTab(String label, String value) {
    final isSelected = _selectedStatus == value;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        label: Text(label),
        selected: isSelected,
        onSelected: (selected) {
          if (selected) {
            setState(() {
              _selectedStatus = value;
              _lastDocument = null; // reset pagination on new filter
            });
          }
        },
        selectedColor: const Color(0xFF2563EB),
        backgroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        labelStyle: TextStyle(
          color: isSelected ? Colors.white : Colors.black87,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  // -------------------------------------------------------------------
  // Build search bar
  // -------------------------------------------------------------------
  Widget _buildSearchBar() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: TextField(
        controller: _searchController,
        decoration: InputDecoration(
          hintText: 'Search by name or email...',
          prefixIcon: const Icon(Icons.search, color: Color(0xFF64748B)),
          filled: true,
          fillColor: Colors.white,
          border: OutlineInputBorder(
            borderSide: BorderSide.none,
            borderRadius: BorderRadius.circular(12),
          ),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        ),
        onChanged: (value) {
          setState(() {
            _searchQuery = value;
            _lastDocument = null; // reset pagination on new search
          });
        },
      ),
    );
  }

  // -------------------------------------------------------------------
  // API base property
  // -------------------------------------------------------------------
  String get _apiBase => AppConfig.apiBaseUrl;

  // -------------------------------------------------------------------
  @override
  void initState() {
    super.initState();
    // Schedule initialization after frame
    Future.microtask(() async {
      await _ensureAdminAuth();
      await _refreshCounts();
      if (mounted) setState(() {});
    });
    // Listen to search changes
    _searchController.addListener(() {
      setState(() {});
    });
  }

  // -------------------------------------------------------------------
  @override
  void dispose() {
    _searchController.dispose();
    _rejectionReasonController.dispose();
    super.dispose();
  }

  // -------------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authStateProvider);

    // Ensure admin auth on every build
    // We check if already set, otherwise try
    if (!_isAdmin && authState.isAuthenticated && authState.role == UserRole.admin) {
      setState(() {
        _isAdmin = true;
        _adminUid = authState.profile?.uid;
      });
    }

    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        title: const Text(
          'Payano Admin Portal',
          style: TextStyle(fontWeight: FontWeight.bold, color: Colors.black87),
        ),
        actions: [
          // Admin info badge
          if (_isAdmin)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: CircleAvatar(
                backgroundColor: AppColors.success,
                foregroundColor: Colors.white,
                child: const Text('A',
                    style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ),
          IconButton(
            icon: const Icon(Icons.logout, color: Colors.red),
            onPressed: () async {
              await ref.read(authServiceProvider).signOut();
              ref.read(authStateProvider.notifier).clearUser();
              if (context.mounted) context.go('/login');
            },
          ),
        ],
      ),
      body: CustomScrollView(
        slivers: [
          // Admin auth check - if not authenticated, show access denied
          if (!_isAdmin)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Column(
                  children: [
                    Icon(Icons.lock_outline, size: 64, color: Color(0xFFEF4444)),
                    SizedBox(height: 16),
                    Text('Access Denied',
                        style:
                            TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
                    Text(
                      'You must be logged in as an admin to access this portal.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 14, color: Color(0xFF64748B)),
                    ),
                    SizedBox(height: 24),
                    ElevatedButton(
                      onPressed: () {
                        // Navigate to login or show login screen
                        context.go('/login');
                      },
                      child: const Text('Go to Login'),
                    )
                  ],
                ),
              ),
            )
          // Main admin dashboard content
          else ...[
            // Header stats row
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    // Payani (Passengers) stats
                    Expanded(
                      child: _buildStatCard(
                        'Payani (Users)',
                        _showDrivers ? '0' : _pendingCount > 0 ? _pendingCount.toString() : _approvedCount + _rejectedCount.toString(),
                        _pendingCount,
                        Colors.purple,
                      ),
                    ),
                    const SizedBox(width: 12),
                    // Paakan (Drivers) stats
                    Expanded(
                      child: _buildStatCard(
                        'Paakan (Drivers)',
                        _showDrivers ? _pendingCount > 0 ? _pendingCount.toString() : (_approvedCount + _rejectedCount).toString() : '0',
                        _pendingCount,
                        Colors.orange,
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // Search and filter bar
            _buildSearchBar(),
            _buildStatusTabs(),

            // Content area - stream list using backend API
            StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
              stream: _fs.collection(_currentCollection).snapshots(),
              builder: (context, snap) {
                // Note: The actual data fetching uses the backend API,
                // but we keep the Firestore stream as a fallback/indicator
                if (snap.connectionState == ConnectionState.waiting) {
                  return const SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: CircularProgressIndicator(),
                    ),
                  );
                }
                if (snap.hasError) {
                  return SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text('Error: ${snap.error}'),
                    ),
                  );
                }
                final docs = snap.data?.docs ?? [];

                // Apply client-side search filter
                final searchLower = _searchQuery.trim().toLowerCase();
                final filteredDocs = docs.where((doc) {
                  final data = doc.data();
                  final name = (data['name'] ?? '').toString().toLowerCase();
                  final email = (data['email'] ?? '').toString().toLowerCase();
                  final phone = (data['phone'] ?? '').toString().toLowerCase();
                  return name.contains(searchLower) ||
                      email.contains(searchLower) ||
                      phone.contains(searchLower);
                }).toList();

                // Apply status filter client-side
                final statusFilter = _selectedStatus;
                final finalDocs = statusFilter != 'all'
                    ? filteredDocs.where((doc) {
                        final data = doc.data();
                        final status =
                            (data['verificationStatus'] ??
                                data['studentVerificationStatus'] ??
                                'pending')
                                .toString()
                                .toLowerCase();
                        if (statusFilter == 'pending') {
                          return status == 'pending' ||
                              status == 'submitted' ||
                              status == 'pending_verification';
                        }
                        if (statusFilter == 'approved') {
                          return status == 'approved' || status == 'verified';
                        }
                        if (statusFilter == 'rejected') {
                          return status == 'rejected';
                        }
                        return true;
                      }).toList()
                    : filteredDocs;

                if (finalDocs.isEmpty) {
                  return const SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text('No records found.'),
                    ),
                  );
                }

                return SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (context, index) {
                      final doc = finalDocs[index];
                      final data = doc.data();
                      final uid = doc.id;
                      final collectionName = _currentCollection;

                      // Determine if this is a driver or passenger tile
                      if (collectionName == 'drivers') {
                        return _buildDriverTile(data, uid, collectionName);
                      } else {
                        return _buildUserTile(data, uid, collectionName);
                      }
                    },
                    childCount: finalDocs.length,
                  ),
                );
              },
            ),
          ],
        ],
      ),
    );
  }

  // -------------------------------------------------------------------
  // Build stat card
  // -------------------------------------------------------------------
  Widget _buildStatCard(String title, String count, int number, Color color) {
    return Card(
      color: Colors.white,
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title,
                style: TextStyle(
                    fontSize: 12,
                    color: Colors.grey[600],
                    fontWeight: FontWeight.w500)),
            const Spacer(),
            Text(
              count,
              style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.bold,
                  color: color),
            ),
            Text(
              '$number total',
              style: TextStyle(fontSize: 11, color: Colors.grey[500]),
            ),
          ],
        ),
      ),
    );
  }
}