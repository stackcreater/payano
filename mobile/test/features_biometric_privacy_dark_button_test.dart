import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:payano_mobile/core/services/biometric_service.dart';
import 'package:payano_mobile/core/services/location_service.dart';
import 'package:payano_mobile/core/theme/app_theme.dart';
import 'package:payano_mobile/core/widgets/app_button.dart';
import 'package:payano_mobile/features/legal/presentation/privacy_policy_screen.dart';
import 'package:payano_mobile/features/legal/presentation/terms_of_service_screen.dart';

void main() {
  group('BiometricService platform restrictions', () {
    test('reports supported on Android/iOS and unsupported on desktop', () async {
      final service = BiometricService();
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      expect(service.isPlatformSupported, isFalse);
      expect(await service.canAuthenticate(), isFalse);
      expect(await service.isBiometricLockEnabled(), isFalse);
      expect(await service.authenticate(), isFalse);

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(service.isPlatformSupported, isTrue);

      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      expect(service.isPlatformSupported, isTrue);

      debugDefaultTargetPlatformOverride = null;
    });
  });

  group('PrivacyPolicyScreen', () {
    testWidgets('renders PAYANO sections and top-right Back button', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: PrivacyPolicyScreen(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('PAYANO Privacy Policy'), findsOneWidget);
      expect(find.text('Effective Date: December 28, 2026'), findsOneWidget);
      expect(find.text('1. Introduction'), findsOneWidget);
      expect(find.byIcon(Icons.close_rounded), findsOneWidget);
    });

    testWidgets('TermsOfServiceScreen renders PAYANO sections and X close button', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: TermsOfServiceScreen(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('PAYANO Terms of Service'), findsOneWidget);
      expect(find.text('1. Acceptance of Terms'), findsOneWidget);
      expect(find.byIcon(Icons.close_rounded), findsOneWidget);
    });
  });

  group('Dark Mode AppButton loading contrast', () {
    testWidgets('loading primary button keeps high-contrast foreground in Dark Mode', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: ThemeMode.dark,
          home: Scaffold(
            body: AppButton(
              text: 'Please wait...',
              isLoading: true,
              onPressed: () {},
            ),
          ),
        ),
      );

      final button = tester.widget<ElevatedButton>(find.byType(ElevatedButton));
      expect(button.onPressed, isNull); // Prevents duplicate clicks while loading
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('Please wait...'), findsOneWidget);

      final spinner = tester.widget<CircularProgressIndicator>(find.byType(CircularProgressIndicator));
      final colorAnim = spinner.valueColor as AlwaysStoppedAnimation<Color>;
      expect(colorAnim.value, Colors.white);
    });
  });

  group('LocationService accuracy and distance', () {
    test('validates GPS accuracy threshold and Haversine distance', () {
      final loc = LocationService();
      final accuratePos = Position(
        latitude: 11.6780,
        longitude: 78.1250,
        timestamp: DateTime.now(),
        accuracy: 15.0,
        altitude: 0.0,
        altitudeAccuracy: 0.0,
        heading: 0.0,
        headingAccuracy: 0.0,
        speed: 0.0,
        speedAccuracy: 0.0,
      );
      final coarsePos = Position(
        latitude: 11.6780,
        longitude: 78.1250,
        timestamp: DateTime.now(),
        accuracy: 250.0,
        altitude: 0.0,
        altitudeAccuracy: 0.0,
        heading: 0.0,
        headingAccuracy: 0.0,
        speed: 0.0,
        speedAccuracy: 0.0,
      );

      expect(loc.isAccuracyAcceptable(accuratePos), isTrue);
      expect(loc.isAccuracyAcceptable(coarsePos), isFalse);
      final distKm = loc.calculateDistanceKm(11.6780, 78.1250, 11.6643, 78.1460);
      expect(distKm, greaterThan(2.0));
      expect(distKm, lessThan(3.5));
    });
  });
}
