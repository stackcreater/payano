import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/providers/auth_state_provider.dart';
import '../../../core/services/auth_service.dart';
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
          ref.read(authStateProvider.notifier).setUser(restored);
          final target = restored.role == UserRole.admin
              ? '/admin'
              : (!restored.documentsSubmitted
                  ? '/verify-documents'
                  : (restored.role == UserRole.driver ? '/driver/home' : '/home'));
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

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF2563EB), // Payano brand blue
      body: Center(
        child: FadeTransition(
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
    );
  }
}
