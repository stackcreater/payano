import 'dart:io';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../../shared/models/user_model.dart';
import '../../../core/services/auth_service.dart';
import '../../../core/providers/auth_state_provider.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Document Verification Screen
// Covers: Rider (payani) → student ID upload
//         Driver (paakan) → Aadhaar + License + Vehicle RC + Photo + UPI ID
// ─────────────────────────────────────────────────────────────────────────────

class DocumentVerificationScreen extends ConsumerStatefulWidget {
  const DocumentVerificationScreen({super.key});

  @override
  ConsumerState<DocumentVerificationScreen> createState() =>
      _DocumentVerificationScreenState();
}

class _DocumentVerificationScreenState
    extends ConsumerState<DocumentVerificationScreen> {
  final _upiCtrl = TextEditingController();
  final _upiFormKey = GlobalKey<FormState>();

  bool _isSubmitting = false;
  String? _error;
  int _currentStep = 0;

  // Picked file paths / bytes per doc type
  final Map<String, dynamic> _pickedFiles = {};

  static const _blue = Color(0xFF1565C0);
  static const _navy = Color(0xFF0D47A1);

  @override
  void dispose() {
    _upiCtrl.dispose();
    super.dispose();
  }

  // ── Helpers ───────────────────────────────────────────────────────────────

  UserModel? get _user => ref.read(currentUserProvider);
  bool get _isDriver => _user?.role == UserRole.driver;

  List<_DocItem> get _driverDocs => [
        _DocItem('photo', 'Profile Photo', Icons.person_outline, 'Clear selfie'),
        _DocItem('aadhaar', 'Aadhaar Card', Icons.credit_card_outlined,
            'Front & back scan'),
        _DocItem('license', 'Driving Licence', Icons.drive_eta_outlined,
            'Valid DL – front side'),
        _DocItem('vehicleRc', 'Vehicle RC', Icons.directions_bike_outlined,
            'Registration certificate'),
      ];

  List<_DocItem> get _riderDocs => [
        _DocItem('studentId', 'Student / ID Card', Icons.school_outlined,
            'Valid college or workplace ID'),
      ];

  List<_DocItem> get _activeDocs => _isDriver ? _driverDocs : _riderDocs;

  bool get _allDocsPicked {
    for (final d in _activeDocs) {
      if (!_pickedFiles.containsKey(d.key)) return false;
    }
    if (_isDriver && _upiCtrl.text.trim().isEmpty) return false;
    return true;
  }

  // ── Pick image ────────────────────────────────────────────────────────────

  Future<void> _pickImage(String key) async {
    try {
      final picker = ImagePicker();
      final XFile? file =
          await picker.pickImage(source: ImageSource.gallery, imageQuality: 80);
      if (file == null) return;
      setState(() {
        if (kIsWeb) {
          _pickedFiles[key] = file; // XFile for web
        } else {
          _pickedFiles[key] = File(file.path);
        }
      });
    } catch (e) {
      setState(() => _error = 'Could not pick image: $e');
    }
  }

  // ── Submit ────────────────────────────────────────────────────────────────

  Future<void> _submit() async {
    if (!_allDocsPicked) {
      setState(() => _error = 'Please upload all required documents');
      return;
    }
    if (_isDriver) {
      if (!(_upiFormKey.currentState?.validate() ?? false)) return;
    }
    setState(() {
      _isSubmitting = true;
      _error = null;
    });

    try {
      final user = _user!;
      final uid = user.uid;
      final collection = _isDriver ? 'drivers' : 'users';

      // Build Firestore update
      final Map<String, dynamic> update = {
        'studentVerificationStatus': 'submitted',
        'updatedAt': DateTime.now().toIso8601String(),
      };

      DocStatus _statusUploaded = DocStatus.uploaded;

      if (_isDriver) {
        update['aadhaarStatus'] = 'uploaded';
        update['licenseStatus'] = 'uploaded';
        update['vehicleRcStatus'] = 'uploaded';
        update['photoStatus'] = 'uploaded';
        update['upiId'] = _upiCtrl.text.trim();
        update['upiVerified'] = false;
        update['verificationStatus'] = 'pending';
      } else {
        update['studentIdStatus'] = 'uploaded';
        update['studentVerificationStatus'] = 'submitted';
      }

      // Persist to Firestore
      await FirebaseFirestore.instance
          .collection(collection)
          .doc(uid)
          .set(update, SetOptions(merge: true));

      // Reload full profile into AuthService
      await ref.read(authServiceProvider).reloadUser(uid);

      if (!mounted) return;

      // AuthStateNotifier will auto-update via stream.
      // Redirect based on role.
      if (_isDriver) {
        context.go('/driver/home');
      } else {
        context.go('/home');
      }
    } catch (e) {
      setState(() {
        _isSubmitting = false;
        _error = 'Submission failed: $e';
      });
    }
  }

  // ── UI ────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProvider);
    final isDriver = user?.role == UserRole.driver;
    final sw = MediaQuery.of(context).size.width;
    final cardW = sw > 480 ? 480.0 : sw;

    return PopScope(
      canPop: false, // Block back navigation until docs submitted
      child: Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          child: Center(
            child: SizedBox(
              width: cardW,
              child: Column(
                children: [
                  _buildHeader(isDriver),
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const SizedBox(height: 8),
                          if (_error != null) _buildError(),
                          ..._activeDocs.map((doc) => _buildDocCard(doc)),
                          if (isDriver) ...[
                            const SizedBox(height: 20),
                            _buildUpiSection(),
                          ],
                          const SizedBox(height: 28),
                          _buildSubmitButton(),
                          const SizedBox(height: 32),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(bool isDriver) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [_navy, _blue],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.2),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.verified_user_outlined,
                    color: Colors.white, size: 24),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isDriver
                          ? 'paakan Verification'
                          : 'payani Verification',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      isDriver
                          ? 'Upload your documents to start accepting rides'
                          : 'Upload your ID to start booking rides',
                      style: TextStyle(
                          color: Colors.white.withOpacity(0.85), fontSize: 13),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          _buildProgressBar(),
        ],
      ),
    );
  }

  Widget _buildProgressBar() {
    final total = _activeDocs.length + (_isDriver ? 1 : 0);
    int done = _pickedFiles.length;
    if (_isDriver && _upiCtrl.text.trim().isNotEmpty) done++;
    final pct = total == 0 ? 0.0 : (done / total).clamp(0.0, 1.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('$done / $total uploaded',
                style: const TextStyle(color: Colors.white70, fontSize: 12)),
            Text('${(pct * 100).toInt()}%',
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w600)),
          ],
        ),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: pct,
            backgroundColor: Colors.white24,
            valueColor: const AlwaysStoppedAnimation<Color>(Colors.white),
            minHeight: 6,
          ),
        ),
      ],
    );
  }

  Widget _buildError() {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFEE2E2),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFFCA5A5)),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline, color: Color(0xFFDC2626), size: 18),
          const SizedBox(width: 8),
          Expanded(
              child: Text(_error!,
                  style: const TextStyle(
                      color: Color(0xFFDC2626), fontSize: 13))),
        ],
      ),
    );
  }

  Widget _buildDocCard(_DocItem doc) {
    final picked = _pickedFiles.containsKey(doc.key);
    return GestureDetector(
      onTap: () => _pickImage(doc.key),
      child: Container(
        margin: const EdgeInsets.only(top: 14),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: picked ? const Color(0xFFEFF6FF) : Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: picked ? _blue : const Color(0xFFE2E8F0),
            width: picked ? 1.5 : 1,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.04),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Row(
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: picked
                    ? _blue.withOpacity(0.1)
                    : const Color(0xFFF1F5F9),
                borderRadius: BorderRadius.circular(10),
              ),
              child: picked
                  ? _buildThumbnail(doc.key)
                  : Icon(doc.icon, color: const Color(0xFF64748B), size: 24),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(doc.title,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: picked ? _navy : const Color(0xFF1E293B),
                      )),
                  const SizedBox(height: 2),
                  Text(doc.hint,
                      style: const TextStyle(
                          fontSize: 12, color: Color(0xFF64748B))),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(
              picked ? Icons.check_circle : Icons.upload_file_outlined,
              color: picked ? Colors.green : const Color(0xFF94A3B8),
              size: 22,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildThumbnail(String key) {
    final f = _pickedFiles[key];
    if (f == null) return const Icon(Icons.image_outlined);
    if (!kIsWeb && f is File) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Image.file(f, fit: BoxFit.cover),
      );
    }
    // Web: show check icon (no File access)
    return const Icon(Icons.check_circle, color: Colors.green, size: 28);
  }

  Widget _buildUpiSection() {
    return Form(
      key: _upiFormKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('UPI ID (paakan Payment)',
              style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF1E293B))),
          const SizedBox(height: 4),
          const Text(
            'Riders will scan your QR to pay directly. Must be a valid UPI handle.',
            style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
          ),
          const SizedBox(height: 10),
          TextFormField(
            controller: _upiCtrl,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              hintText: 'e.g. ravi.captain@okaxis',
              prefixIcon:
                  const Icon(Icons.account_balance_wallet_outlined, size: 20),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: _blue, width: 1.5),
              ),
            ),
            validator: (v) {
              if (v == null || v.trim().isEmpty) return 'UPI ID is required';
              final upiRegex = RegExp(
                  r'^[a-zA-Z0-9.\-_]{2,256}@[a-zA-Z]{2,64}$');
              if (!upiRegex.hasMatch(v.trim())) {
                return 'Invalid UPI ID format (e.g. name@okaxis)';
              }
              final emailDomains = [
                'gmail', 'yahoo', 'hotmail', 'outlook', 'rediffmail'
              ];
              final handle = v.trim().split('@').last.toLowerCase();
              if (emailDomains.any((d) => handle.startsWith(d))) {
                return 'Email domains not allowed. Use a UPI handle like @okaxis, @ybl';
              }
              return null;
            },
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            children: ['@okaxis', '@ybl', '@oksbi', '@paytm']
                .map(
                  (suffix) => ActionChip(
                    label: Text(suffix,
                        style:
                            const TextStyle(fontSize: 12, color: _blue)),
                    backgroundColor: const Color(0xFFEFF6FF),
                    side: const BorderSide(color: _blue),
                    onPressed: () {
                      final base = _upiCtrl.text
                          .split('@')
                          .first
                          .trim();
                      _upiCtrl.text = '$base$suffix';
                      setState(() {});
                    },
                  ),
                )
                .toList(),
          ),
        ],
      ),
    );
  }

  Widget _buildSubmitButton() {
    return SizedBox(
      width: double.infinity,
      height: 52,
      child: ElevatedButton(
        onPressed: (_allDocsPicked && !_isSubmitting) ? _submit : null,
        style: ElevatedButton.styleFrom(
          backgroundColor: _blue,
          disabledBackgroundColor: const Color(0xFF93C5FD),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          elevation: 0,
        ),
        child: _isSubmitting
            ? const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                    strokeWidth: 2.5, color: Colors.white),
              )
            : const Text(
                'Submit Documents →',
                style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: Colors.white),
              ),
      ),
    );
  }
}

// ── Data class ────────────────────────────────────────────────────────────────
class _DocItem {
  final String key;
  final String title;
  final IconData icon;
  final String hint;
  const _DocItem(this.key, this.title, this.icon, this.hint);
}
