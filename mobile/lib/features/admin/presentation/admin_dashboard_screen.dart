import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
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
  final FirebaseFirestore _fs = FirebaseFirestore.instance;
  bool _showDrivers = true; // true = paakan, false = payani
  String _selectedStatus = 'all';
  String _searchQuery = '';
  final _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _updateStatus({
    required String collection,
    required String uid,
    required String status,
  }) async {
    try {
      await _fs.collection(collection).doc(uid).set({
        'verificationStatus': status,
        'studentVerificationStatus': status == 'verified' ? 'verified' : status,
        'rejectionReason': status == 'rejected' ? 'Rejected by admin. Please re-upload clear documents.' : '',
        'updatedAt': DateTime.now().toIso8601String(),
      }, SetOptions(merge: true));

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            status == 'verified' ? 'Approved successfully!' : 'Rejected successfully.',
          ),
          backgroundColor: status == 'verified' ? AppColors.success : AppColors.error,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error: $e'), backgroundColor: AppColors.error),
      );
    }
  }

  Future<void> _openDocument(String key) async {
    try {
      final resp = await Dio().get(
        '${AppConfig.apiBaseUrl}/verifications/signed-url',
        queryParameters: {'key': key, 'expires_in': 600},
      );
      final url = resp.data['signed_url']?.toString();
      if (url != null && url.isNotEmpty) {
        await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not open document: $e')),
      );
    }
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
          // Role Toggle: paakan (Drivers) / payani (Passengers)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: ElevatedButton(
                    onPressed: () => setState(() => _showDrivers = true),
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
                    onPressed: () => setState(() => _showDrivers = false),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: !_showDrivers ? const Color(0xFF2563EB) : Colors.white,
                      foregroundColor: !_showDrivers ? Colors.white : Colors.black87,
                      elevation: 0,
                    ),
                    child: const Text('payani (Passengers)'),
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
                hintText: 'Search by name, phone, or email...',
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

          // Live list from paakan / payani
          Expanded(
            child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
              stream: _fs.collection(collection).snapshots(),
              builder: (context, snap) {
                if (snap.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snap.hasError) {
                  return Center(child: Text('Error: ${snap.error}'));
                }
                final allDocs = snap.data?.docs ?? [];
                final filtered = allDocs.where((doc) {
                  final d = doc.data();
                  final rawStatus = (d['verificationStatus'] ?? d['studentVerificationStatus'] ?? 'not_submitted')
                      .toString()
                      .toLowerCase();
                  final normalized = rawStatus == 'approved' ? 'verified' : rawStatus;
                  if (_selectedStatus != 'all' && normalized != _selectedStatus) return false;
                  if (_searchQuery.isNotEmpty) {
                    final hay = '${d['name'] ?? ''} ${d['phone'] ?? ''} ${d['email'] ?? ''}'.toLowerCase();
                    if (!hay.contains(_searchQuery)) return false;
                  }
                  return true;
                }).toList();

                if (filtered.isEmpty) {
                  return Center(
                    child: Text('No $collection records found (${allDocs.length} total).'),
                  );
                }

                return ListView.builder(
                  padding: const EdgeInsets.all(16),
                  itemCount: filtered.length,
                  itemBuilder: (context, i) {
                    final doc = filtered[i];
                    final data = doc.data();
                    final uid = doc.id;
                    final name = data['name']?.toString() ?? 'Unknown';
                    final phone = data['phone']?.toString() ?? '';
                    final email = data['email']?.toString() ?? '';
                    final upi = data['upiId']?.toString() ?? '';
                    final status = (data['verificationStatus'] ??
                            data['studentVerificationStatus'] ??
                            'pending')
                        .toString();
                    final files = data['verificationFiles'] as Map<String, dynamic>? ?? {};

                    return Container(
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
                                      ? () => _openDocument(key)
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
                                  onPressed: () => _updateStatus(
                                    collection: collection,
                                    uid: uid,
                                    status: 'rejected',
                                  ),
                                  style: OutlinedButton.styleFrom(
                                      side: const BorderSide(color: AppColors.error)),
                                  child: const Text('Reject', style: TextStyle(color: AppColors.error)),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: ElevatedButton(
                                  onPressed: () => _updateStatus(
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
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
