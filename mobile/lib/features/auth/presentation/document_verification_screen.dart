import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/config/app_config.dart';
import '../../../shared/models/user_model.dart';
import '../../../core/services/auth_service.dart';
import '../../../core/services/verification_upload_service.dart';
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
  bool _isRefreshingStatus = false;
  bool _showDriverReview = false;
  String? _error;

  // Picked XFile & bytes per doc type (for preview + retry)
  final Map<String, XFile> _pickedFiles = {};
  final Map<String, Uint8List> _pickedBytes = {};
  // Confirmed Upstash Blob metadata per doc type (source of truth from FastAPI)
  final Map<String, Map<String, dynamic>> _confirmedDocs = {};
  // Real upload progress (0.0..1.0) & per-doc error/loading state
  final Map<String, double> _uploadProgress = {};
  final Set<String> _uploadingKeys = {};
  final Map<String, String> _failedKeys = {};
  bool _isRestoring = true;
  final VerificationUploadService _uploadService = VerificationUploadService();

  static const _blue = Color(0xFF1565C0);
  static const _navy = Color(0xFF0D47A1);

  @override
  void initState() {
    super.initState();
    // Pre-warm Render backend while user selects documents
    Dio(BaseOptions(connectTimeout: const Duration(seconds: 10)))
        .get(AppConfig.apiBaseUrl)
        .catchError((_) => Response(requestOptions: RequestOptions()));
    _restoreDocumentStatus();
  }

  Future<void> _restoreDocumentStatus() async {
    final user = _user;
    if (user == null || user.uid.isEmpty) {
      if (mounted) setState(() => _isRestoring = false);
      return;
    }
    try {
      final res = _isDriver
          ? await _uploadService.getDriverDocumentsStatus()
          : await _uploadService.getPassengerDocumentsStatus();
      final docs = res['documents'];
      if (docs is Map && mounted) {
        setState(() {
          docs.forEach((k, v) {
            if (v is Map) {
              final mapVal = Map<String, dynamic>.from(v);
              if ((mapVal['uploadStatus']?.toString().toUpperCase() == 'UPLOADED' ||
                      mapVal['key'] != null) &&
                  mapVal['key']?.toString().isNotEmpty == true) {
                final uiKey = _backendKeyToUiKey(k.toString());
                _confirmedDocs[uiKey] = mapVal;
                _uploadProgress[uiKey] = 1.0;
              }
            }
          });
          final upi = res['upiId']?.toString();
          if (upi != null && upi.isNotEmpty && _upiCtrl.text.isEmpty) {
            _upiCtrl.text = upi;
          }
          _isRestoring = false;
        });
      } else if (mounted) {
        setState(() => _isRestoring = false);
      }
    } catch (_) {
      if (mounted) setState(() => _isRestoring = false);
    }
  }

  String _backendKeyToUiKey(String backendKey) {
    switch (backendKey) {
      case 'id_front':
        return 'studentIdFront';
      case 'id_back':
        return 'studentIdBack';
      case 'vehicle_rc':
        return 'vehicleRc';
      default:
        return backendKey;
    }
  }

  String _uiKeyToBackendDocType(String uiKey) {
    switch (uiKey) {
      case 'studentIdFront':
        return 'id_front';
      case 'studentIdBack':
        return 'id_back';
      case 'vehicleRc':
        return 'vehicle_rc';
      default:
        return uiKey;
    }
  }

  @override
  void dispose() {
    _upiCtrl.dispose();
    super.dispose();
  }

  // ── Helpers ───────────────────────────────────────────────────────────────

  UserModel? get _user => ref.read(currentUserProvider);
  bool get _isDriver => _user?.role == UserRole.driver;

  List<_DocItem> get _driverDocs => [
        const _DocItem('photo', 'Profile Photo', Icons.person_outline, 'Clear selfie'),
        const _DocItem('aadhaar', 'Aadhaar Card', Icons.credit_card_outlined,
            'Front & back scan'),
        const _DocItem('license', 'Driving Licence', Icons.drive_eta_outlined,
            'Valid DL – front side'),
        const _DocItem('vehicleRc', 'Vehicle RC', Icons.directions_bike_outlined,
            'Registration certificate'),
      ];

  List<_DocItem> get _riderDocs => [
        const _DocItem('studentIdFront', 'Student / ID Card (Front)',
            Icons.school_outlined, 'Front side of college or workplace ID'),
        const _DocItem('studentIdBack', 'Student / ID Card (Back)',
            Icons.badge_outlined, 'Back side of college or workplace ID'),
      ];

  List<_DocItem> get _activeDocs => _isDriver ? _driverDocs : _riderDocs;

  bool get _allDocsConfirmed {
    for (final d in _activeDocs) {
      if (!_confirmedDocs.containsKey(d.key)) return false;
    }
    if (_isDriver && _upiCtrl.text.trim().isEmpty) return false;
    return true;
  }

  // ── Pick image ────────────────────────────────────────────────────────────

  Future<void> _pickImage(String key) async {
    if (kIsWeb) {
      await _pickFromSource(key, ImageSource.gallery);
      return;
    }
    if (!mounted) return;
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.camera_alt_outlined, color: _blue),
                title: const Text('Take Photo'),
                subtitle: const Text('Use your mobile camera'),
                onTap: () {
                  Navigator.pop(ctx);
                  _pickFromSource(key, ImageSource.camera);
                },
              ),
              ListTile(
                leading: const Icon(Icons.photo_library_outlined, color: _blue),
                title: const Text('Upload Image'),
                subtitle: const Text('Choose from gallery'),
                onTap: () {
                  Navigator.pop(ctx);
                  _pickFromSource(key, ImageSource.gallery);
                },
              ),
              ListTile(
                leading: const Icon(Icons.upload_file_outlined, color: _blue),
                title: const Text('Choose File / Document'),
                subtitle: const Text('Select PDF, PNG, or JPG'),
                onTap: () {
                  Navigator.pop(ctx);
                  _pickDocumentFile(key);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _pickFromSource(String key, ImageSource source) async {
    try {
      final picker = ImagePicker();
      final XFile? file = await picker.pickImage(
        source: source,
        imageQuality: 75,
        maxWidth: 1600,
      );
      if (file == null) return;
      await _uploadPickedFile(key, file);
    } catch (e) {
      setState(() => _error = 'Could not access ${source == ImageSource.camera ? "camera" : "gallery"}: $e');
    }
  }

  Future<void> _pickDocumentFile(String key) async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['pdf', 'png', 'jpg', 'jpeg'],
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;
      final picked = result.files.first;
      final xfile = picked.bytes != null
          ? XFile.fromData(picked.bytes!, name: picked.name)
          : XFile(picked.path!);
      await _uploadPickedFile(key, xfile);
    } catch (e) {
      setState(() => _error = 'Could not pick file: $e');
    }
  }

  Future<void> _uploadPickedFile(String key, XFile xfile) async {
    final bytes = await xfile.readAsBytes();
    if (bytes.length > 5 * 1024 * 1024) {
      setState(() {
        _failedKeys[key] = 'File exceeds 5 MB limit.';
        _error = 'File exceeds 5 MB limit.';
      });
      return;
    }

    setState(() {
      _pickedFiles[key] = xfile;
      _pickedBytes[key] = bytes;
      _confirmedDocs.remove(key);
      _failedKeys.remove(key);
      _uploadingKeys.add(key);
      _uploadProgress[key] = 0.05;
      _error = null;
    });

    try {
      final docType = _uiKeyToBackendDocType(key);
      final res = _isDriver
          ? await _uploadService.uploadDriverDocument(
              documentType: docType,
              file: xfile,
              onProgress: (p) {
                if (mounted) setState(() => _uploadProgress[key] = p);
              },
            )
          : await _uploadService.uploadPassengerDocument(
              documentType: docType,
              file: xfile,
              onProgress: (p) {
                if (mounted) setState(() => _uploadProgress[key] = p);
              },
            );

      // Safely extract document metadata from response without overwriting the Blob storage key
      final Map<String, dynamic> docMeta = (res['document'] is Map)
          ? Map<String, dynamic>.from(res['document'] as Map)
          : <String, dynamic>{};
      final existingKey = docMeta['key']?.toString() ?? '';
      if (existingKey.isEmpty && res['documentId'] != null) {
        docMeta['key'] = res['documentId'].toString();
      }

      if (!mounted) return;
      setState(() {
        _uploadingKeys.remove(key);
        _uploadProgress[key] = 1.0;
        _confirmedDocs[key] = docMeta;
        _failedKeys.remove(key);
      });
    } catch (e) {
      if (!mounted) return;
      final msg = e.toString().replaceFirst('Exception: ', '');
      setState(() {
        _uploadingKeys.remove(key);
        _uploadProgress[key] = 0.0;
        _failedKeys[key] = msg;
        _error = msg;
      });
    }
  }

  // ── Submit via FastAPI -> Upstash Blob confirmation -> Firestore Admin SDK ─

  Future<void> _submit() async {
    if (!_allDocsConfirmed) {
      setState(() => _error = 'Please upload all required documents and wait for confirmation.');
      return;
    }
    if (_isDriver && !_showDriverReview) {
      if (!(_upiFormKey.currentState?.validate() ?? false)) return;
      setState(() {
        _error = null;
        _showDriverReview = true;
      });
      return;
    }

    setState(() {
      _isSubmitting = true;
      _error = null;
    });

    try {
      final user = _user!;
      if (_isDriver) {
        await _uploadService.submitDriverDocuments(upiId: _upiCtrl.text.trim());
      } else {
        await _uploadService.submitPassengerDocuments();
      }

      final now = DateTime.now();
      final updatedUser = _isDriver
          ? user.copyWith(
              aadhaarStatus: DocStatus.uploaded,
              licenseStatus: DocStatus.uploaded,
              vehicleRcStatus: DocStatus.uploaded,
              photoStatus: DocStatus.uploaded,
              upiId: _upiCtrl.text.trim(),
              verificationStatus: 'pending',
              studentVerificationStatus: 'pending',
              rejectionReason: '',
              verificationUpdatedAt: now,
            )
          : user.copyWith(
              studentIdStatus: DocStatus.uploaded,
              studentVerificationStatus: 'pending',
              rejectionReason: '',
              verificationUpdatedAt: now,
            );

      ref.read(authServiceProvider).updateLocalUser(updatedUser);
      ref.read(authStateProvider.notifier).updateProfile(updatedUser);

      final targetRoute = updatedUser.role == UserRole.driver ? '/driver/home' : '/home';
      debugPrint(
        '[DocVerify] Submit OK uid=${updatedUser.uid} role=${updatedUser.role.name} '
        'verificationStatus=${updatedUser.verificationStatus} -> $targetRoute',
      );

      if (!mounted) return;
      setState(() => _isSubmitting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Documents submitted successfully for verification!'),
          backgroundColor: Color(0xFF10B981),
        ),
      );
      context.go(targetRoute);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSubmitting = false;
        _error = e.toString().replaceFirst('Exception: ', '');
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

    if (user != null && (user.isVerificationApproved || user.isVerificationPending)) {
      return _buildReadOnlyStatusScaffold(
        user: user,
        isDriver: isDriver,
        cardW: cardW,
        isApproved: user.isVerificationApproved,
      );
    }

    return PopScope(
      canPop: user?.documentsSubmitted ?? false, // Block back navigation until docs submitted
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
                          if (user != null && user.isVerificationRejected)
                            _buildRejectionBanner(user.rejectionReason),
                          if (_error != null) _buildError(),
                          if (isDriver && _showDriverReview)
                            _buildDriverReviewCard(user!)
                          else ...[
                            ..._activeDocs.map((doc) => _buildDocCard(doc)),
                            if (isDriver) ...[
                              const SizedBox(height: 20),
                              _buildUpiSection(),
                            ],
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
                  color: Colors.white.withValues(alpha: 0.2),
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
                          color: Colors.white.withValues(alpha: 0.85), fontSize: 13),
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
    int done = _confirmedDocs.length;
    double progressSum = 0.0;
    for (final d in _activeDocs) {
      if (_confirmedDocs.containsKey(d.key)) {
        progressSum += 1.0;
      } else {
        progressSum += (_uploadProgress[d.key] ?? 0.0);
      }
    }
    if (_isDriver && _upiCtrl.text.trim().isNotEmpty) {
      done++;
      progressSum += 1.0;
    }
    final pct = total == 0 ? 0.0 : (progressSum / total).clamp(0.0, 1.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
                _isRestoring
                    ? 'Checking uploaded documents...'
                    : '$done / $total uploaded',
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
            value: _isRestoring ? null : pct,
            backgroundColor: Colors.white24,
            valueColor: const AlwaysStoppedAnimation<Color>(Colors.white),
            minHeight: 6,
          ),
        ),
      ],
    );
  }

  Widget _buildError() {
    final isAuthError = _error!.contains('401') ||
        _error!.toLowerCase().contains('token') ||
        _error!.toLowerCase().contains('log in again');
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFEE2E2),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFFCA5A5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.error_outline, color: Color(0xFFDC2626), size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _error!,
                  style: const TextStyle(color: Color(0xFFDC2626), fontSize: 13),
                ),
              ),
            ],
          ),
          if (isAuthError) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () async {
                  await ref.read(authServiceProvider).signOut();
                  ref.read(authStateProvider.notifier).clearUser();
                  if (mounted) context.go('/login');
                },
                icon: const Icon(Icons.login, size: 16, color: Color(0xFFDC2626)),
                label: const Text(
                  'Log in again',
                  style: TextStyle(color: Color(0xFFDC2626), fontWeight: FontWeight.w700),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildDocCard(_DocItem doc) {
    final confirmed = _confirmedDocs.containsKey(doc.key);
    final uploading = _uploadingKeys.contains(doc.key);
    final failedMsg = _failedKeys[doc.key];
    final progress = _uploadProgress[doc.key] ?? 0.0;
    final hasFileOrConfirmed = confirmed || _pickedFiles.containsKey(doc.key);
    final confirmedMeta = _confirmedDocs[doc.key];
    final fileName = _pickedFiles[doc.key]?.name ??
        confirmedMeta?['fileName']?.toString() ??
        '';
    final isPdf = fileName.toLowerCase().endsWith('.pdf') ||
        confirmedMeta?['mimeType'] == 'application/pdf';

    return GestureDetector(
      onTap: uploading ? null : () => _pickImage(doc.key),
      child: Container(
        margin: const EdgeInsets.only(top: 14),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: confirmed
              ? const Color(0xFFEFF6FF)
              : (failedMsg != null ? const Color(0xFFFEF2F2) : Colors.white),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: failedMsg != null
                ? const Color(0xFFEF4444)
                : (confirmed ? _blue : const Color(0xFFE2E8F0)),
            width: (confirmed || failedMsg != null) ? 1.5 : 1,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.04),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Column(
          children: [
            Row(
              children: [
                GestureDetector(
                  onTap: hasFileOrConfirmed ? () => _previewDocument(doc.key, doc.title, isPdf) : null,
                  child: Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: confirmed
                          ? _blue.withValues(alpha: 0.1)
                          : const Color(0xFFF1F5F9),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: hasFileOrConfirmed
                        ? _buildThumbnail(doc.key, isPdf)
                        : Icon(doc.icon, color: const Color(0xFF64748B), size: 24),
                  ),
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
                            color: confirmed ? _navy : const Color(0xFF1E293B),
                          )),
                      const SizedBox(height: 2),
                      Text(
                        uploading
                            ? 'Uploading to Upstash Blob... ${(progress * 100).toInt()}%'
                            : (failedMsg != null
                                ? failedMsg
                                : (confirmed && fileName.isNotEmpty
                                    ? 'Uploaded • $fileName'
                                    : doc.hint)),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: failedMsg != null
                              ? const Color(0xFFDC2626)
                              : const Color(0xFF64748B),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (uploading)
                  SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                      value: progress > 0 ? progress : null,
                      strokeWidth: 2.5,
                      color: _blue,
                    ),
                  )
                else if (failedMsg != null && _pickedFiles.containsKey(doc.key))
                  TextButton.icon(
                    onPressed: () => _uploadPickedFile(doc.key, _pickedFiles[doc.key]!),
                    icon: const Icon(Icons.refresh, size: 16, color: Color(0xFFDC2626)),
                    label: const Text('Retry',
                        style: TextStyle(fontSize: 12, color: Color(0xFFDC2626))),
                  )
                else
                  Icon(
                    confirmed ? Icons.check_circle : Icons.upload_file_outlined,
                    color: confirmed ? Colors.green : const Color(0xFF94A3B8),
                    size: 22,
                  ),
              ],
            ),
            if (uploading) ...[
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: progress > 0 ? progress : null,
                  backgroundColor: const Color(0xFFE2E8F0),
                  valueColor: const AlwaysStoppedAnimation<Color>(_blue),
                  minHeight: 4,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _previewDocument(String key, String title, bool isPdf) async {
    final bytes = _pickedBytes[key];
    if (!isPdf && bytes != null) {
      if (!mounted) return;
      showDialog(
        context: context,
        builder: (ctx) => Dialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(title,
                          style: const TextStyle(fontWeight: FontWeight.w700)),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 420),
                child: Image.memory(bytes, fit: BoxFit.contain),
              ),
              const SizedBox(height: 12),
            ],
          ),
        ),
      );
      return;
    }

    final blobKey = _confirmedDocs[key]?['key']?.toString();
    if (blobKey != null && blobKey.isNotEmpty) {
      try {
        final url = await _uploadService.getSignedDocumentUrl(blobKey);
        await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Could not open preview: $e')),
          );
        }
      }
    }
  }

  Widget _buildThumbnail(String key, bool isPdf) {
    if (isPdf) {
      return const Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.picture_as_pdf, color: Color(0xFFDC2626), size: 22),
          Text('PDF', style: TextStyle(fontSize: 9, fontWeight: FontWeight.w700)),
        ],
      );
    }
    final bytes = _pickedBytes[key];
    if (bytes != null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Image.memory(bytes, fit: BoxFit.cover),
      );
    }
    if (_confirmedDocs.containsKey(key)) {
      return const Icon(Icons.verified_outlined, color: _blue, size: 24);
    }
    return const Icon(Icons.image_outlined);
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

  Widget _buildDriverReviewCard(UserModel user) {
    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? const Color(0xFF1E293B)
            : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: Theme.of(context).brightness == Brightness.dark
              ? const Color(0xFF334155)
              : const Color(0xFFE2E8F0),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Review Your Application',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: Theme.of(context).brightness == Brightness.dark
                        ? Colors.white
                        : _navy,
                  )),
              TextButton.icon(
                onPressed: () => setState(() => _showDriverReview = false),
                icon: const Icon(Icons.edit, size: 16),
                label: const Text('Edit'),
              ),
            ],
          ),
          const Divider(),
          Text('Name: ${user.name}',
              style: TextStyle(
                fontSize: 14,
                color: Theme.of(context).brightness == Brightness.dark
                    ? Colors.white
                    : const Color(0xFF0F172A),
              )),
          const SizedBox(height: 4),
          Text('Phone: ${user.phone}',
              style: TextStyle(
                fontSize: 14,
                color: Theme.of(context).brightness == Brightness.dark
                    ? Colors.white70
                    : const Color(0xFF334155),
              )),
          if (user.email.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text('Email: ${user.email}',
                style: TextStyle(
                  fontSize: 14,
                  color: Theme.of(context).brightness == Brightness.dark
                      ? Colors.white70
                      : const Color(0xFF334155),
                )),
          ],
          const SizedBox(height: 4),
          Text('UPI ID: ${_upiCtrl.text.trim()}',
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: _blue)),
          const SizedBox(height: 12),
          Text('Uploaded Documents',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: Theme.of(context).brightness == Brightness.dark
                    ? Colors.white
                    : const Color(0xFF0F172A),
              )),
          const SizedBox(height: 6),
          ..._activeDocs.map((d) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    const Icon(Icons.check_circle, color: Colors.green, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                        child: Text(
                            '${d.title} (${_pickedFiles[d.key]?.name ?? _confirmedDocs[d.key]?['fileName'] ?? "Uploaded"})',
                            style: TextStyle(
                              fontSize: 13,
                              color: Theme.of(context).brightness == Brightness.dark
                                  ? Colors.white70
                                  : const Color(0xFF334155),
                            ))),
                  ],
                ),
              )),
        ],
      ),
    );
  }

  Widget _buildSubmitButton() {
    final canSubmit =
        _allDocsConfirmed && !_isSubmitting && _uploadingKeys.isEmpty;
    return SizedBox(
      width: double.infinity,
      child: ElevatedButton(
        onPressed: canSubmit ? _submit : null,
        style: ElevatedButton.styleFrom(
          backgroundColor: _blue,
          foregroundColor: Colors.white,
          disabledBackgroundColor: const Color(0xFF93C5FD),
          disabledForegroundColor: Colors.white,
          minimumSize: const Size(double.infinity, 54),
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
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
            : Text(
                _isDriver && _showDriverReview
                    ? 'Submit Application →'
                    : 'Submit Documents →',
                textAlign: TextAlign.center,
                style: const TextStyle(
                    fontSize: 16,
                    height: 1.2,
                    fontWeight: FontWeight.w700,
                    color: Colors.white),
              ),
      ),
    );
  }

  Widget _buildRejectionBanner(String reason) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFEF2F2),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFFECACA)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline, color: Color(0xFFDC2626), size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Verification Rejected',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF991B1B),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  reason.isNotEmpty
                      ? reason
                      : 'Please upload clear documents and resubmit for verification.',
                  style: const TextStyle(fontSize: 12, color: Color(0xFFB91C1C)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildReadOnlyStatusScaffold({
    required UserModel user,
    required bool isDriver,
    required double cardW,
    required bool isApproved,
  }) {
    final title = isDriver ? 'Driver Verification' : 'Student Verification';
    final statusLabel = isApproved ? 'Status: Verified' : 'Status: Pending Review';
    final message = isApproved
        ? (isDriver
            ? 'Your driver documents have been successfully verified.'
            : 'Your student identity has been successfully verified.')
        : 'Your documents have been submitted and are currently under review.';

    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Color(0xFF0F172A)),
          onPressed: () {
            if (context.canPop()) {
              context.pop();
            } else {
              context.go(isDriver ? '/driver/home' : '/home');
            }
          },
        ),
        title: Text(
          title,
          style: const TextStyle(
            color: Color(0xFF0F172A),
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      body: SafeArea(
        child: Center(
          child: SizedBox(
            width: cardW,
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 84,
                    height: 84,
                    decoration: BoxDecoration(
                      color: isApproved
                          ? const Color(0xFFDCFCE7)
                          : const Color(0xFFFEF3C7),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      isApproved
                          ? Icons.check_circle_rounded
                          : Icons.hourglass_top_rounded,
                      size: 46,
                      color: isApproved
                          ? const Color(0xFF16A34A)
                          : const Color(0xFFD97706),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF0F172A),
                        ),
                      ),
                      if (isApproved) ...[
                        const SizedBox(width: 8),
                        const Icon(
                          Icons.check_circle,
                          color: Color(0xFF16A34A),
                          size: 22,
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                    decoration: BoxDecoration(
                      color: isApproved
                          ? const Color(0xFFDCFCE7)
                          : const Color(0xFFFEF3C7),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      statusLabel,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: isApproved
                            ? const Color(0xFF15803D)
                            : const Color(0xFFB45309),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    message,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 15,
                      color: Color(0xFF475569),
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 32),
                  if (!isApproved) ...[
                    SizedBox(
                      width: double.infinity,
                      height: 48,
                      child: OutlinedButton(
                        onPressed: _isRefreshingStatus
                            ? null
                            : () async {
                                setState(() => _isRefreshingStatus = true);
                                try {
                                  await ref
                                      .read(authServiceProvider)
                                      .reloadUser(user.uid, preferredRole: user.role);
                                  final refreshed =
                                      ref.read(authServiceProvider).currentUser;
                                  if (refreshed != null) {
                                    ref
                                        .read(authStateProvider.notifier)
                                        .setUser(refreshed);
                                  }
                                } finally {
                                  if (mounted) {
                                    setState(() => _isRefreshingStatus = false);
                                  }
                                }
                              },
                        style: OutlinedButton.styleFrom(
                          backgroundColor: Colors.white,
                          side: const BorderSide(color: _blue, width: 1.5),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_isRefreshingStatus)
                              const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: _blue,
                                ),
                              )
                            else
                              const Icon(Icons.refresh_rounded,
                                  color: _blue, size: 20),
                            const SizedBox(width: 8),
                            const Flexible(
                              child: Text(
                                'Refresh Status',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: _blue,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  SizedBox(
                    width: double.infinity,
                    height: 50,
                    child: ElevatedButton(
                      onPressed: () {
                        if (context.canPop()) {
                          context.pop();
                        } else {
                          context.go(isDriver ? '/driver/home' : '/home');
                        }
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _blue,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        elevation: 0,
                      ),
                      child: const Text(
                        'Back to Home',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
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
}

// ── Data class ────────────────────────────────────────────────────────────────
class _DocItem {
  final String key;
  final String title;
  final IconData icon;
  final String hint;
  const _DocItem(this.key, this.title, this.icon, this.hint);
}
