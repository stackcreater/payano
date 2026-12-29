import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/providers/auth_state_provider.dart';
import '../../../core/services/auth_service.dart';
import '../../../core/services/biometric_service.dart';
import '../../../shared/models/user_model.dart';

class DriverSettingsScreen extends ConsumerStatefulWidget {
  const DriverSettingsScreen({super.key});

  @override
  ConsumerState<DriverSettingsScreen> createState() => _DriverSettingsScreenState();
}

class _DriverSettingsScreenState extends ConsumerState<DriverSettingsScreen> {
  bool _soundAlerts = true;
  bool _autoAcceptRides = false;
  bool _biometricLock = false;
  bool _locationSharing = true;
  String _selectedMap = 'Google Maps';
  String _maxDistance = '3 km';

  @override
  void initState() {
    super.initState();
    _loadBiometricSetting();
    _loadPreferences();
  }

  Future<void> _loadPreferences() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      setState(() {
        _soundAlerts = prefs.getBool('pref_sound_alerts') ?? true;
        _autoAcceptRides = prefs.getBool('pref_auto_accept') ?? false;
        _locationSharing = prefs.getBool('pref_location_sharing') ?? true;
        _selectedMap = prefs.getString('pref_selected_map') ?? 'Google Maps';
        _maxDistance = prefs.getString('pref_max_distance') ?? '3 km';
      });
    } catch (_) {}
  }

  Future<void> _saveBoolPref(String key, bool value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(key, value);
    } catch (_) {}
  }

  Future<void> _saveStringPref(String key, String value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, value);
    } catch (_) {}
  }

  Future<void> _loadBiometricSetting() async {
    final enabled = await ref.read(biometricServiceProvider).isBiometricLockEnabled();
    if (mounted) {
      setState(() => _biometricLock = enabled);
    }
  }

  Future<void> _handleBiometricToggle(bool enable) async {
    if (kIsWeb) return;
    final bioService = ref.read(biometricServiceProvider);

    if (!enable) {
      await bioService.setBiometricLockEnabled(false);
      if (mounted) {
        setState(() => _biometricLock = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Biometric Authentication disabled'),
            backgroundColor: Color(0xFF64748B),
          ),
        );
      }
      return;
    }

    final availability = await bioService.checkAvailability();
    if (availability == BiometricAvailability.notSupported) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('This device does not support biometric authentication.'),
            backgroundColor: Color(0xFFEF4444),
          ),
        );
        setState(() => _biometricLock = false);
      }
      return;
    }

    if (availability == BiometricAvailability.notEnrolled) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No fingerprint or Face ID enrolled. Please enable biometrics in your device Settings first.'),
            backgroundColor: Color(0xFFF59E0B),
          ),
        );
        setState(() => _biometricLock = false);
      }
      return;
    }

    final verified = await bioService.authenticate(
      reason: 'Verify your fingerprint or Face ID to enable Biometric Authentication.',
    );

    if (!verified) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Biometric verification failed or was cancelled. Setting not enabled.'),
            backgroundColor: Color(0xFFEF4444),
          ),
        );
        setState(() => _biometricLock = false);
      }
      return;
    }

    await bioService.setBiometricLockEnabled(true);
    if (mounted) {
      setState(() => _biometricLock = true);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Biometric Authentication enabled successfully'),
          backgroundColor: Color(0xFF10B981),
        ),
      );
    }
  }

  void _showChangePasswordDialog() {
    final currentPassController = TextEditingController();
    final newPassController = TextEditingController();
    final confirmPassController = TextEditingController();
    bool obscure = true;
    bool isLoading = false;
    String? errorMessage;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Text('Change Password', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (errorMessage != null)
                  Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFEE2E2),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      errorMessage!,
                      style: const TextStyle(color: Color(0xFFDC2626), fontSize: 12),
                    ),
                  ),
                TextField(
                  controller: currentPassController,
                  obscureText: obscure,
                  decoration: const InputDecoration(
                    labelText: 'Current Password',
                    border: OutlineInputBorder(),
                    contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: newPassController,
                  obscureText: obscure,
                  decoration: const InputDecoration(
                    labelText: 'New Password (min 6 characters)',
                    border: OutlineInputBorder(),
                    contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: confirmPassController,
                  obscureText: obscure,
                  decoration: const InputDecoration(
                    labelText: 'Confirm New Password',
                    border: OutlineInputBorder(),
                    contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Checkbox(
                      value: !obscure,
                      onChanged: (val) => setDialogState(() => obscure = val ?? true),
                    ),
                    const Text('Show Password', style: TextStyle(fontSize: 12)),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: isLoading ? null : () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF2563EB),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
              onPressed: isLoading
                  ? null
                  : () async {
                      final currentPass = currentPassController.text.trim();
                      final newPass = newPassController.text.trim();
                      final confirmPass = confirmPassController.text.trim();

                      if (currentPass.isEmpty) {
                        setDialogState(() => errorMessage = 'Please enter your current password.');
                        return;
                      }
                      if (newPass.length < 6) {
                        setDialogState(() => errorMessage = 'New password must be at least 6 characters.');
                        return;
                      }
                      if (newPass == currentPass) {
                        setDialogState(() => errorMessage = 'New password must be different from current password.');
                        return;
                      }
                      if (newPass != confirmPass) {
                        setDialogState(() => errorMessage = 'New passwords do not match.');
                        return;
                      }

                      setDialogState(() {
                        isLoading = true;
                        errorMessage = null;
                      });

                      final messenger = ScaffoldMessenger.of(context);
                      try {
                        await ref.read(authServiceProvider).changePassword(
                          currentPassword: currentPass,
                          newPassword: newPass,
                        );

                        // Clear password fields
                        currentPassController.clear();
                        newPassController.clear();
                        confirmPassController.clear();

                        // Close dialog
                        if (ctx.mounted) {
                          Navigator.pop(ctx);
                        }
                        messenger.showSnackBar(
                          SnackBar(
                            content: Row(
                              children: [
                                Icon(Icons.check_circle_outline, color: Colors.white, size: 20),
                                SizedBox(width: 8),
                                Text('Password updated successfully!'),
                              ],
                            ),
                            backgroundColor: const Color(0xFF10B981),
                            behavior: SnackBarBehavior.floating,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        );
                      } catch (e) {
                        setDialogState(() {
                          isLoading = false;
                          errorMessage = e.toString().replaceAll('Exception: ', '');
                        });
                      }
                    },
              child: isLoading
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Text('Update'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _clearCache() async {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Row(
          children: [
            Icon(Icons.cleaning_services_rounded, color: Colors.white, size: 20),
            SizedBox(width: 8),
            Text('App image & temporary cache cleared'),
          ],
        ),
        backgroundColor: Color(0xFF10B981),
      ),
    );
  }

  void _handleLocationSharingToggle(bool value) {
    setState(() => _locationSharing = value);
    _saveBoolPref('pref_location_sharing', value);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(value ? 'Location sharing enabled' : 'Location sharing paused'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  void _showActiveSessionsDialog() {
    final user = ref.read(currentUserProvider) ?? ref.read(authServiceProvider).currentUser;
    final platform = kIsWeb ? 'Web Browser' : defaultTargetPlatform.name;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Active Sessions', style: TextStyle(fontWeight: FontWeight.bold)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.devices_rounded, color: Color(0xFF2563EB)),
              title: Text('Current Device ($platform)'),
              subtitle: Text('${user?.email ?? user?.phone ?? 'Signed in'}\nActive now'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
          TextButton(
            onPressed: () async {
              Navigator.pop(ctx);
              await ref.read(authServiceProvider).signOut();
              ref.read(authStateProvider.notifier).clearUser();
              if (mounted) context.go('/login');
            },
            child: const Text('Sign Out', style: TextStyle(color: Color(0xFFDC2626))),
          ),
        ],
      ),
    );
  }

  void _showRidePreferencesDialog() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Ride Preferences', style: TextStyle(fontWeight: FontWeight.bold)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.map_outlined, color: Color(0xFF2563EB)),
              title: const Text('Preferred Map'),
              trailing: Text(_selectedMap, style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.volume_up_outlined, color: Color(0xFF2563EB)),
              title: const Text('Ride Alerts'),
              trailing: Text(_soundAlerts ? 'On' : 'Muted', style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final user = ref.watch(currentUserProvider) ?? ref.read(authServiceProvider).currentUser;
    final isDriver = user?.role == UserRole.driver;

    return Scaffold(
      backgroundColor: isDark ? const Color(0xFF0B111E) : const Color(0xFFF8FAFC),
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () {
            if (context.canPop()) {
              context.pop();
            } else {
              context.go(isDriver ? '/driver/profile' : '/profile');
            }
          },
        ),
        title: const Text(
          'Settings',
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
        ),
        centerTitle: true,
        elevation: 0,
        backgroundColor: Colors.transparent,
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          children: [
            // ── Section 1: Account & Security ──
            _buildSectionHeader('Account & Security', isDark),
            _buildSettingsCard(
              isDark: isDark,
              children: [
                _buildActionTile(
                  icon: Icons.lock_outline,
                  title: 'Change Password',
                  subtitle: 'Update your account password',
                  onTap: _showChangePasswordDialog,
                  isDark: isDark,
                ),
                if (!kIsWeb) ...[
                  _divider(isDark),
                  _buildSwitchTile(
                    icon: Icons.fingerprint_rounded,
                    title: 'Biometric Authentication',
                    subtitle: 'Use your device fingerprint or Face ID to unlock PAYANO.',
                    value: _biometricLock,
                    onChanged: _handleBiometricToggle,
                    isDark: isDark,
                  ),
                ],
                _divider(isDark),
                _buildActionTile(
                  icon: Icons.devices_rounded,
                  title: 'Active Sessions',
                  subtitle: 'View current device & sign out',
                  onTap: _showActiveSessionsDialog,
                  isDark: isDark,
                ),
              ],
            ),

            const SizedBox(height: 20),

            // ── Section 2: Paakan & Trip Preferences ──
            _buildSectionHeader('Paakan & Trip Preferences', isDark),
            _buildSettingsCard(
              isDark: isDark,
              children: [
                _buildSwitchTile(
                  icon: Icons.flash_on_rounded,
                  title: 'Auto-Accept Rides',
                  subtitle: 'Automatically accept matching campus ride requests',
                  value: _autoAcceptRides,
                  onChanged: (val) {
                    setState(() => _autoAcceptRides = val);
                    _saveBoolPref('pref_auto_accept', val);
                  },
                  isDark: isDark,
                ),
                _divider(isDark),
                _buildSwitchTile(
                  icon: Icons.volume_up_outlined,
                  title: 'Sound & Ride Chimes',
                  subtitle: 'Play alert sounds when a new ride arrives',
                  value: _soundAlerts,
                  onChanged: (val) {
                    setState(() => _soundAlerts = val);
                    _saveBoolPref('pref_sound_alerts', val);
                  },
                  isDark: isDark,
                ),
                // Navigation App Row
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  child: Row(
                    children: [
                      const Icon(Icons.navigation_outlined, size: 22, color: Color(0xFF2563EB)),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'Navigation App',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: isDark ? Colors.white : const Color(0xFF0F172A),
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Preferred map for turn-by-turn',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          value: _selectedMap,
                          isDense: true,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF2563EB),
                          ),
                          dropdownColor: isDark ? const Color(0xFF1E293B) : Colors.white,
                          items: ['Google Maps', 'Payano Map', 'Apple Maps']
                              .map((e) => DropdownMenuItem(value: e, child: Text(e)))
                              .toList(),
                          onChanged: (val) {
                            if (val != null) {
                              setState(() => _selectedMap = val);
                              _saveStringPref('pref_selected_map', val);
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                ),
                _divider(isDark),
                // Max Pickup Radius Row
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  child: Row(
                    children: [
                      const Icon(Icons.near_me_outlined, size: 22, color: Color(0xFF2563EB)),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'Max Pickup Radius',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: isDark ? Colors.white : const Color(0xFF0F172A),
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Match rides within distance',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          value: _maxDistance,
                          isDense: true,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF2563EB),
                          ),
                          dropdownColor: isDark ? const Color(0xFF1E293B) : Colors.white,
                          items: ['1 km', '2 km', '3 km', '5 km']
                              .map((e) => DropdownMenuItem(value: e, child: Text(e)))
                              .toList(),
                          onChanged: (val) {
                            if (val != null) {
                              setState(() => _maxDistance = val);
                              _saveStringPref('pref_max_distance', val);
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                ),
                _divider(isDark),
                // Ride Preferences Row
                _buildActionTile(
                  icon: Icons.directions_car_outlined,
                  title: 'Ride Preferences',
                  subtitle: 'View your preferred ride type and options',
                  onTap: _showRidePreferencesDialog,
                  isDark: isDark,
                ),
                _divider(isDark),
              ],
            ),

            const SizedBox(height: 20),

            // ── Section 3: Privacy & Data ──
            _buildSectionHeader('Privacy & Data', isDark),
            _buildSettingsCard(
              isDark: isDark,
              children: [
                _buildSwitchTile(
                  icon: Icons.location_on_outlined,
                  title: 'Location Sharing',
                  subtitle: 'Share live GPS location with campus rider during active trip',
                  value: _locationSharing,
                  onChanged: _handleLocationSharingToggle,
                  isDark: isDark,
                ),
                _divider(isDark),
                _buildActionTile(
                  icon: Icons.privacy_tip_outlined,
                  title: 'Privacy Policy',
                  subtitle: 'Read how PAYANO handles your data',
                  onTap: () => context.push('/privacy-policy'),
                  isDark: isDark,
                ),
                _divider(isDark),
                _buildActionTile(
                  icon: Icons.cleaning_services_outlined,
                  title: 'Clear App Cache',
                  subtitle: 'Free up local offline map & image storage',
                  onTap: _clearCache,
                  isDark: isDark,
                ),
              ],
            ),

            const SizedBox(height: 30),
          ],
        ),
      ),
    );
  }

  Widget _buildSectionHeader(String title, bool isDark) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w700,
          color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569),
          letterSpacing: 0.3,
        ),
      ),
    );
  }

  Widget _buildSettingsCard({required bool isDark, required List<Widget> children}) {
    return Container(
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1E293B) : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.2 : 0.03),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(children: children),
    );
  }

  Widget _buildActionTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    required bool isDark,
  }) {
    return ListTile(
      leading: Icon(icon, color: const Color(0xFF2563EB), size: 22),
      title: Text(
        title,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          color: isDark ? Colors.white : const Color(0xFF0F172A),
        ),
      ),
      subtitle: Text(
        subtitle,
        style: TextStyle(
          fontSize: 12,
          color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
        ),
      ),
      trailing: const Icon(Icons.chevron_right, size: 20, color: Color(0xFF94A3B8)),
      onTap: onTap,
    );
  }

  Widget _buildSwitchTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
    required bool isDark,
  }) {
    return SwitchListTile(
      secondary: Icon(icon, color: const Color(0xFF2563EB), size: 22),
      title: Text(
        title,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          color: isDark ? Colors.white : const Color(0xFF0F172A),
        ),
      ),
      subtitle: Text(
        subtitle,
        style: TextStyle(
          fontSize: 12,
          color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
        ),
      ),
      value: value,
      activeThumbColor: const Color(0xFF2563EB),
      onChanged: onChanged,
    );
  }

  Widget _divider(bool isDark) {
    return Divider(height: 1, color: isDark ? const Color(0xFF334155) : const Color(0xFFF1F5F9));
  }
}