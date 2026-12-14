import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/services/auth_service.dart';
import '../../../core/services/verification_upload_service.dart';
import '../../../core/providers/auth_state_provider.dart';
import '../../../shared/models/user_model.dart';

class ProfileScreen extends ConsumerStatefulWidget {
  const ProfileScreen({super.key});

  @override
  ConsumerState<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends ConsumerState<ProfileScreen> {
  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      final user = ref.read(currentUserProvider) ?? ref.read(authServiceProvider).currentUser;
      if (user != null && user.uid.isNotEmpty) {
        ref.read(authServiceProvider).reloadUser(user.uid, preferredRole: user.role);
      }
    });
  }

  void _showImageSourceModal(BuildContext context, WidgetRef ref) {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      backgroundColor: Colors.white,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'Set Profile Photo',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              ListTile(
                leading: const CircleAvatar(
                  backgroundColor: Color(0xFFEEF4FF),
                  child: Icon(Icons.photo_library, color: AppColors.primary),
                ),
                title: const Text('Upload Photo',
                    style: TextStyle(fontWeight: FontWeight.w600)),
                subtitle: const Text('Choose photo from gallery or files'),
                onTap: () {
                  Navigator.pop(ctx);
                  _pickAndUpdateImage(ref);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _pickAndUpdateImage(WidgetRef ref) async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.image,
        withData: true,
      );
      if (result != null && result.files.isNotEmpty) {
        final picked = result.files.first;
        final bytes = picked.bytes;
        final user = ref.read(currentUserProvider) ?? ref.read(authServiceProvider).currentUser;
        if (bytes != null && user != null && user.uid.isNotEmpty) {
          final roleStr = user.role == UserRole.driver ? 'paakan' : 'payani';
          final res = await VerificationUploadService().uploadProfileImage(
            role: roleStr,
            userId: user.uid,
            bytes: bytes,
            filename: picked.name,
          );
          final imageUrl = res['signed_url']?.toString() ?? res['key']?.toString() ?? '';
          if (imageUrl.isNotEmpty) {
            await ref.read(authServiceProvider).updateProfileImage(imageUrl);
          }
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Profile image upload failed: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProvider) ??
        ref.watch(authServiceProvider).currentUser;
    final name = (user?.name.isNotEmpty == true) ? user!.name : 'Payano User';
    final sub = (user?.phone.isNotEmpty == true)
        ? user!.phone
        : (user?.email ?? '');
    final isApproved = user?.isVerificationApproved == true;
    final isPending = user?.isVerificationPending == true;
    final isRejected = user?.isVerificationRejected == true;
    final statusText = isApproved
        ? 'Verified payani'
        : (isPending
            ? 'Verification Pending'
            : (isRejected ? 'Verification Rejected' : 'Not Verified'));
    final statusColor = isApproved
        ? const Color(0xFF16A34A)
        : (isRejected ? const Color(0xFFDC2626) : Colors.orange);

    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        title: const Text(
          'Profile',
          style: TextStyle(
              fontSize: 22, fontWeight: FontWeight.w800, color: Colors.black87),
        ),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            // ── Top Profile Card ───────────────────────────────────────────
            Container(
              padding: const EdgeInsets.all(16),
              decoration: _cardDeco(),
              child: Column(
                children: [
                  Row(
                    children: [
                      GestureDetector(
                        onTap: () => _showImageSourceModal(context, ref),
                        child: Stack(
                          children: [
                            CircleAvatar(
                              radius: 34,
                              backgroundColor: const Color(0xFF2563EB),
                              backgroundImage: (user?.profileImage.isNotEmpty ==
                                      true)
                                  ? (user!.profileImage.startsWith('http')
                                      ? NetworkImage(user.profileImage)
                                          as ImageProvider
                                      : (!kIsWeb
                                          ? FileImage(File(user.profileImage))
                                              as ImageProvider
                                          : null))
                                  : null,
                              child: (user?.profileImage ?? '').isEmpty
                                  ? const Icon(Icons.person,
                                      size: 36, color: Colors.white)
                                  : null,
                            ),
                            Positioned(
                              bottom: 0,
                              right: 0,
                              child: Container(
                                padding: const EdgeInsets.all(4),
                                decoration: const BoxDecoration(
                                  color: Color(0xFF2563EB),
                                  shape: BoxShape.circle,
                                ),
                                child: const Icon(Icons.camera_alt,
                                    size: 12, color: Colors.white),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 18, fontWeight: FontWeight.w700)),
                            if (sub.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(sub,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontSize: 13, color: Color(0xFF64748B))),
                            ],
                            const SizedBox(height: 4),
                            Row(
                              children: [
                                Icon(
                                  isApproved
                                      ? Icons.check_circle
                                      : (isRejected
                                          ? Icons.cancel_rounded
                                          : Icons.verified_outlined),
                                  size: 14,
                                  color: statusColor,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  statusText,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: statusColor,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  const Divider(height: 1),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      _statCol(Icons.person_outline, 'payani', 'Role',
                          const Color(0xFF2563EB)),
                      _statCol(
                          Icons.verified_user_outlined,
                          isApproved
                              ? 'Verified'
                              : (isPending
                                  ? 'Pending'
                                  : (isRejected ? 'Rejected' : 'Unverified')),
                          'Status',
                          statusColor),
                      _statCol(
                          Icons.star_outline,
                          (user?.rating ?? 5.0).toStringAsFixed(1),
                          'Rating',
                          const Color(0xFFF59E0B)),
                    ],
                  ),
                ],
              ),
            ),

            const SizedBox(height: 20),
            const _SectionTitle('Account'),
            Container(
              decoration: _cardDeco(),
              child: Column(
                children: [
                  _menuTile(
                    icon: Icons.person_outline,
                    title: 'Personal Information',
                    subtitle: 'View and update your personal details',
                    onTap: () => context.push('/profile-setup'),
                  ),
                  const Divider(height: 1, indent: 56),
                  _menuTile(
                    icon: Icons.verified_user_outlined,
                    title: 'Student Verification',
                    subtitle: isApproved
                        ? 'Status: Verified'
                        : (isPending
                            ? 'Status: Pending review'
                            : (isRejected
                                ? 'Status: Rejected • Tap to resubmit'
                                : 'Upload your student ID documents')),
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
                  ),
                ],
              ),
            ),

            const SizedBox(height: 20),
            const _SectionTitle('Payments & Support'),
            Container(
              decoration: _cardDeco(),
              child: Column(
                children: [
                  _menuTile(
                    icon: Icons.account_balance_wallet_outlined,
                    title: 'Payment Methods',
                    subtitle: 'Manage your payment options',
                    onTap: () => context.push('/payment-method'),
                  ),
                  const Divider(height: 1, indent: 56),
                  _menuTile(
                    icon: Icons.support_agent_outlined,
                    title: 'Help & Support',
                    subtitle: 'Get help and contact support',
                    onTap: () => context.push('/support'),
                  ),
                  const Divider(height: 1, indent: 56),
                  _menuTile(
                    icon: Icons.settings_outlined,
                    title: 'Settings',
                    subtitle: 'App preferences and privacy',
                    onTap: () => context.push('/settings'),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 20),
            const _SectionTitle('Other'),
            Container(
              decoration: _cardDeco(),
              child: _menuTile(
                icon: Icons.logout_rounded,
                iconColor: const Color(0xFFDC2626),
                title: 'Log out',
                titleColor: const Color(0xFFDC2626),
                subtitle: 'Sign out from your rider account',
                onTap: () async {
                  await ref.read(authServiceProvider).signOut();
                  ref.read(authStateProvider.notifier).clearUser();
                  if (context.mounted) context.go('/login');
                },
              ),
            ),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }

  static BoxDecoration _cardDeco() => BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      );

  static Widget _statCol(
      IconData icon, String value, String label, Color color) {
    return Expanded(
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 15, color: color),
              const SizedBox(width: 4),
              Flexible(
                child: Text(value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w700)),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(label,
              style: const TextStyle(fontSize: 11, color: Color(0xFF94A3B8))),
        ],
      ),
    );
  }

  static Widget _menuTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    Color iconColor = const Color(0xFF2563EB),
    Color titleColor = const Color(0xFF0F172A),
    Widget? trailing,
  }) {
    return ListTile(
      onTap: onTap,
      leading: Icon(icon, color: iconColor, size: 22),
      title: Text(title,
          style: TextStyle(
              fontSize: 14, fontWeight: FontWeight.w600, color: titleColor)),
      subtitle: Text(subtitle,
          style: const TextStyle(fontSize: 12, color: Color(0xFF64748B))),
      trailing: trailing ??
          const Icon(Icons.chevron_right, size: 18, color: Color(0xFF94A3B8)),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String text;
  const _SectionTitle(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(
        text,
        style: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: Color(0xFF334155)),
      ),
    );
  }
}
