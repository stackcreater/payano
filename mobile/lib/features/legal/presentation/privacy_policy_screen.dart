import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

class PrivacyPolicyScreen extends StatelessWidget {
  const PrivacyPolicyScreen({super.key});

  void _handleBack(BuildContext context) {
    if (context.canPop()) {
      context.pop();
    } else if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    } else {
      context.go('/login');
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = isDark ? const Color(0xFF0B111E) : const Color(0xFFF8FAFC);
    final cardColor = isDark ? const Color(0xFF1E293B) : Colors.white;
    final borderColor = isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0);
    final titleColor = isDark ? Colors.white : const Color(0xFF0F172A);
    final bodyColor = isDark ? const Color(0xFFCBD5E1) : const Color(0xFF334155);
    final mutedColor = isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);

    return Scaffold(
      backgroundColor: bgColor,
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: const Text(
          'Privacy Policy',
          style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18),
        ),
        centerTitle: false,
        elevation: 0,
        backgroundColor: cardColor,
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: TextButton.icon(
              onPressed: () => _handleBack(context),
              icon: const Icon(Icons.arrow_back_rounded, size: 18, color: Color(0xFF2563EB)),
              label: const Text(
                'Back',
                style: TextStyle(
                  color: Color(0xFF2563EB),
                  fontWeight: FontWeight.w700,
                  fontSize: 14,
                ),
              ),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: cardColor,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: borderColor),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'PAYANO Privacy Policy',
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w800,
                        color: titleColor,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Effective Date: December 28, 2026',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: mutedColor),
                    ),
                    const SizedBox(height: 18),
                    ..._sections.map((section) => Padding(
                          padding: const EdgeInsets.only(bottom: 18),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                section.title,
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: titleColor,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                section.body,
                                style: TextStyle(
                                  fontSize: 14,
                                  height: 1.55,
                                  color: bodyColor,
                                ),
                              ),
                            ],
                          ),
                        )),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  static const List<_PolicySection> _sections = [
    _PolicySection(
      '1. Introduction',
      'PAYANO provides a ride-booking platform connecting Passengers ("Payani") and Drivers ("Paakan") across Android, iOS, and Web. This Privacy Policy explains what personal, location, vehicle, document, and payment-related information PAYANO collects, how it is stored and shared, and the choices available to you.',
    ),
    _PolicySection(
      '2. Information We Collect',
      'We collect only the information needed to create accounts, verify participants, match rides, track active trips, deliver notifications, and maintain ride/earnings records. Depending on your role, this includes account details, GPS coordinates, uploaded verification documents, profile photos, and ride transaction metadata.',
    ),
    _PolicySection(
      '3. Passenger Information (Payani)',
      'When you register and use PAYANO as a Payani (Passenger), we collect your full name, phone number, email address, username, pickup location, destination coordinates and addresses, ride requests, and ride history. Optional student or identity verification documents may also be submitted for account verification.',
    ),
    _PolicySection(
      '4. Driver Information (Paakan)',
      'When you register and use PAYANO as a Paakan (Driver), we collect your full name, phone number, email address, username, public Paakan ID (e.g., PAY0001), vehicle details (type, model, registration number, color), verification documents, profile photo, UPI ID for peer-to-peer ride payments, and ride/earnings history.',
    ),
    _PolicySection(
      '5. Account Registration and Authentication',
      'PAYANO uses Firebase Authentication and our FastAPI backend to authenticate users and manage role-based sessions. Passwords are never stored in plain text or in local device preferences. On Android and iOS, if you enable Biometric Authentication, PAYANO uses your device operating system\'s native fingerprint or Face ID prompt to unlock your existing session without accessing or storing any biometric data.',
    ),
    _PolicySection(
      '6. Location and GPS Information',
      'PAYANO uses device GPS and our configured map/location services (Mappls and platform location APIs) to determine pickup and drop-off points, calculate distances and estimated fares, detect arrival within pickup and destination geofences, and provide live ride tracking during active trips. Location sharing stops when a ride ends or is cancelled.',
    ),
    _PolicySection(
      '7. Ride Booking and Ride History',
      'When a ride is booked, PAYANO stores the ride ID, passenger UID, assigned driver UID, pickup and destination coordinates, ride lifecycle status, OTP verification state, timestamps, fare breakdown, and completion records in Firebase Firestore so both Payani and Paakan can view trip status and history.',
    ),
    _PolicySection(
      '8. Driver Documents and Verification',
      'Paakan applicants submit verification documents such as Driving Licence, Vehicle Registration Certificate (RC), Aadhaar/ID documents, and profile photos. Administrators review document metadata and verification status (pending, approved, or rejected) before a Paakan account is eligible to accept ride requests.',
    ),
    _PolicySection(
      '9. Profile Photos and Uploaded Documents',
      'Actual image and PDF files (profile photos, student IDs, driving licences, vehicle RCs, and identity documents) are uploaded through our FastAPI backend to Upstash Blob Storage. Binary image or document files are not stored in Firebase Firestore; Firestore stores only file metadata, upload status, verification status, and storage references.',
    ),
    _PolicySection(
      '10. Payment and UPI Information',
      'PAYANO supports direct peer-to-peer (P2P) UPI QR payments between Payani and Paakan using the Paakan\'s registered UPI ID (`upi://pay` URI), as well as cash collection where applicable. Direct UPI QR payments are not automatically settled or verified by a third-party payment gateway webhook; payment reference submission and Paakan confirmation are recorded in Firestore alongside the Paakan wallet ledger.',
    ),
    _PolicySection(
      '11. Notifications and Firebase Cloud Messaging',
      'PAYANO uses Firebase Cloud Messaging (FCM) and an in-app `notifications` collection to send ride lifecycle alerts, including ride acceptance, pickup arrival, ride-specific OTP delivery to the Payani, ride start, destination arrival, payment requests, and completion confirmations.',
    ),
    _PolicySection(
      '12. Firebase and Cloud Storage',
      'PAYANO operates using Firebase Authentication, Firebase Firestore (for user profiles, ride records, notifications, and wallet ledger metadata), Firebase Cloud Messaging, Upstash Blob Storage (for uploaded documents and profile images), a Python FastAPI backend, and Mappls/platform location services.',
    ),
    _PolicySection(
      '13. How We Use Your Information',
      'We use your data to authenticate accounts, verify Payani and Paakan eligibility, match nearby rides, compute fares, deliver ride OTPs exclusively to the assigned passenger, display live trip progress, record earnings and wallet transactions, prevent duplicate submissions, and maintain platform safety.',
    ),
    _PolicySection(
      '14. Data Sharing Between Passengers and Drivers',
      'To fulfill a ride, PAYANO shares relevant trip information between the assigned Payani and Paakan: Payani sees the Paakan\'s name, phone number, profile photo, vehicle details, live location, and UPI payment QR details; Paakan sees the Payani\'s name, pickup/destination details, and live trip status. Ride OTPs are sent only to the Payani and are never shown on the Paakan screen prior to verification.',
    ),
    _PolicySection(
      '15. Data Security',
      'Sensitive credentials and storage tokens (such as Upstash Blob credentials and Firebase Admin credentials) remain strictly on the backend. Protected API endpoints require authenticated tokens, session identifiers on mobile devices are stored in secure platform storage, and Firestore security rules restrict unauthorized access.',
    ),
    _PolicySection(
      '16. Data Retention and Deletion',
      'Account profiles, ride records, payment references, and wallet ledger entries are retained as long as your account remains active or as required for operational, audit, and dispute-resolution purposes. You may request account or document deletion through support channels.',
    ),
    _PolicySection(
      '17. User Rights',
      'You may view and update your profile information, change your password, toggle optional settings such as Biometric Authentication (Android/iOS) or location sharing, and request access to or deletion of your personal data.',
    ),
    _PolicySection(
      '18. Children\'s Privacy',
      'PAYANO is intended for eligible campus and adult commuters. We do not knowingly collect personal information from children under the applicable minimum age without appropriate authorization.',
    ),
    _PolicySection(
      '19. Third-Party Services',
      'PAYANO integrates with Google Firebase (Authentication, Firestore, Cloud Messaging), Upstash (Blob Storage and Redis), Mappls / platform mapping services, and external UPI apps launched on your device when you choose to pay via UPI.',
    ),
    _PolicySection(
      '20. Changes to This Privacy Policy',
      'We may update this Privacy Policy from time to time to reflect operational, legal, or technical updates. Any updates will be published on this in-app Privacy Policy page with a revised Effective Date.',
    ),
    _PolicySection(
      '21. Contact Information',
      'If you have questions or requests regarding this Privacy Policy, please contact:\n'
      'Organization: [Company Legal Name Placeholder]\n'
      'Email: payano.official@gmail.com\n'
      'Phone: [Support Phone Placeholder]\n'
      'Address: [Registered Office Address Placeholder]',
    ),
  ];
}

class _PolicySection {
  final String title;
  final String body;
  const _PolicySection(this.title, this.body);
}
