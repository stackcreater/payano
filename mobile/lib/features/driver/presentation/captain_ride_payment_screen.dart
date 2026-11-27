import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:dio/dio.dart';
import '../../../core/config/app_config.dart';
import '../../../core/services/auth_service.dart';

/// Payano Captain Ride Payment Screen
/// Triggered when a ride ends: displays locked fare, renders scannable QrImageView
/// from backend UPI URI, cash payment toggle, and confirm payment received button.
class CaptainRidePaymentScreen extends ConsumerStatefulWidget {
  final String rideId;
  final double fare;
  final String? upiUri;
  final String? riderName;

  const CaptainRidePaymentScreen({
    super.key,
    required this.rideId,
    this.fare = 85.00,
    this.upiUri,
    this.riderName,
  });

  @override
  ConsumerState<CaptainRidePaymentScreen> createState() =>
      _CaptainRidePaymentScreenState();
}

class _CaptainRidePaymentScreenState
    extends ConsumerState<CaptainRidePaymentScreen> {
  bool _paidViaCash = false;
  bool _isConfirming = false;
  String? _errorMessage;

  static const Color _primaryBlue = Color(0xFF1565C0);
  static const Color _accentNavy = Color(0xFF0D47A1);

  String get _effectiveUpiUri {
    if (widget.upiUri != null && widget.upiUri!.isNotEmpty) {
      return widget.upiUri!;
    }
    // Fallback: build standard NPCI deep link
    final user = ref.read(authServiceProvider).currentUser;
    final captainUpi = user?.email.contains('@') == false
        ? '${user?.name.toLowerCase().replaceAll(' ', '')}@okaxis'
        : 'ravi.captain@okaxis';
    final captainName = Uri.encodeComponent(user?.name ?? 'Payano Captain');
    final amount = widget.fare.toStringAsFixed(2);
    final note = Uri.encodeComponent('Payano Ride ${widget.rideId}');
    return 'upi://pay?pa=$captainUpi&pn=$captainName&am=$amount&cu=INR&tn=$note';
  }

  Future<void> _confirmPaymentReceived() async {
    setState(() {
      _isConfirming = true;
      _errorMessage = null;
    });

    try {
      final user = ref.read(authServiceProvider).currentUser;
      final driverId = user?.uid ?? 'driver_current';

      final dio = Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 6),
        receiveTimeout: const Duration(seconds: 6),
      ));

      final token = await ref.read(authServiceProvider).getStoredToken();
      final headers = <String, String>{};
      if (token != null) {
        headers['Authorization'] = 'Bearer $token';
      }

      final response = await dio.post(
        '${AppConfig.apiBaseUrl}/api/rides/${widget.rideId}/confirm-payment',
        data: {
          'driverId': driverId,
          'paymentReference': _paidViaCash ? 'CASH_COLLECTED' : 'UPI_VERIFIED',
          'notes': _paidViaCash ? 'Paid directly via Cash' : 'Paid directly via UPI P2P',
        },
        options: Options(headers: headers),
      );

      if (response.statusCode == 200) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                _paidViaCash
                    ? '💵 Cash payment verified! Ride completed.'
                    : '🎉 UPI payment confirmed! Ride closed.',
              ),
              backgroundColor: const Color(0xFF2E7D32),
            ),
          );
          // Return to captain dashboard
          context.go('/driver/home');
        }
      }
    } catch (e) {
      if (mounted) {
        String err = 'Failed to confirm payment. Please retry.';
        if (e is DioException && e.response?.data is Map) {
          err = e.response?.data['message'] ?? e.response?.data['detail'] ?? err;
        }
        setState(() => _errorMessage = err);
      }
    } finally {
      if (mounted) setState(() => _isConfirming = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        automaticallyImplyLeading: false,
        title: const Row(
          children: [
            Icon(Icons.two_wheeler_rounded, color: _primaryBlue, size: 24),
            SizedBox(width: 8),
            Text(
              'Trip Ended • Collect Payment',
              style: TextStyle(
                color: Colors.black87,
                fontWeight: FontWeight.bold,
                fontSize: 18,
              ),
            ),
          ],
        ),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 12.0),
          child: Column(
            children: [
              // Locked Fare Card
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [_primaryBlue, _accentNavy],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(20),
                  boxShadow: [
                    BoxShadow(
                      color: _primaryBlue.withValues(alpha: 0.25),
                      blurRadius: 16,
                      offset: const Offset(0, 8),
                    )
                  ],
                ),
                child: Column(
                  children: [
                    const Text(
                      'TOTAL FARE DUE',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: Colors.white70,
                        letterSpacing: 1.5,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '₹${widget.fare.toStringAsFixed(2)}',
                      style: const TextStyle(
                        fontSize: 40,
                        fontWeight: FontWeight.w900,
                        color: Colors.white,
                        letterSpacing: -1,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        'Ride #${widget.rideId.split('_').last} • Locked Fare',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 24),

              // UPI QR Card or Cash Notice
              AnimatedCrossFade(
                duration: const Duration(milliseconds: 250),
                crossFadeState: _paidViaCash
                    ? CrossFadeState.showSecond
                    : CrossFadeState.showFirst,
                firstChild: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: const Color(0xFFBBDEFB), width: 1.5),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.04),
                        blurRadius: 18,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  child: Column(
                    children: [
                      const Text(
                        'Rider Scan & Pay (Any UPI App)',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                          color: Colors.black87,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Google Pay • PhonePe • Paytm • BHIM',
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.grey.shade600,
                        ),
                      ),
                      const SizedBox(height: 16),
                      // Scannable QR code
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: Colors.grey.shade200),
                        ),
                        child: QrImageView(
                          data: _effectiveUpiUri,
                          version: QrVersions.auto,
                          size: 210.0,
                          eyeStyle: const QrEyeStyle(
                            eyeShape: QrEyeShape.square,
                            color: _primaryBlue,
                          ),
                          dataModuleStyle: const QrDataModuleStyle(
                            dataModuleShape: QrDataModuleShape.square,
                            color: _accentNavy,
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      const Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.shield_rounded,
                              size: 16, color: Color(0xFF2E7D32)),
                          SizedBox(width: 6),
                          Text(
                            '0% Commission • Money directly to your bank',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF2E7D32),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                secondChild: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(28),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE8F5E9),
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: const Color(0xFFA5D6A7), width: 1.5),
                  ),
                  child: Column(
                    children: [
                      Container(
                        width: 70,
                        height: 70,
                        decoration: const BoxDecoration(
                          shape: BoxShape.circle,
                          color: Color(0xFF2E7D32),
                        ),
                        child: const Icon(
                          Icons.payments_rounded,
                          color: Colors.white,
                          size: 38,
                        ),
                      ),
                      const SizedBox(height: 16),
                      const Text(
                        'Collect Exact Cash',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF1B5E20),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Please collect ₹${widget.fare.toStringAsFixed(2)} directly from the passenger before tapping confirm below.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 13,
                          color: Colors.grey.shade700,
                          height: 1.4,
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              const SizedBox(height: 20),

              // Paid via Cash Toggle
              Container(
                decoration: BoxDecoration(
                  color: const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.grey.shade300),
                ),
                child: SwitchListTile(
                  title: const Text(
                    'Paid via Cash',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                  subtitle: const Text(
                    'Toggle if passenger chose to pay in cash',
                    style: TextStyle(fontSize: 12),
                  ),
                  activeTrackColor: _primaryBlue.withValues(alpha: 0.5),
                  activeThumbColor: _primaryBlue,
                  value: _paidViaCash,
                  onChanged: (val) => setState(() => _paidViaCash = val),
                ),
              ),

              if (_errorMessage != null) ...[
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFEBEE),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFFFCDD2)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.error_outline,
                          color: Colors.red, size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _errorMessage!,
                          style: const TextStyle(color: Colors.red, fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              const SizedBox(height: 28),

              // Prominent Bottom Button: Confirm Payment Received
              SizedBox(
                width: double.infinity,
                height: 54,
                child: ElevatedButton.icon(
                  onPressed: _isConfirming ? null : _confirmPaymentReceived,
                  icon: _isConfirming
                      ? const SizedBox.shrink()
                      : const Icon(Icons.check_circle_rounded, size: 22),
                  label: _isConfirming
                      ? const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(
                            color: Colors.white,
                            strokeWidth: 2,
                          ),
                        )
                      : Text(
                          _paidViaCash
                              ? 'Confirm Cash Received (₹${widget.fare.toStringAsFixed(2)})'
                              : 'Confirm Payment Received',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF2E7D32),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                    elevation: 0,
                  ),
                ),
              ),
              const SizedBox(height: 16),
            ],
          ),
        ),
      ),
    );
  }
}
