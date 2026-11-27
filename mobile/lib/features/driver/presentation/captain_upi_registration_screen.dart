import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:dio/dio.dart';
import '../../../core/config/app_config.dart';
import '../../../core/services/auth_service.dart';

/// Payano Captain (Driver) UPI Registration Screen
/// Clean White-and-Blue UI Theme (#1565C0 Primary Blue, #FFFFFF Background)
class CaptainUpiRegistrationScreen extends ConsumerStatefulWidget {
  const CaptainUpiRegistrationScreen({super.key});

  @override
  ConsumerState<CaptainUpiRegistrationScreen> createState() =>
      _CaptainUpiRegistrationScreenState();
}

class _CaptainUpiRegistrationScreenState
    extends ConsumerState<CaptainUpiRegistrationScreen> {
  final _formKey = GlobalKey<FormState>();
  final _upiController = TextEditingController(text: 'ravi.captain@okaxis');
  final _nameController = TextEditingController(text: 'Ravi Kumar');
  final _phoneController = TextEditingController(text: '+91 98765 43210');

  bool _isLoading = false;
  String? _errorMessage;

  // Indian UPI bank handle quick-select chips
  final List<String> _upiSuffixes = [
    '@okaxis',
    '@ybl',
    '@oksbi',
    '@paytm',
    '@okhdfcbank',
    '@icici',
  ];

  static const Color _primaryBlue = Color(0xFF1565C0);
  static const Color _surfaceLight = Color(0xFFF8FAFC);
  static const Color _textNavy = Color(0xFF0D47A1);

  // Regex: 2 to 256 chars @ 2 to 64 chars bank handle
  static final RegExp _upiRegex =
      RegExp(r'^[a-zA-Z0-9.\-_]{2,256}@[a-zA-Z]{2,64}$');

  static const Set<String> _disallowedEmailDomains = {
    'gmail.com',
    'yahoo.com',
    'hotmail.com',
    'outlook.com',
    'icloud.com',
    'proton.me',
    'zoho.com',
    'live.com',
    'aol.com',
  };

  @override
  void initState() {
    super.initState();
    final user = ref.read(authServiceProvider).currentUser;
    if (user != null) {
      if (user.name.isNotEmpty) _nameController.text = user.name;
      if (user.phone.isNotEmpty) _phoneController.text = user.phone;
    }
  }

  @override
  void dispose() {
    _upiController.dispose();
    _nameController.dispose();
    _phoneController.dispose();
    super.dispose();
  }

  String? _validateUpiId(String? value) {
    if (value == null || value.trim().isEmpty) {
      return 'Please enter your Indian UPI ID';
    }
    final cleaned = value.trim();
    if (!_upiRegex.hasMatch(cleaned)) {
      return 'Invalid UPI ID format (e.g. name@okhdfcbank, captain@ybl)';
    }
    final handle = cleaned.split('@').last.toLowerCase();
    if (_disallowedEmailDomains.contains(handle)) {
      return 'Email domain @$handle is not a valid UPI bank handle';
    }
    return null;
  }

  void _applySuffix(String suffix) {
    final text = _upiController.text.trim();
    if (text.isEmpty) {
      _upiController.text = suffix;
    } else if (text.contains('@')) {
      final prefix = text.split('@').first;
      _upiController.text = '$prefix$suffix';
    } else {
      _upiController.text = '$text$suffix';
    }
    _upiController.selection = TextSelection.fromPosition(
      TextPosition(offset: _upiController.text.length),
    );
    setState(() {});
  }

  String _buildSampleUpiLink(String upiId, String name) {
    final encName = Uri.encodeComponent(name.trim());
    return 'upi://pay?pa=${upiId.trim()}&pn=$encName&cu=INR&tn=${Uri.encodeComponent("Payano Direct Captain Payment")}';
  }

  void _showQrPreviewModal() {
    final upi = _upiController.text.trim();
    final name = _nameController.text.trim().isNotEmpty
        ? _nameController.text.trim()
        : 'Payano Captain';

    final validationError = _validateUpiId(upi);
    if (validationError != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(validationError),
          backgroundColor: Colors.red.shade700,
        ),
      );
      return;
    }

    final upiDeepLink = _buildSampleUpiLink(upi, name);

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        padding: const EdgeInsets.all(24),
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 48,
              height: 5,
              decoration: BoxDecoration(
                color: Colors.grey.shade300,
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.qr_code_2_rounded,
                    color: _primaryBlue, size: 28),
                const SizedBox(width: 8),
                Text(
                  'Captain Payment QR',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                    color: Colors.grey.shade900,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Riders will scan this code to pay directly to your bank account with zero fees.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
            ),
            const SizedBox(height: 20),
            // White QR container card with soft border & shadow
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: const Color(0xFFBBDEFB), width: 1.5),
                boxShadow: [
                  BoxShadow(
                    color: _primaryBlue.withValues(alpha: 0.08),
                    blurRadius: 20,
                    offset: const Offset(0, 8),
                  )
                ],
              ),
              child: QrImageView(
                data: upiDeepLink,
                version: QrVersions.auto,
                size: 210.0,
                eyeStyle: const QrEyeStyle(
                  eyeShape: QrEyeShape.square,
                  color: _primaryBlue,
                ),
                dataModuleStyle: const QrDataModuleStyle(
                  dataModuleShape: QrDataModuleShape.square,
                  color: Color(0xFF0D47A1),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(
                color: const Color(0xFFE3F2FD),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.account_balance_wallet_rounded,
                      size: 18, color: _primaryBlue),
                  const SizedBox(width: 8),
                  Text(
                    upi,
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                      color: _textNavy,
                      letterSpacing: 0.5,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              height: 50,
              child: ElevatedButton(
                onPressed: () => Navigator.pop(ctx),
                style: ElevatedButton.styleFrom(
                  backgroundColor: _primaryBlue,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  elevation: 0,
                ),
                child: const Text(
                  'Looks Good, Continue',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _submitRegistration() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final user = ref.read(authServiceProvider).currentUser;
      final userId = user?.uid ?? 'cap_${DateTime.now().millisecondsSinceEpoch}';
      final dio = Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 5),
        receiveTimeout: const Duration(seconds: 5),
      ));

      final payload = {
        'userId': userId,
        'name': _nameController.text.trim(),
        'phone': _phoneController.text.trim(),
        'upi_id': _upiController.text.trim(),
        'vehicleType': 'Scooter',
        'makeModel': 'Honda Activa 6G',
      };

      final response = await dio.post(
        '${AppConfig.apiBaseUrl}/api/captains/register',
        data: payload,
      );

      if (response.statusCode == 200 || response.statusCode == 201) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                  '✅ UPI Registered! You can now accept direct P2P payments.'),
              backgroundColor: Color(0xFF2E7D32),
            ),
          );
          context.go('/driver/home');
        }
      }
    } catch (e) {
      if (mounted) {
        String err = 'Registration failed. Please check your network.';
        if (e is DioException && e.response?.data is Map) {
          err = e.response?.data['message'] ??
              e.response?.data['detail'] ??
              err;
        }
        setState(() => _errorMessage = err);
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new_rounded,
              color: Colors.black87, size: 20),
          onPressed: () => context.pop(),
        ),
        title: const Text(
          'Captain UPI Registration',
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
          padding: const EdgeInsets.all(24.0),
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Header badge
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE3F2FD),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFBBDEFB)),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.bolt_rounded, color: _primaryBlue, size: 18),
                      SizedBox(width: 6),
                      Text(
                        'Zero Gateway Fee • 100% Direct P2P Payment',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: _primaryBlue,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                const Text(
                  'Setup Your Direct UPI',
                  style: TextStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.w800,
                    color: Colors.black87,
                    letterSpacing: -0.5,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Every rupee paid by the passenger goes straight to your personal UPI bank account with zero platform commission deductions.',
                  style: TextStyle(
                    fontSize: 14,
                    color: Colors.grey.shade600,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 24),

                // Name field
                Text(
                  'Captain Full Name',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: Colors.grey.shade800,
                  ),
                ),
                const SizedBox(height: 8),
                TextFormField(
                  controller: _nameController,
                  decoration: InputDecoration(
                    hintText: 'Enter name linked to bank account',
                    filled: true,
                    fillColor: _surfaceLight,
                    prefixIcon: const Icon(Icons.person_outline,
                        color: _primaryBlue, size: 20),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: Colors.grey.shade300),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: Colors.grey.shade300),
                    ),
                  ),
                ),
                const SizedBox(height: 20),

                // UPI field
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Indian UPI ID (VPA)',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: Colors.grey.shade800,
                      ),
                    ),
                    const Text(
                      'Required',
                      style: TextStyle(
                          fontSize: 12,
                          color: _primaryBlue,
                          fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextFormField(
                  controller: _upiController,
                  validator: _validateUpiId,
                  keyboardType: TextInputType.emailAddress,
                  style: const TextStyle(
                      fontWeight: FontWeight.w600, color: _textNavy),
                  decoration: InputDecoration(
                    hintText: 'e.g. ravi.captain@okaxis',
                    filled: true,
                    fillColor: _surfaceLight,
                    prefixIcon: const Icon(Icons.account_balance_rounded,
                        color: _primaryBlue, size: 20),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: Colors.grey.shade300),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: Colors.grey.shade300),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide:
                          const BorderSide(color: _primaryBlue, width: 2),
                    ),
                  ),
                ),
                const SizedBox(height: 12),

                // Quick-select suffix chips
                Text(
                  'Quick-select bank handle:',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: _upiSuffixes.map((suffix) {
                    final isCurrent = _upiController.text.endsWith(suffix);
                    return ChoiceChip(
                      label: Text(suffix),
                      selected: isCurrent,
                      selectedColor: const Color(0xFFBBDEFB),
                      backgroundColor: _surfaceLight,
                      labelStyle: TextStyle(
                        fontSize: 12,
                        fontWeight:
                            isCurrent ? FontWeight.bold : FontWeight.w500,
                        color: isCurrent ? _textNavy : Colors.grey.shade700,
                      ),
                      onSelected: (_) => _applySuffix(suffix),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 24),

                // Preview QR Action Button
                OutlinedButton.icon(
                  onPressed: _showQrPreviewModal,
                  icon: const Icon(Icons.qr_code_scanner_rounded, size: 20),
                  label: const Text(
                    'Preview My Payment QR',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: _primaryBlue,
                    side: const BorderSide(color: _primaryBlue, width: 1.5),
                    minimumSize: const Size(double.infinity, 50),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),

                if (_errorMessage != null) ...[
                  const SizedBox(height: 16),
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
                            style: const TextStyle(
                                color: Colors.red, fontSize: 13),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],

                const SizedBox(height: 32),

                // Submit button
                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: ElevatedButton(
                    onPressed: _isLoading ? null : _submitRegistration,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _primaryBlue,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                      elevation: 0,
                    ),
                    child: _isLoading
                        ? const SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(
                              color: Colors.white,
                              strokeWidth: 2,
                            ),
                          )
                        : const Text(
                            'Save & Register UPI',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
