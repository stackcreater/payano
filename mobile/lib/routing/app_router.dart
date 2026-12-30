import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';
import '../shared/models/user_model.dart' as userModel;
import '../core/providers/auth_state_provider.dart';
import '../features/auth/presentation/splash_screen.dart';
import '../features/landing/presentation/landing_screen.dart';
import '../features/onboarding/presentation/onboarding_screen.dart';
import '../features/auth/presentation/login_screen.dart';
import '../features/auth/presentation/signup_screen.dart';
import '../features/auth/presentation/otp_screen.dart';
import '../features/auth/presentation/profile_setup_screen.dart';
import '../features/auth/presentation/student_verification_screen.dart';
import '../core/widgets/desktop_auth_wrapper.dart';
import '../features/home/presentation/home_screen.dart';
import '../features/home/presentation/location_search_screen.dart';
import '../features/ride/presentation/searching_driver_screen.dart';
import '../features/ride/presentation/active_ride_screen.dart';
import '../features/ride/presentation/ride_complete_screen.dart';
import '../features/ride/presentation/ride_details_screen.dart';
import '../features/ride/presentation/payment_processing_screen.dart';
import '../features/ride/presentation/payment_complete_screen.dart';
import '../features/ride/presentation/rider_payment_screen.dart';
import '../features/driver/presentation/driver_home_screen.dart';
import '../features/driver/presentation/driver_onboarding_screen.dart';
import '../features/driver/presentation/driver_earnings_screen.dart';
import '../features/driver/presentation/driver_rides_screen.dart';
import '../features/driver/presentation/driver_profile_screen.dart';
import '../features/driver/presentation/driver_documents_screen.dart';
import '../features/driver/presentation/driver_settings_screen.dart';
import '../features/legal/presentation/privacy_policy_screen.dart';
import '../features/legal/presentation/terms_of_service_screen.dart';
import '../features/driver/presentation/captain_upi_registration_screen.dart';
import '../features/driver/presentation/captain_ride_payment_screen.dart';
import '../features/wallet/presentation/wallet_screen.dart';
import '../features/wallet/presentation/payment_method_screen.dart';
import '../features/wallet/presentation/add_card_screen.dart';
import '../features/wallet/presentation/add_upi_screen.dart';
import '../features/history/presentation/ride_history_screen.dart';
import '../features/profile/presentation/profile_screen.dart';
import '../features/support/presentation/support_screen.dart';
import '../features/admin/presentation/admin_dashboard_screen.dart';
import '../features/notifications/presentation/notifications_screen.dart';
import '../features/tracking/presentation/passenger_tracking_screen.dart';
import '../features/tracking/presentation/driver_tracking_screen.dart';
import '../features/auth/presentation/document_verification_screen.dart';

// ── Public routes that do NOT require auth ────────────────────────────────────
const _publicRoutes = {
  '/',
  '/splash',
  '/onboarding',
  '/login',
  '/signup',
  '/otp',
};

// ── Routes that only need auth (no doc check) ─────────────────────────────────
const _authOnlyRoutes = {
  '/verify-documents',
  '/student-verification',
  '/driver/onboarding',
  '/driver/upi-registration',
  '/profile-setup',
};

class AppRouter {
  static GoRouter buildRouter(ProviderContainer container) {
    return GoRouter(
      initialLocation: kIsWeb ? '/' : '/splash',
      // ── Navigation guard ─────────────────────────────────────────────────
      redirect: (context, state) {
        final authState = container.read(authStateProvider);
        final location = state.matchedLocation;

        final isPublic = _publicRoutes.contains(location);
        final isAuthOnly = _authOnlyRoutes.contains(location);

        // Not logged in → push to login (except public pages)
        if (!authState.isAuthenticated) {
          if (isPublic) return null;
          return '/login';
        }

        // Admin bypasses document check
        if (authState.role == userModel.UserRole.admin) {
          if (location == '/admin') return null;
          return '/admin';
        }

        // Payani (rider) must complete Profile Setup once before document verification / home
        if (authState.role == userModel.UserRole.rider && !authState.isProfileComplete) {
          if (isPublic || location == '/profile-setup') return null;
          return '/profile-setup';
        }

        // Logged in but docs not submitted → force to verification
        if (!authState.isDocumentsSubmitted) {
          if (isPublic || isAuthOnly) return null;
          return '/verify-documents';
        }

        // Docs submitted — if they hit login/signup redirect to role homepage
        if (isPublic && authState.isAuthenticated) {
          return authState.role == userModel.UserRole.driver ? '/driver/home' : '/home';
        }

        // Strict role isolation: never let driver land on rider /home or vice versa
        if (authState.role == userModel.UserRole.driver && location == '/home') {
          return '/driver/home';
        }
        if (authState.role == userModel.UserRole.rider && location == '/driver/home') {
          return '/home';
        }

        return null; // allow navigation
      },
      routes: [
        // ── Public / Auth ─────────────────────────────────────────────────
        GoRoute(path: '/', builder: (_, __) => const LandingScreen()),
        GoRoute(path: '/splash', builder: (_, __) => const SplashScreen()),
        GoRoute(path: '/onboarding', builder: (_, __) => const OnboardingScreen()),
        GoRoute(
          path: '/login',
          builder: (_, __) => const DesktopAuthWrapper(child: LoginScreen()),
        ),
        GoRoute(
          path: '/signup',
          builder: (_, __) => const DesktopAuthWrapper(child: SignupScreen()),
        ),
        GoRoute(
          path: '/otp',
          builder: (_, state) {
            final phone = state.extra as String? ?? '+91 98765 43210';
            return DesktopAuthWrapper(child: OtpScreen(phone: phone));
          },
        ),
        GoRoute(
          path: '/profile-setup',
          builder: (_, __) => const DesktopAuthWrapper(child: ProfileSetupScreen()),
        ),

        // ── Document verification (gated — auth required) ─────────────────
        GoRoute(
          path: '/verify-documents',
          builder: (_, __) => const DocumentVerificationScreen(),
        ),
        GoRoute(
          path: '/student-verification',
          builder: (_, __) => const StudentVerificationScreen(),
        ),

        // ── Rider home ───────────────────────────────────────────────────
        GoRoute(path: '/home', builder: (_, __) => const HomeScreen()),
        GoRoute(
          path: '/location-search',
          builder: (_, __) => const LocationSearchScreen(),
        ),
        GoRoute(
          path: '/searching-driver',
          builder: (_, __) => const SearchingDriverScreen(),
        ),
        GoRoute(path: '/active-ride', builder: (_, __) => const ActiveRideScreen()),
        GoRoute(path: '/ride-complete', builder: (_, __) => const RideCompleteScreen()),
        GoRoute(
          path: '/ride-details',
          builder: (_, state) =>
              RideDetailsScreen(ride: state.extra as dynamic),
        ),
        GoRoute(
          path: '/payment-processing',
          builder: (_, __) => const PaymentProcessingScreen(),
        ),
        GoRoute(
          path: '/payment-complete',
          builder: (_, __) => const PaymentCompleteScreen(),
        ),
        GoRoute(
          path: '/rider/payment',
          builder: (_, state) {
            final extra = state.extra as Map<String, dynamic>? ?? {};
            return RiderPaymentScreen(
              rideId: extra['rideId']?.toString() ?? 'ride_current',
              driverName: extra['driverName']?.toString() ?? 'Payano paakan',
              driverUpiId: extra['driverUpiId']?.toString() ?? 'captain@oksbi',
              fareAmount: (extra['fareAmount'] as num?)?.toDouble() ?? 85.00,
              upiUri: extra['upiUri']?.toString(),
            );
          },
        ),

        // ── Driver (paakan) ───────────────────────────────────────────────
        GoRoute(path: '/driver/home', builder: (_, __) => const DriverHomeScreen()),
        GoRoute(
          path: '/driver/onboarding',
          builder: (_, __) => const DriverOnboardingScreen(),
        ),
        GoRoute(
          path: '/driver/upi-registration',
          builder: (_, __) => const CaptainUpiRegistrationScreen(),
        ),
        GoRoute(
          path: '/driver/ride-payment',
          builder: (_, state) {
            final extra = state.extra as Map<String, dynamic>? ?? {};
            return CaptainRidePaymentScreen(
              rideId: extra['rideId']?.toString() ?? 'ride_active',
              fare: (extra['fare'] as num?)?.toDouble() ?? 85.00,
              upiUri: extra['upiUri']?.toString(),
              riderName: extra['riderName']?.toString(),
            );
          },
        ),
        GoRoute(
          path: '/driver/documents',
          builder: (_, __) => const DriverDocumentsScreen(),
        ),
        GoRoute(
          path: '/driver/rides',
          builder: (_, __) => const DriverRidesScreen(),
        ),
        GoRoute(
          path: '/driver/earnings',
          builder: (_, __) => const DriverEarningsScreen(),
        ),
        GoRoute(
          path: '/driver/profile',
          builder: (_, __) => const DriverProfileScreen(),
        ),
        GoRoute(
          path: '/driver/settings',
          builder: (_, __) => const DriverSettingsScreen(),
        ),
        GoRoute(
          path: '/driver/support',
          builder: (_, __) => const SupportScreen(isDriver: true),
        ),

        // ── Shared ────────────────────────────────────────────────────────
        GoRoute(path: '/wallet', builder: (_, __) => const WalletScreen()),
        GoRoute(
          path: '/payment-method',
          builder: (_, __) => const PaymentMethodScreen(),
        ),
        GoRoute(path: '/add-card', builder: (_, __) => const AddCardScreen()),
        GoRoute(path: '/add-upi', builder: (_, __) => const AddUPIScreen()),
        GoRoute(path: '/history', builder: (_, __) => const RideHistoryScreen()),
        GoRoute(path: '/profile', builder: (_, __) => const ProfileScreen()),
        GoRoute(
          path: '/notifications',
          builder: (_, __) => const NotificationsScreen(),
        ),
        GoRoute(
          path: '/support',
          builder: (_, __) => const SupportScreen(isDriver: false),
        ),
        GoRoute(path: '/settings', builder: (_, __) => const DriverSettingsScreen()),
        GoRoute(path: '/privacy-policy', builder: (_, __) => const PrivacyPolicyScreen()),
        GoRoute(path: '/terms-of-service', builder: (_, __) => const TermsOfServiceScreen()),
        GoRoute(path: '/admin', builder: (_, __) => const AdminDashboardScreen()),

        // ── Tracking ──────────────────────────────────────────────────────
        GoRoute(
          path: '/passenger-tracking',
          builder: (_, state) {
            final extra = state.extra as Map<String, dynamic>? ?? {};
            return PassengerTrackingScreen(
              rideId: extra['rideId'] as String? ?? 'ride_101',
              driverId: extra['driverId'] as String? ?? 'drv_driver_01',
              driverName: extra['driverName'] as String? ?? 'Payano paakan',
              driverPhotoUrl: extra['driverPhotoUrl'] as String?,
              vehicleInfo:
                  extra['vehicleInfo'] as String? ?? 'Payano Moto (Hero Splendor+)',
              registrationNo:
                  extra['registrationNo'] as String? ?? 'KA-01-ET-8821',
              driverRating:
                  (extra['driverRating'] as num?)?.toDouble() ?? 4.9,
              passengerLocation: extra['passengerLocation'] as LatLng? ??
                  const LatLng(12.9716, 77.5946),
              destinationLocation: extra['destinationLocation'] as LatLng? ??
                  const LatLng(12.9352, 77.6245),
              initialDriverLocation:
                  extra['initialDriverLocation'] as LatLng? ??
                      const LatLng(12.9780, 77.5900),
              pickupAddress:
                  extra['pickupAddress'] as String? ?? 'MG Road Metro Station',
              destinationAddress:
                  extra['destinationAddress'] as String? ?? 'Koramangala 5th Block',
            );
          },
        ),
        GoRoute(
          path: '/driver-tracking',
          builder: (_, state) {
            final extra = state.extra as Map<String, dynamic>? ?? {};
            return DriverTrackingScreen(
              rideId: extra['rideId'] as String? ?? 'ride_101',
              driverId: extra['driverId'] as String? ?? 'drv_driver_01',
              passengerName: extra['passengerName'] as String? ?? 'Ananya Sharma',
              passengerPhotoUrl: extra['passengerPhotoUrl'] as String?,
              pickupAddress: extra['pickupAddress'] as String? ??
                  'MG Road Metro Station Exit B',
              dropoffAddress:
                  extra['dropoffAddress'] as String? ?? 'Koramangala 5th Block',
              pickupLocation: extra['pickupLocation'] as LatLng? ??
                  const LatLng(12.9716, 77.5946),
              dropoffLocation: extra['dropoffLocation'] as LatLng? ??
                  const LatLng(12.9352, 77.6245),
              initialDriverLocation:
                  extra['initialDriverLocation'] as LatLng? ??
                      const LatLng(12.9780, 77.5900),
            );
          },
        ),
      ],
    );
  }
}
