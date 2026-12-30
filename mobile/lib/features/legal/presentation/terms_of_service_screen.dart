import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

class TermsOfServiceScreen extends StatelessWidget {
  const TermsOfServiceScreen({super.key});

  void _handleClose(BuildContext context) {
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
          'Terms of Service',
          style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18),
        ),
        centerTitle: false,
        elevation: 0,
        backgroundColor: cardColor,
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: IconButton(
              onPressed: () => _handleClose(context),
              tooltip: 'Close',
              icon: Icon(
                Icons.close_rounded,
                size: 22,
                color: isDark ? Colors.white : const Color(0xFF0F172A),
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
                      'PAYANO Terms of Service',
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w800,
                        color: titleColor,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Effective Date: December 29, 2026',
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

  static const List<_TermsSection> _sections = [
    _TermsSection(
      '1. Acceptance of Terms',
      'By creating an account or using the PAYANO mobile or web application, you agree to be bound by these Terms of Service and our Privacy Policy. If you do not agree, do not use PAYANO.',
    ),
    _TermsSection(
      '2. PAYANO Service Description',
      'PAYANO is a ride-coordination platform connecting Passengers ("Payani") with verified Drivers ("Paakan") for campus and local two-wheeler rides, including trip matching, live GPS tracking, ride OTP verification, and peer-to-peer payment coordination.',
    ),
    _TermsSection(
      '3. Payani Responsibilities',
      'Payani users must provide accurate registration details, complete required student/identity verification, be present at the selected pickup point, share the ride OTP only with the assigned Paakan upon arrival, and settle the agreed ride fare upon trip completion.',
    ),
    _TermsSection(
      '4. Paakan Responsibilities',
      'Paakan users must hold valid driving licences, vehicle registration (RC), insurance where applicable, and an accurate UPI ID, maintain roadworthy two-wheeler safety gear (including helmets), follow traffic laws, verify ride OTPs before starting trips, and confirm payment truthfully.',
    ),
    _TermsSection(
      '5. Registration Requirements',
      'Users must register under their correct role (Payani or Paakan) with accurate name, email, username, and phone number. Duplicate, fraudulent, or impersonated accounts are prohibited.',
    ),
    _TermsSection(
      '6. Account Security',
      'You are responsible for safeguarding your password, device access, and optional Biometric Authentication lock (Android/iOS). Notify support immediately if you suspect unauthorized access.',
    ),
    _TermsSection(
      '7. Ride Booking Rules',
      'Ride requests are matched only with verified and available Paakan drivers. Estimated fares are calculated from pickup and destination coordinates using PAYANO\'s configured rate card.',
    ),
    _TermsSection(
      '8. Ride Cancellation',
      'Either party may cancel a ride prior to trip start in accordance with in-app cancellation flows. Repeated unjustified cancellations may lead to temporary restrictions.',
    ),
    _TermsSection(
      '9. OTP Verification',
      'Upon pickup arrival, a ride-specific OTP is delivered to the Payani. The Paakan must verify this OTP before starting the ride. Bypassing or falsifying OTP verification is strictly prohibited.',
    ),
    _TermsSection(
      '10. Driver Verification',
      'Paakan applicants must upload valid identity, licence, vehicle RC, and profile photo documents for administrative review before accepting ride requests.',
    ),
    _TermsSection(
      '11. UPI Payments',
      'Ride payments use direct peer-to-peer (P2P) UPI QR links generated from the assigned Paakan\'s registered UPI ID (or cash where selected). Payani and Paakan are responsible for verifying actual payment completion before closing a ride.',
    ),
    _TermsSection(
      '12. Wallet and Rewards',
      'Confirmed ride earnings and reward points are recorded in the Paakan wallet ledger via server-side transactions. PAYANO reserves the right to audit and reverse fraudulent or duplicate ledger entries.',
    ),
    _TermsSection(
      '13. Prohibited Activities',
      'Users must not upload forged documents, harass or endanger other users, manipulate GPS coordinates, abuse OTP or payment confirmation endpoints, or attempt unauthorized access to backend APIs or Firestore records.',
    ),
    _TermsSection(
      '14. Safety Guidelines',
      'Both Payani and Paakan must wear ISI-certified helmets where required, obey speed limits, and use the in-app SOS or support channels in an emergency.',
    ),
    _TermsSection(
      '15. Account Suspension',
      'PAYANO may suspend or terminate accounts that violate these Terms, fail document verification, engage in payment fraud, or compromise user safety.',
    ),
    _TermsSection(
      '16. Liability and Disclaimers',
      'PAYANO provides technology to coordinate rides on an "as-is" and "as-available" basis and is not liable for indirect, incidental, or third-party service interruptions beyond what is required by applicable law.',
    ),
    _TermsSection(
      '17. Changes to Terms',
      'PAYANO may update these Terms of Service periodically. Continued use of the application after updates constitutes acceptance of the revised Terms.',
    ),
    _TermsSection(
      '18. Contact Information',
      'For questions about these Terms of Service, contact:\n'
      'Organization: [Company Legal Name Placeholder]\n'
      'Email: payano.official@gmail.com\n'
      'Phone: [Support Phone Placeholder]\n'
      'Address: [Registered Office Address Placeholder]',
    ),
  ];
}

class _TermsSection {
  final String title;
  final String body;
  const _TermsSection(this.title, this.body);
}
