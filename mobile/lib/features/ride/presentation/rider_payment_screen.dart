import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import '../../../core/config/app_config.dart';

/// Payano Rider Direct P2P UPI Payment Screen
/// Clean white-and-blue theme (#1565C0 Primary Blue, #FFFFFF Background)
/// - Accepts rideId, driverName, driverUpiId, fareAmount, and upiUri from RIDE_PAYMENT_DUE
/// - Displays a crisp white card with locked fare (₹85.00), captain info & centered QrImageView
/// - Primary blue "Pay via UPI App" button launches upiUri via launchUrl(..., mode: LaunchMode.externalApplication)
/// - Listens to WebSocket stream for RIDE_CLOSED event to automatically navigate to Trip Receipt & Rating
class RiderPaymentScreen extends ConsumerStatefulWidget {
  final String rideId;
  final String driverName;
  final String driverUpiId;
  final double fareAmount;
  final String? upiUri;

  const RiderPaymentScreen({
    super.key,
    required this.rideId,
    this.driverName = 'Payano Captain',
    this.driverUpiId = 'captain@oksbi',
    this.fareAmount = 85.00,
    this.upiUri,
  });

  @override
  ConsumerState<RiderPaymentScreen> createState() => _RiderPaymentScreenState();
}

class _RiderPaymentScreenState extends ConsumerState<RiderPaymentScreen> {
  WebSocketChannel? _wsChannel;
  StreamSubscription? _wsSubscription;
  bool _isLaunching = false;
  String _statusMessage = 'Waiting for Captain to verify payment...';

  static const Color _primaryBlue = Color(0xFF1565C0);
  static const Color _accentNavy = Color(0xFF0D47A1);

  String get _effectiveUpiUri {
    if (widget.upiUri != null && widget.upiUri!.isNotEmpty) {
      return widget.upiUri!;
    }
    final name = Uri.encodeComponent(widget.driverName);
    final upi = widget.driverUpiId;
    final fare = widget.fareAmount.toStringAsFixed(2);
    final note = Uri.encodeComponent('Payano Ride ${widget.rideId}');
    return 'upi://pay?pa=$upi&pn=$name&am=$fare&cu=INR&tn=$note';
  }

  @override
  void initState() {
    super.initState();
    _connectRideWebSocket();
  }

  void _connectRideWebSocket() {
    try {
      final apiUrl = AppConfig.apiBaseUrl;
      String wsBaseUrl = kIsWeb ? 'ws://localhost:8000' : 'ws://10.0.2.2:8000';
      if (apiUrl.startsWith('https://')) {
        wsBaseUrl = apiUrl.replaceFirst('https://', 'wss://');
      } else if (apiUrl.startsWith('http://')) {
        wsBaseUrl = apiUrl.replaceFirst('http://', 'ws://');
      }

      final wsUri = Uri.parse('$wsBaseUrl/ws/ride/${widget.rideId}');
      _wsChannel = WebSocketChannel.connect(wsUri);

      _wsSubscription = _wsChannel?.stream.listen((rawMessage) {
        if (!mounted) return;
        try {
          final data = json.decode(rawMessage.toString());
          final event = data['event'] ?? data['type'];
          final messageRideId = data['rideId'];

          if ((messageRideId == null || messageRideId == widget.rideId) &&
              (event == 'RIDE_CLOSED' ||
               event == 'payment_confirmed' ||
               data['payment_status'] == 'COMPLETED' ||
               data['status'] == 'COMPLETED')) {
            _handleRideClosed(data);
          }
        } catch (_) {}
      }, onError: (_) {
        if (mounted) {
          setState(() {
            _statusMessage = 'Awaiting payment confirmation from Captain...';
          });
        }
      });
    } catch (_) {}
  }

  void _handleRideClosed(dynamic data) {
    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('🎉 Payment verified by Captain! Here is your receipt.'),
        backgroundColor: Color(0xFF2E7D32),
        duration: Duration(seconds: 2),
      ),
    );

    final paidAt = (data is Map ? data['paidAt'] : null) ??
        DateTime.now().toIso8601String();

    // Auto-navigate to trip complete receipt & rating
    context.go('/ride-complete', extra: {
      'rideId': widget.rideId,
      'fare': widget.fareAmount,
      'driverName': widget.driverName,
      'paymentMethod': 'UPI_P2P',
      'paidAt': paidAt,
    });
  }

  Future<void> _payViaUpiApp() async {
    setState(() => _isLaunching = true);
    final uriStr = _effectiveUpiUri;

    try {
      final uri = Uri.parse(uriStr);
      final canLaunch = await canLaunchUrl(uri);

      if (canLaunch) {
        await launchUrl(
          uri,
          mode: LaunchMode.externalApplication,
        );
      } else {
        // Fallback: Attempt external application launch directly
        final launched = await launchUrl(
          uri,
          mode: LaunchMode.externalApplication,
        );
        if (!launched && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'No UPI application (GPay, PhonePe, Paytm) detected. Please scan the QR code using any UPI app.',
              ),
              backgroundColor: Color(0xFFC62828),
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not launch UPI app: $e. Please scan the QR code above.'),
            backgroundColor: const Color(0xFFC62828),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLaunching = false);
    }
  }

  @override
  void dispose() {
    _wsSubscription?.cancel();
    _wsChannel?.sink.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        automaticallyImplyLeading: false,
        title: const Text(
          'Pay Ride Fare',
          style: TextStyle(
            color: Colors.black87,
            fontWeight: FontWeight.bold,
            fontSize: 18,
          ),
        ),
        centerTitle: true,
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 12.0),
          child: Column(
            children: [
              // ── Header Fare Card ───────────────────────────────────────
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(22),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [_primaryBlue, _accentNavy],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: BorderRadius.circular(22),
                  boxShadow: [
                    BoxShadow(
                      color: _primaryBlue.withValues(alpha: 0.28),
                      blurRadius: 18,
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
                      '₹${widget.fareAmount.toStringAsFixed(2)}',
                      style: const TextStyle(
                        fontSize: 42,
                        fontWeight: FontWeight.w900,
                        color: Colors.white,
                        letterSpacing: -1,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        'Ride #${widget.rideId.split('_').last} • Direct P2P Payment',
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

              const SizedBox(height: 20),

              // ── Crisp White QR & Captain Details Card ───────────────────
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(22),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: const Color(0xFFBBDEFB), width: 1.5),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.04),
                      blurRadius: 20,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: Column(
                  children: [
                    // Captain Info Row
                    Row(
                      children: [
                        const CircleAvatar(
                          radius: 22,
                          backgroundColor: Color(0xFFE3F2FD),
                          child: Icon(Icons.two_wheeler_rounded,
                              color: _primaryBlue, size: 24),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                widget.driverName,
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.black87,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'UPI: ${widget.driverUpiId}',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: _accentNavy,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: const Color(0xFFE8F5E9),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Row(
                            children: [
                              Icon(Icons.verified_rounded, size: 14, color: Color(0xFF2E7D32)),
                              SizedBox(width: 4),
                              Text(
                                'Verified',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xFF2E7D32),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),

                    const SizedBox(height: 20),

                    // Centered QR Code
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

                    const SizedBox(height: 12),
                    Text(
                      'Scan using any UPI App (GPay, PhonePe, Paytm)',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: Colors.grey.shade600,
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 20),

              // ── Primary Action Button: Pay via UPI App ──────────────────
              SizedBox(
                width: double.infinity,
                height: 54,
                child: ElevatedButton.icon(
                  onPressed: _isLaunching ? null : _payViaUpiApp,
                  icon: _isLaunching
                      ? const SizedBox.shrink()
                      : const Icon(Icons.open_in_new_rounded, size: 20),
                  label: _isLaunching
                      ? const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(
                            color: Colors.white,
                            strokeWidth: 2,
                          ),
                        )
                      : const Text(
                          'Pay via UPI App',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _primaryBlue,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                    elevation: 0,
                  ),
                ),
              ),

              const SizedBox(height: 20),

              // ── Live WebSocket Status Pill ──────────────────────────────
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                decoration: BoxDecoration(
                  color: const Color(0xFFF1F5F9),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: _primaryBlue,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _statusMessage,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Colors.grey.shade700,
                        ),
                      ),
                    ),
                  ],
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
