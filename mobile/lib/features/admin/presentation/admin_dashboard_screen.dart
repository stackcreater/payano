import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/config/app_config.dart';
import '../../../core/providers/auth_state_provider.dart';
import '../../../core/services/auth_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../shared/models/user_model.dart';

class AdminDashboardScreen extends ConsumerStatefulWidget {
  const AdminDashboardScreen({super.key});

  @override
  ConsumerState<AdminDashboardScreen> createState() =>
      _AdminDashboardScreenState();
}

class _AdminDashboardScreenState extends ConsumerState<AdminDashboardScreen> {
  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 30),
      receiveTimeout: const Duration(seconds: 30),
    ),
  );
  final FlutterSecureStorage _storage = const FlutterSecureStorage();

  bool _showDrivers = true; // true = paakan, false = payani
  bool _isLoading = true;
  String? _errorMessage;
  List<Map<String, dynamic>> _items = [];
  int? _totalDrivers;
  int? _totalPassengers;
  String _selectedStatus = 'all';
  String _searchQuery = '';
  int _pageSize = 20;
  final _searchCtrl = TextEditingController();
  Timer? _liveRefreshTimer;

  @override
  void initState() {
    super.initState();
    Future.microtask(_loadAll);
    _liveRefreshTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted && !_isLoading) {
        _loadAll(silent: true);
      }
    });
  }

  @override
  void dispose() {
    _liveRefreshTimer?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<Map<String, String>> _adminHeaders() async {
    final token = await _storage.read(key: 'jwt_token');
    if (token != null && token.isNotEmpty && !token.startsWith('payano_jwt_')) {
      return {'Authorization': 'Bearer $token'};
    }
    return {};
  }

  Future<void> _loadAll({bool silent = false}) async {
    await Future.wait([
      _loadItems(silent: silent),
      _loadOtherCollectionCount(),
    ]);
  }

  Future<void> _loadOtherCollectionCount() async {
    try {
      final headers = await _adminHeaders();
      if (headers.isEmpty) return;
      final endpoint = _showDrivers ? '/api/admin/passengers' : '/api/admin/drivers';
      final resp = await _dio.get(
        '${AppConfig.apiBaseUrl}$endpoint',
        options: Options(headers: headers),
      );
      if (resp.statusCode == 200 && resp.data is Map && mounted) {
        final cnt = (resp.data['total'] as num?)?.toInt() ?? 0;
        setState(() {
          if (_showDrivers) {
            _totalPassengers = cnt;
          } else {
            _totalDrivers = cnt;
          }
        });
      }
    } catch (_) {}
  }

  Future<void> _loadItems({bool silent = false}) async {
    if (!mounted) return;
    if (!silent) {
      setState(() {
        _isLoading = true;
        _errorMessage = null;
      });
    }

    final collection = _showDrivers ? 'paakan' : 'payani';
    final primaryEndpoint = _showDrivers ? '/api/admin/drivers' : '/api/admin/passengers';
    final listKey = _showDrivers ? 'drivers' : 'passengers';
    try {
      final headers = await _adminHeaders();
      if (headers.isEmpty) {
        throw Exception('Admin session token missing. Please log out and sign in again.');
      }
      Response<dynamic> resp;
      try {
        resp = await _dio.get(
          '${AppConfig.apiBaseUrl}$primaryEndpoint',
          options: Options(headers: headers),
        );
      } on DioException catch (e) {
        if (e.response?.statusCode == 404) {
          resp = await _dio.get(
            '${AppConfig.apiBaseUrl}/admin/$collection/list',
            options: Options(headers: headers),
          );
        } else {
          rethrow;
        }
      }

      if (resp.statusCode == 200 && resp.data is Map) {
        final rawItems = resp.data[listKey] ?? resp.data['items'];
        if (rawItems is List) {
          final rawList = rawItems
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
          if (!mounted) return;
          setState(() {
            _items = rawList;
            _errorMessage = null;
            if (_showDrivers) {
              _totalDrivers = rawList.length;
            } else {
              _totalPassengers = rawList.length;
            }
            _isLoading = false;
          });
          return;
        }
      }
      throw Exception('Unexpected server response (${resp.statusCode}).');
    } on DioException catch (e) {
      final code = e.response?.statusCode;
      final detail = (e.response?.data is Map) ? e.response?.data['detail'] : null;
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = code == 404
            ? 'HTTP 404: Admin list endpoint not deployed on ${AppConfig.apiBaseUrl} yet. Please deploy the latest backend to Render.'
            : (detail != null
                ? 'HTTP $code: $detail'
                : 'Connection error: Failed to load $collection list (${e.message}).');
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _updateStatus({
    required String collection,
    required String uid,
    required String status,
    String? rejectionReason,
  }) async {
    try {
      final headers = await _adminHeaders();
      if (headers.isEmpty) {
        throw Exception('Admin session token missing. Please log in again.');
      }
      if (status == 'verified') {
        await _dio.post(
          '${AppConfig.apiBaseUrl}/admin/$collection/$uid/approve',
          options: Options(headers: headers),
        );
      } else if (status == 'pending') {
        await _dio.post(
          '${AppConfig.apiBaseUrl}/admin/$collection/$uid/pending',
          options: Options(headers: headers),
        );
      } else {
        final reason = (rejectionReason ?? '').trim().isNotEmpty
            ? rejectionReason!.trim()
            : 'Rejected by admin. Please re-upload clear documents.';
        await _dio.post(
          '${AppConfig.apiBaseUrl}/admin/$collection/$uid/reject',
          data: {'rejectionReason': reason},
          options: Options(headers: headers),
        );
      }

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            status == 'verified'
                ? 'Approved successfully!'
                : (status == 'pending' ? 'Marked as pending.' : 'Rejected successfully.'),
          ),
          backgroundColor: status == 'verified'
              ? AppColors.success
              : (status == 'pending' ? Colors.orange : AppColors.error),
        ),
      );
      await _loadItems();
    } on DioException catch (e) {
      final detail = (e.response?.data is Map) ? e.response?.data['detail'] : e.message;
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Error (${e.response?.statusCode ?? 'network'}): $detail'),
          backgroundColor: AppColors.error,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error: $e'), backgroundColor: AppColors.error),
      );
    }
  }

  Future<void> _promptReject({required String collection, required String uid}) async {
    final ctrl = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Reject Verification'),
        content: TextField(
          controller: ctrl,
          maxLines: 3,
          decoration: const InputDecoration(
            labelText: 'Rejection Reason',
            hintText: 'e.g. Blurry driving licence photo',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.error),
            onPressed: () => Navigator.pop(
              ctx,
              ctrl.text.trim().isEmpty
                  ? 'Rejected by admin. Please re-upload clear documents.'
                  : ctrl.text.trim(),
            ),
            child: const Text('Reject', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (reason != null) {
      await _updateStatus(
        collection: collection,
        uid: uid,
        status: 'rejected',
        rejectionReason: reason,
      );
    }
  }

  Future<void> _openDocument(String key, {String title = 'Document Preview'}) async {
    try {
      final headers = await _adminHeaders();
      final resp = await _dio.get(
        '${AppConfig.apiBaseUrl}/api/documents/signed-url',
        queryParameters: {'key': key, 'expires_in': 600},
        options: Options(headers: headers),
      );
      final url = resp.data['signed_url']?.toString();
      if (url == null || url.isEmpty) {
        throw Exception('Signed URL missing.');
      }
      final isPdf = key.toLowerCase().endsWith('.pdf');
      if (!isPdf && mounted) {
        showDialog(
          context: context,
          builder: (ctx) => Dialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.bold))),
                      IconButton(
                        icon: const Icon(Icons.open_in_new, size: 20),
                        onPressed: () => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication),
                      ),
                      IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(ctx)),
                    ],
                  ),
                ),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 420),
                  child: Image.network(
                    url,
                    fit: BoxFit.contain,
                    errorBuilder: (_, __, ___) => const Padding(
                      padding: EdgeInsets.all(24),
                      child: Text('Could not render image. Tap open icon above.'),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
            ),
          ),
        );
      } else {
        await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not open document: $e')),
      );
    }
  }

  void _showUserDetails(Map<String, dynamic> data, String collection) {
    final uid = (data['uid'] ?? data['userId'] ?? '').toString();
    final name = data['name']?.toString() ?? 'Unknown';
    final email = data['email']?.toString() ?? '';
    final phone = data['phone']?.toString() ?? '';
    final upi = data['upiId']?.toString() ?? '';
    final created = data['createdAt']?.toString() ?? '';
    final vehicle = data['vehicle'] is Map ? Map<String, dynamic>.from(data['vehicle'] as Map) : <String, dynamic>{};
    final files = data['verificationFiles'] is Map
        ? Map<String, dynamic>.from(data['verificationFiles'] as Map)
        : <String, dynamic>{};

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.72,
        maxChildSize: 0.92,
        builder: (_, ctrl) => ListView(
          controller: ctrl,
          padding: const EdgeInsets.all(20),
          children: [
            Text(name, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            Text('UID: $uid', style: const TextStyle(fontSize: 12, color: Color(0xFF64748B))),
            const Divider(height: 20),
            if (phone.isNotEmpty) _infoRow('Phone', phone),
            if (email.isNotEmpty) _infoRow('Email', email),
            if (upi.isNotEmpty) _infoRow('UPI ID', upi),
            if (created.isNotEmpty) _infoRow('Registered', created),
            if (vehicle.isNotEmpty) ...[
              const SizedBox(height: 10),
              const Text('Vehicle Details', style: TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              _infoRow('Type', (vehicle['vehicleType'] ?? '').toString()),
              _infoRow('Model', (vehicle['modelName'] ?? vehicle['makeModel'] ?? '').toString()),
              _infoRow('Reg No', (vehicle['registrationNumber'] ?? '').toString()),
            ],
            const SizedBox(height: 12),
            const Text('Uploaded Documents (Upstash Blob)', style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            if (files.isEmpty)
              const Text('No documents uploaded yet.', style: TextStyle(color: Color(0xFF64748B), fontSize: 13))
            else
              ...files.entries.map((e) {
                final meta = e.value is Map ? Map<String, dynamic>.from(e.value as Map) : <String, dynamic>{};
                final key = (meta['key'] ?? meta['blobUrl'])?.toString() ?? '';
                final status = (meta['uploadStatus'] ?? 'UPLOADED').toString();
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.description_outlined, color: Color(0xFF2563EB)),
                  title: Text(e.key),
                  subtitle: Text('${meta['fileName'] ?? key} • $status', maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: TextButton(
                    onPressed: key.isNotEmpty ? () => _openDocument(key, title: e.key) : null,
                    child: const Text('View'),
                  ),
                );
              }),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () {
                      Navigator.pop(ctx);
                      _updateStatus(collection: collection, uid: uid, status: 'pending');
                    },
                    child: const Text('Mark Pending'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(side: const BorderSide(color: AppColors.error)),
                    onPressed: () {
                      Navigator.pop(ctx);
                      _promptReject(collection: collection, uid: uid);
                    },
                    child: const Text('Reject', style: TextStyle(color: AppColors.error)),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(backgroundColor: AppColors.success),
                    onPressed: () {
                      Navigator.pop(ctx);
                      _updateStatus(collection: collection, uid: uid, status: 'verified');
                    },
                    child: const Text('Approve', style: TextStyle(color: Colors.white)),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _infoRow(String label, String val) {
    if (val.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          SizedBox(width: 90, child: Text('$label:', style: const TextStyle(color: Color(0xFF64748B), fontSize: 13))),
          Expanded(child: Text(val, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500))),
        ],
      ),
    );
  }

  String _normStatus(Map<String, dynamic> d) {
    final raw = (d['verificationStatus'] ?? d['studentVerificationStatus'] ?? 'not_submitted')
        .toString()
        .toLowerCase();
    if (raw == 'approved' || raw == 'verified') return 'verified';
    if (raw == 'pending' || raw == 'submitted' || raw == 'pending_verification') return 'pending';
    if (raw == 'rejected') return 'rejected';
    return 'not_submitted';
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authStateProvider);
    if (!authState.isAuthenticated || authState.role != UserRole.admin) {
      return Scaffold(
        backgroundColor: const Color(0xFFF8FAFC),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.lock_outline, size: 56, color: Color(0xFFEF4444)),
                const SizedBox(height: 12),
                const Text('Access Denied', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                const Text('Sign in as admin to manage Payani and Paakan verifications.',
                    textAlign: TextAlign.center, style: TextStyle(color: Color(0xFF64748B))),
                const SizedBox(height: 16),
                ElevatedButton(onPressed: () => context.go('/login'), child: const Text('Go to Login')),
              ],
            ),
          ),
        ),
      );
    }

    final collection = _showDrivers ? 'paakan' : 'payani';
    final hasError = _errorMessage != null;
    final pendingCount = hasError ? null : _items.where((d) => _normStatus(d) == 'pending').length;
    final approvedCount = hasError ? null : _items.where((d) => _normStatus(d) == 'verified').length;
    final rejectedCount = hasError ? null : _items.where((d) => _normStatus(d) == 'rejected').length;

    final filtered = _items.where((d) {
      final norm = _normStatus(d);
      if (_selectedStatus != 'all' && norm != _selectedStatus) return false;
      if (_searchQuery.isNotEmpty) {
        final hay = '${d['name'] ?? ''} ${d['phone'] ?? ''} ${d['email'] ?? ''} ${d['uid'] ?? ''}'.toLowerCase();
        if (!hay.contains(_searchQuery)) return false;
      }
      return true;
    }).toList();

    final visible = filtered.take(_pageSize).toList();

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
          IconButton(
            icon: const Icon(Icons.refresh, color: Color(0xFF2563EB)),
            onPressed: _loadAll,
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
      body: Column(
        children: [
          // Summary counts row
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
            child: Row(
              children: [
                _statChip('Drivers', _totalDrivers?.toString() ?? '-', const Color(0xFF2563EB)),
                const SizedBox(width: 6),
                _statChip('Payani', _totalPassengers?.toString() ?? '-', const Color(0xFF7C3AED)),
                const SizedBox(width: 6),
                _statChip('Pending', pendingCount?.toString() ?? '-', Colors.orange),
                const SizedBox(width: 6),
                _statChip('Approved', approvedCount?.toString() ?? '-', Colors.green),
                const SizedBox(width: 6),
                _statChip('Rejected', rejectedCount?.toString() ?? '-', Colors.red),
              ],
            ),
          ),

          // Role Toggle: paakan (Drivers) / payani (Passengers)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: ElevatedButton(
                    onPressed: () {
                      setState(() => _showDrivers = true);
                      _loadItems();
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _showDrivers ? const Color(0xFF2563EB) : Colors.white,
                      foregroundColor: _showDrivers ? Colors.white : Colors.black87,
                      elevation: 0,
                    ),
                    child: const Text('paakan (Drivers)'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ElevatedButton(
                    onPressed: () {
                      setState(() => _showDrivers = false);
                      _loadItems();
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: !_showDrivers ? const Color(0xFF2563EB) : Colors.white,
                      foregroundColor: !_showDrivers ? Colors.white : Colors.black87,
                      elevation: 0,
                    ),
                    child: const Text('payani (Users)'),
                  ),
                ),
              ],
            ),
          ),

          // Search + Status filter
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: TextField(
              controller: _searchCtrl,
              decoration: InputDecoration(
                hintText: 'Search by name, phone, email, or UID...',
                prefixIcon: const Icon(Icons.search, size: 20),
                filled: true,
                fillColor: Colors.white,
                isDense: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                ),
              ),
              onChanged: (v) => setState(() => _searchQuery = v.trim().toLowerCase()),
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Row(
              children: ['all', 'pending', 'verified', 'rejected'].map((s) {
                final sel = _selectedStatus == s;
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(s.toUpperCase(), style: const TextStyle(fontSize: 11)),
                    selected: sel,
                    selectedColor: const Color(0xFF2563EB),
                    labelStyle: TextStyle(color: sel ? Colors.white : Colors.black87),
                    onSelected: (_) => setState(() => _selectedStatus = s),
                  ),
                );
              }).toList(),
            ),
          ),

          // Server-backed list from FastAPI (/admin/{collection}/list)
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _errorMessage != null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.error_outline, color: AppColors.error, size: 42),
                              const SizedBox(height: 8),
                              Text(_errorMessage!, textAlign: TextAlign.center),
                              const SizedBox(height: 12),
                              ElevatedButton(onPressed: _loadItems, child: const Text('Retry')),
                            ],
                          ),
                        ),
                      )
                    : visible.isEmpty
                        ? Center(
                            child: Text(
                              _items.isEmpty
                                  ? (_showDrivers
                                      ? 'No registered drivers yet'
                                      : 'No registered passengers yet')
                                  : 'No matching records found.',
                            ),
                          )
                        : RefreshIndicator(
                            onRefresh: _loadAll,
                            child: ListView.builder(
                              padding: const EdgeInsets.all(16),
                              itemCount: visible.length + (filtered.length > visible.length ? 1 : 0),
                              itemBuilder: (context, i) {
                                if (i == visible.length) {
                                  return Padding(
                                    padding: const EdgeInsets.symmetric(vertical: 8),
                                    child: OutlinedButton(
                                      onPressed: () => setState(() => _pageSize += 20),
                                      child: Text('Load more (${filtered.length - visible.length} remaining)'),
                                    ),
                                  );
                                }

                                final data = visible[i];
                                final uid = (data['uid'] ?? data['userId'] ?? '').toString();
                                final name = data['name']?.toString() ?? 'Unknown';
                                final phone = data['phone']?.toString() ?? '';
                                final email = data['email']?.toString() ?? '';
                                final upi = data['upiId']?.toString() ?? '';
                                final status = (data['verificationStatus'] ??
                                        data['studentVerificationStatus'] ??
                                        'pending')
                                    .toString();
                                final files = data['verificationFiles'] is Map
                                    ? Map<String, dynamic>.from(data['verificationFiles'] as Map)
                                    : <String, dynamic>{};

                                return InkWell(
                                  onTap: () => _showUserDetails(data, collection),
                                  borderRadius: BorderRadius.circular(14),
                                  child: Container(
                                    margin: const EdgeInsets.only(bottom: 12),
                                    padding: const EdgeInsets.all(16),
                                    decoration: BoxDecoration(
                                      color: Colors.white,
                                      borderRadius: BorderRadius.circular(14),
                                      border: Border.all(color: const Color(0xFFE2E8F0)),
                                    ),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                          children: [
                                            Expanded(
                                              child: Text(name,
                                                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                                            ),
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                              decoration: BoxDecoration(
                                                color: (status == 'verified' || status == 'approved'
                                                        ? Colors.green
                                                        : (status == 'rejected' ? Colors.red : Colors.orange))
                                                    .withValues(alpha: 0.12),
                                                borderRadius: BorderRadius.circular(8),
                                              ),
                                              child: Text(
                                                status.toUpperCase(),
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w700,
                                                  color: status == 'verified' || status == 'approved'
                                                      ? Colors.green
                                                      : (status == 'rejected' ? Colors.red : Colors.orange),
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                        if (phone.isNotEmpty)
                                          Text('Phone: $phone', style: const TextStyle(fontSize: 13, color: Color(0xFF64748B))),
                                        if (email.isNotEmpty)
                                          Text('Email: $email', style: const TextStyle(fontSize: 13, color: Color(0xFF64748B))),
                                        if (upi.isNotEmpty)
                                          Text('UPI ID: $upi',
                                              style: const TextStyle(
                                                  fontSize: 13, fontWeight: FontWeight.w600, color: Color(0xFF2563EB))),
                                        if (files.isNotEmpty) ...[
                                          const SizedBox(height: 8),
                                          Wrap(
                                            spacing: 6,
                                            runSpacing: 6,
                                            children: files.entries.map((e) {
                                              final key = (e.value is Map)
                                                  ? (e.value['key'] ?? e.value['blobUrl'])?.toString()
                                                  : null;
                                              return ActionChip(
                                                avatar: const Icon(Icons.description_outlined, size: 16),
                                                label: Text(e.key, style: const TextStyle(fontSize: 12)),
                                                onPressed: key != null && key.isNotEmpty
                                                    ? () => _openDocument(key, title: e.key)
                                                    : null,
                                              );
                                            }).toList(),
                                          ),
                                        ],
                                        const SizedBox(height: 12),
                                        Row(
                                          children: [
                                            Expanded(
                                              child: OutlinedButton(
                                                onPressed: uid.isEmpty
                                                    ? null
                                                    : () => _promptReject(collection: collection, uid: uid),
                                                style: OutlinedButton.styleFrom(
                                                    side: const BorderSide(color: AppColors.error)),
                                                child: const Text('Reject', style: TextStyle(color: AppColors.error)),
                                              ),
                                            ),
                                            const SizedBox(width: 12),
                                            Expanded(
                                              child: ElevatedButton(
                                                onPressed: uid.isEmpty
                                                    ? null
                                                    : () => _updateStatus(
                                                          collection: collection,
                                                          uid: uid,
                                                          status: 'verified',
                                                        ),
                                                style: ElevatedButton.styleFrom(backgroundColor: AppColors.success),
                                                child: const Text('Approve', style: TextStyle(color: Colors.white)),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
          ),
        ],
      ),
    );
  }

  Widget _statChip(String label, String value, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0xFFE2E8F0)),
        ),
        child: Column(
          children: [
            Text(value, style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: color)),
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 10, color: Color(0xFF64748B))),
          ],
        ),
      ),
    );
  }
}
