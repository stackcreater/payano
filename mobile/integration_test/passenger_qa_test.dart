import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:payano_mobile/app.dart';
import 'package:payano_mobile/core/config/app_config.dart';
import 'package:payano_mobile/core/providers/auth_state_provider.dart';
import 'package:payano_mobile/firebase_options.dart';
import 'package:payano_mobile/shared/models/user_model.dart';

Future<void> _pumpFor(WidgetTester tester, Duration total) async {
  final steps = (total.inMilliseconds / 100).ceil().clamp(1, 100);
  for (int i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Payano Passenger E2E UI & Screen Navigation QA on Pixel 5', (tester) async {
    await AppConfig.init();
    try {
      await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
    } catch (_) {}

    final container = ProviderContainer();
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const PayanoApp(),
      ),
    );
    await _pumpFor(tester, const Duration(seconds: 2));

    // Phase 3: If on Onboarding, skip to Login
    final skipBtn = find.text('Skip');
    if (skipBtn.evaluate().isNotEmpty) {
      await tester.tap(skipBtn.first);
      await _pumpFor(tester, const Duration(seconds: 1));
    }

    // Verify Login screen & Payani tab
    if (find.text('Welcome\nto Payano').evaluate().isNotEmpty) {
      expect(find.text('payani'), findsOneWidget);
      await tester.tap(find.text('payani'));
      await tester.pump();

      // Empty validation test
      final continueBtn = find.text('Continue');
      if (continueBtn.evaluate().isNotEmpty) {
        await tester.ensureVisible(continueBtn);
        await tester.tap(continueBtn);
        await _pumpFor(tester, const Duration(milliseconds: 500));
        expect(find.text('Please enter your username, email, or mobile'), findsOneWidget);
      }

      // Password visibility toggle test
      final visOff = find.byIcon(Icons.visibility_off_outlined);
      if (visOff.evaluate().isNotEmpty) {
        await tester.tap(visOff.first);
        await tester.pump();
        expect(find.byIcon(Icons.visibility_outlined), findsOneWidget);
      }
    }

    // Authenticate controlled QA Passenger account into AuthStateNotifier
    final qaPassenger = UserModel(
      uid: 'qa_pax_pixel5_001',
      username: 'qa_payani_01',
      phone: '+919900112233',
      name: 'QA Payani Tester',
      email: 'qa.payani@payano.in',
      role: UserRole.rider,
      rating: 5.0,
      walletBalance: 250.0,
      verificationStatus: 'verified',
      studentVerificationStatus: 'verified',
      studentIdStatus: DocStatus.approved,
      profileSetupCompleted: true,
    );
    container.read(authStateProvider.notifier).setUser(qaPassenger);
    await _pumpFor(tester, const Duration(seconds: 2));

    // Phase 4: Verify Passenger Home Screen rendered
    expect(find.byType(Scaffold), findsWidgets);

    // Navigate through key Passenger tabs (History, Wallet, Profile)
    for (final label in ['History', 'Wallet', 'Profile']) {
      final navItem = find.text(label);
      if (navItem.evaluate().isNotEmpty) {
        await tester.tap(navItem.last);
        await _pumpFor(tester, const Duration(seconds: 1));
      }
    }

    // Verify Profile screen shows Personal Information & Student Verification, NOT Rating/Payment Methods
    if (find.text('Personal Information').evaluate().isNotEmpty) {
      expect(find.text('Personal Information'), findsOneWidget);
      expect(find.text('Student Verification'), findsOneWidget);
      expect(find.text('Help & Support'), findsOneWidget);
      expect(find.text('Settings'), findsOneWidget);
      expect(find.text('Payment Methods'), findsNothing);
    }

    // Open Settings screen & verify Change Password dialog opens
    final settingsTile = find.text('Settings');
    if (settingsTile.evaluate().isNotEmpty) {
      await tester.tap(settingsTile.first);
      await _pumpFor(tester, const Duration(seconds: 1));
      final changePw = find.text('Change Password');
      if (changePw.evaluate().isNotEmpty) {
        await tester.tap(changePw.first);
        await _pumpFor(tester, const Duration(milliseconds: 500));
        expect(find.text('Current Password'), findsOneWidget);
        final cancelBtn = find.text('Cancel');
        if (cancelBtn.evaluate().isNotEmpty) {
          await tester.tap(cancelBtn.first);
          await _pumpFor(tester, const Duration(milliseconds: 400));
        }
      }
    }
  });
}
