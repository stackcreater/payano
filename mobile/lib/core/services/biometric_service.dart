import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

final biometricServiceProvider = Provider<BiometricService>((ref) {
  return BiometricService();
});

enum BiometricAvailability {
  available,
  notSupported,
  notEnrolled,
}

class BiometricService {
  final LocalAuthentication _auth = LocalAuthentication();
  final FlutterSecureStorage _secureStorage = const FlutterSecureStorage();
  static const String _prefBiometricKey = 'payano_biometric_enabled';

  /// Biometric authentication is restricted strictly to Android and iOS.
  bool get isPlatformSupported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  /// Check hardware support and whether biometrics (fingerprint / Face ID) are enrolled.
  Future<BiometricAvailability> checkAvailability() async {
    if (!isPlatformSupported) return BiometricAvailability.notSupported;
    try {
      final bool canCheck = await _auth.canCheckBiometrics;
      final bool deviceSupported = await _auth.isDeviceSupported();
      if (!canCheck && !deviceSupported) {
        return BiometricAvailability.notSupported;
      }
      final available = await _auth.getAvailableBiometrics();
      if (available.isEmpty) {
        return BiometricAvailability.notEnrolled;
      }
      return BiometricAvailability.available;
    } catch (e) {
      debugPrint('[BiometricService] Error checking availability: $e');
      return BiometricAvailability.notSupported;
    }
  }

  Future<bool> canAuthenticate() async {
    return (await checkAvailability()) == BiometricAvailability.available;
  }

  /// Check available biometric types (e.g. fingerprint, face).
  Future<List<BiometricType>> getAvailableBiometrics() async {
    if (!isPlatformSupported) return [];
    try {
      return await _auth.getAvailableBiometrics();
    } catch (e) {
      debugPrint('[BiometricService] Error getting types: $e');
      return [];
    }
  }

  /// Prompt native OS biometric authentication (Android Fingerprint / iOS Face ID or Touch ID).
  Future<bool> authenticate({
    String reason = 'Use your device fingerprint or Face ID to unlock PAYANO.',
  }) async {
    if (!isPlatformSupported) return false;
    try {
      final availability = await checkAvailability();
      if (availability != BiometricAvailability.available) {
        debugPrint('[BiometricService] Biometrics unavailable: $availability');
        return false;
      }

      return await _auth.authenticate(
        localizedReason: reason,
        options: const AuthenticationOptions(
          stickyAuth: true,
          biometricOnly: true,
          useErrorDialogs: true,
        ),
      );
    } catch (e) {
      debugPrint('[BiometricService] Authentication failed or cancelled: $e');
      return false;
    }
  }

  /// Read biometric-enabled preference from secure platform storage.
  Future<bool> isBiometricLockEnabled() async {
    if (!isPlatformSupported) return false;
    try {
      final secureVal = await _secureStorage.read(key: _prefBiometricKey);
      if (secureVal != null) {
        return secureVal == 'true';
      }
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(_prefBiometricKey) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Save biometric-enabled preference in secure platform storage.
  Future<void> setBiometricLockEnabled(bool enabled) async {
    if (!isPlatformSupported) return;
    try {
      if (enabled) {
        await _secureStorage.write(key: _prefBiometricKey, value: 'true');
      } else {
        await _secureStorage.delete(key: _prefBiometricKey);
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(_prefBiometricKey);
      }
    } catch (_) {}
  }
}
