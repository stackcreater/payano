import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/providers/auth_state_provider.dart';
import '../../../core/services/auth_service.dart';
import '../../../core/services/biometric_service.dart';
import '../../../shared/models/user_model.dart';

class SplashScreen extends ConsumerStatefulWidget {
  const SplashScreen({super.key});

  @override
  ConsumerState<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends ConsumerState<SplashScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _fadeAnimation;
  late Animation<double> _scaleAnimation;

  bool _awaitingBiometricUnlock = false;
  String? _biometricError;
  UserModel? _pendingUser;
  String _pendingTarget = '/home';

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
    _fadeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeIn),
    );
    _scaleAnimation = Tween<double>(begin: 0.85, end: 1.0).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeOutBack),
    );
    _controller.forward();
    _routeInitialUser();
  }

  Future<void> _routeInitialUser() async {
    await Future.delayed(const Duration(milliseconds: 300));
    if (!mounted) return;

    // Web visitors are served the landing page at '/' unless already authenticated
    try {
      const storage = FlutterSecureStorage();
      final savedUid = await storage.read(key: 'user_uid');
      final savedRole = await storage.read(key: 'user_role');

      if (savedUid != null && savedUid.isNotEmpty) {
        final authService = ref.read(authServiceProvider);
        if (savedRole == 'admin') {
          ref.read(authStateProvider.notifier).setAdminUser(
                uid: savedUid,
                name: 'Payano Admin',
                email: 'admin@payano.in',
              );
          if (mounted) context.go('/admin');
          return;
        }

        final preferredRole =
            (savedRole == 'driver' || savedRole == 'paakan' || savedRole == 'pagan')
                ? UserRole.driver
                : UserRole.rider;
        await authService.reloadUser(savedUid, preferredRole: preferredRole);
        final restored = authService.currentUser;
        if (restored != null) {
          final target = restored.role == UserRole.admin
              ? '/admin'
              : (!restored.documentsSubmitted
                  ? '/verify-documents'
                  : (restored.role == UserRole.driver ? '/driver/home' : '/home'));

          // Android & iOS only: require native biometric unlock if enabled
          if (!kIsWeb) {
            final bioService = ref.read(biometricServiceProvider);
            final bioEnabled = await bioService.isBiometricLockEnabled();
            if (bioEnabled) {
              _pendingUser = restored;
              _pendingTarget = target;
              if (mounted) {
                setState(() {
                  _awaitingBiometricUnlock = true;
                  _biometricError = null;
                });
              }
              await _attemptBiometricUnlock();
              return;
            }
          }

          ref.read(authStateProvider.notifier).setUser(restored);
          debugPrint(
            '[Splash] Restored uid=${restored.uid} role=${restored.role.name} '
            'verification=${restored.verificationStatus} -> $target',
          );
          if (mounted) context.go(target);
          return;
        }
      }
    } catch (e) {
      debugPrint('[Splash] Session restore error: $e');
    }

    if (!mounted) return;
    if (kIsWeb) {
      context.go('/');
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    final onboardingDone = prefs.getBool('onboarding_completed') ?? false;
    if (!mounted) return;
    context.go(onboardingDone ? '/login' : '/onboarding');
  }

  Future<void> _attemptBiometricUnlock() async {
    if (kIsWeb || _pendingUser == null) return;
    final bioService = ref.read(biometricServiceProvider);
    final ok = await bioService.authenticate(
      reason: 'Use your device fingerprint or Face ID to unlock PAYANO.',
    );
    if (!mounted) return;

    if (ok) {
      ref.read(authStateProvider.notifier).setUser(_pendingUser!);
      context.go(_pendingTarget);
    } else {
      setState(() {
        _biometricError = 'Biometric unlock cancelled or failed. Try again or sign in with your password.';
      });
    }
  }

  Future<void> _fallbackToPasswordLogin() async {
    await ref.read(authServiceProvider).signOut();
    if (!mounted) return;
    context.go('/login');
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF2563EB), // Payano brand blue
      body: SafeArea(
        child: Center(
          child: _awaitingBiometricUnlock
              ? Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.fingerprint_rounded, size: 64, color: Colors.white),
                      const SizedBox(height: 16),
                      const Text(
                        'PAYANO Locked',
                        style: TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                          letterSpacing: 1.2,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        _biometricError ?? 'Verify your fingerprint or Face ID to continue.',
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 14, color: Colors.white70),
                      ),
                      const SizedBox(height: 24),
                      SizedBox(
                        width: double.infinity,
                        height: 48,
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.white,
                            foregroundColor: const Color(0xFF2563EB),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(50)),
                          ),
                          onPressed: _attemptBiometricUnlock,
                          icon: const Icon(Icons.fingerprint_rounded),
                          label: const Text('Unlock with Biometrics', style: TextStyle(fontWeight: FontWeight.w700)),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextButton(
                        onPressed: _fallbackToPasswordLogin,
                        child: const Text(
                          'Use Password Login',
                          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                )
              : FadeTransition(
                  opacity: _fadeAnimation,
                  child: ScaleTransition(
                    scale: _scaleAnimation,
                    child: const Text(
                      'PAYANO',
                      style: TextStyle(
                        fontSize: 42,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                        letterSpacing: 6,
                      ),
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}
