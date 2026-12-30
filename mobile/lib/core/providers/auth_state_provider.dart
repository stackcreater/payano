import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../shared/models/user_model.dart';
import '../services/auth_service.dart';
import '../services/notification_service.dart';

// ── Global AuthState notifier (single source of truth) ───────────────────────
class AuthStateNotifier extends StateNotifier<AuthState> {
  final AuthService _authService;

  AuthStateNotifier(this._authService) : super(const AuthState()) {
    // Mirror the AuthService stream into our state machine
    _authService.authStateChanges.listen((user) {
      if (user == null) {
        state = const AuthState();
      } else {
        state = _buildState(user);
      }
    });

    // Seed from current user if already logged in
    final current = _authService.currentUser;
    if (current != null) {
      state = _buildState(current);
    }
  }

  AuthState _buildState(UserModel user) {
    final roleStr = user.role == UserRole.driver ? 'driver' : 'rider';
    NotificationService()
        .initialize(userId: user.uid, userRole: roleStr)
        .catchError((_) {});
    return AuthState(
      isAuthenticated: true,
      isProfileComplete: user.role != UserRole.rider ||
          user.profileSetupCompleted ||
          user.documentsSubmitted,
      isDocumentsSubmitted: user.documentsSubmitted,
      isDocumentsVerified: user.documentsVerified,
      role: user.role,
      profile: user,
    );
  }

  /// Call after any login / signup to hydrate state from full profile.
  void setUser(UserModel user) {
    state = _buildState(user);
  }

  void clearUser() {
    state = const AuthState();
  }

  /// Update a single field without full reload (e.g. after doc upload).
  void updateProfile(UserModel updated) {
    state = _buildState(updated);
  }

  /// Set admin user from backend login response.
  /// This creates an admin session without requiring Firebase custom claims.
  void setAdminUser({
    required String uid,
    required String name,
    required String email,
  }) {
    final adminUser = UserModel(
      uid: uid,
      username: 'admin',
      phone: '',
      name: name,
      email: email,
      profileImage: '',
      role: UserRole.admin,
      rating: 5.0,
      walletBalance: 0.0,
      verificationStatus: 'verified',
      studentVerificationStatus: 'verified',
      profileSetupCompleted: true,
      rejectionReason: '',
    );

    state = AuthState(
      isAuthenticated: true,
      isProfileComplete: true,
      isDocumentsSubmitted: true,
      isDocumentsVerified: true,
      role: UserRole.admin,
      profile: adminUser,
    );
  }
}

final authStateProvider =
    StateNotifierProvider<AuthStateNotifier, AuthState>((ref) {
  final service = ref.read(authServiceProvider);
  return AuthStateNotifier(service);
});

/// Convenience: quick access to the full UserModel anywhere in the app.
final currentUserProvider = Provider<UserModel?>((ref) {
  return ref.watch(authStateProvider).profile;
});

// Admin-specific providers
final adminUidProvider = Provider<String?>((ref) {
  final state = ref.watch(authStateProvider);
  return state.isAuthenticated && state.role == UserRole.admin
      ? state.profile?.uid
      : null;
});

final isAdminProvider = Provider<bool>((ref) {
  final state = ref.watch(authStateProvider);
  return state.isAuthenticated && state.role == UserRole.admin;
});
