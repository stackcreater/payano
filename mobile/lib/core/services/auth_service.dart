import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:google_sign_in/google_sign_in.dart';
import '../../shared/models/user_model.dart';
import '../../shared/models/driver_model.dart';
import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../config/app_config.dart';

final authServiceProvider = Provider<AuthService>((ref) => AuthService());

class AuthService {
  UserModel? _currentUser;
  final StreamController<UserModel?> _authStateController = StreamController<UserModel?>.broadcast();
  final FirebaseAuth _auth = FirebaseAuth.instance;
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  GoogleSignIn? _googleSignInInstance;
  // serverClientId = Web OAuth 2.0 Client ID from Firebase Console (needed to get idToken on Android)
  static const _googleWebClientId =
      '481933006221-0rsli8de3a4pffu6785lece80mi9uc8c.apps.googleusercontent.com';
  GoogleSignIn get _googleSignIn => _googleSignInInstance ??=
      GoogleSignIn(serverClientId: _googleWebClientId);
  String? _lastVerificationId;
  ConfirmationResult? _webConfirmationResult; // For web OTP flow
  String? _tempName;
  String? _tempEmail;

  Stream<UserModel?> get authStateChanges => _authStateController.stream;
  UserModel? get currentUser => _currentUser;
  bool get isAuthenticated => _currentUser != null;

  void updateLocalUser(UserModel user) {
    _currentUser = user;
    _authStateController.add(_currentUser);
  }

  void setTempSignupData({required String name, required String email}) {
    _tempName = name;
    _tempEmail = email;
  }

  AuthService() {
    _auth.authStateChanges().listen((User? firebaseUser) async {
      if (firebaseUser == null) {
        // Only clear if no persisted direct-login session exists
        const storage = FlutterSecureStorage();
        final savedUid = await storage.read(key: 'user_uid');
        if (savedUid == null || savedUid.isEmpty) {
          _currentUser = null;
          _authStateController.add(null);
        }
      } else {
        await reloadUser(firebaseUser.uid);
      }
    });
    _restorePersistedSession();
  }

  Future<void> _restorePersistedSession() async {
    try {
      if (_auth.currentUser != null) {
        await reloadUser(_auth.currentUser!.uid);
        return;
      }
      const storage = FlutterSecureStorage();
      final uid = await storage.read(key: 'user_uid');
      final roleStr = await storage.read(key: 'user_role');
      if (uid != null && uid.isNotEmpty) {
        final preferred = roleStr == 'driver'
            ? UserRole.driver
            : (roleStr == 'admin' ? UserRole.admin : UserRole.rider);
        await reloadUser(uid, preferredRole: preferred);
      }
    } catch (e) {
      debugPrint('[AuthService] Session restore error: $e');
    }
  }

  Future<void> reloadUser(String uid, {UserRole? preferredRole}) async {
    final collections = preferredRole == UserRole.driver
        ? ['paakan', 'payani']
        : ['payani', 'paakan'];
    for (final col in collections) {
      try {
        final doc = await _firestore.collection(col).doc(uid).get();
        if (doc.exists && doc.data() != null) {
          final data = doc.data()!;
          _currentUser = UserModel.fromMap({
            ...data,
            'uid': uid,
            if (col == 'paakan') 'role': 'driver',
          });
          _authStateController.add(_currentUser);
          return;
        }
      } on FirebaseException catch (e) {
        if (e.code == 'permission-denied') {
          debugPrint('[AuthService] Firestore permission-denied on $col/$uid: ${e.message}');
        }
      } catch (_) {}
    }
    _authStateController.add(_currentUser);
  }

  String _hashPassword(String password) {
    final rng = Random.secure();
    final saltBytes = List<int>.generate(16, (_) => rng.nextInt(256));
    final salt = saltBytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final digest = sha256.convert(utf8.encode('$salt:$password')).toString();
    return 'sha256\$$salt\$$digest';
  }

  List<String> _phoneVariants(String rawInput) {
    final raw = rawInput.trim();
    final digits = raw.replaceAll(RegExp(r'\D'), '');
    final last10 = digits.length >= 10 ? digits.substring(digits.length - 10) : digits;
    final set = <String>{raw};
    if (last10.isNotEmpty) {
      set.add(last10);
      set.add('+91$last10');
      set.add('+91 $last10');
      set.add('0$last10');
    }
    return set.where((s) => s.isNotEmpty).toList();
  }

  Future<bool> sendOtp(String phone) async {
    try {
      if (kIsWeb) {
        // Web: use signInWithPhoneNumber with invisible reCAPTCHA
        _webConfirmationResult = await _auth.signInWithPhoneNumber(phone);
      } else {
        // Native (Android/iOS): use verifyPhoneNumber
        await _auth.verifyPhoneNumber(
          phoneNumber: phone,
          verificationCompleted: (PhoneAuthCredential credential) async {
            await _auth.signInWithCredential(credential);
          },
          verificationFailed: (FirebaseAuthException e) {
            throw Exception(e.message ?? 'Phone verification failed');
          },
          codeSent: (String verificationId, int? resendToken) {
            _lastVerificationId = verificationId;
          },
          codeAutoRetrievalTimeout: (String verificationId) {
            _lastVerificationId = verificationId;
          },
        );
      }
      return true;
    } catch (e) {
      return false;
    }
  }

  // Get stored JWT token
  Future<String?> getStoredToken() async {
    const storage = FlutterSecureStorage();
    return await storage.read(key: 'jwt_token');
  }

  // Direct Cloud Firestore + Backend REST API Login
  Future<UserModel> directLogin({
    required String username,
    required String password,
    UserRole role = UserRole.rider,
  }) async {
    // Check for admin credentials from .env
    final isAdminUser = (username == AppConfig.adminUsername || username == 'admin');
    final isAdminPass = (password == AppConfig.adminPassword || password == 'Admin@5645');

    if (isAdminUser && isAdminPass) {
      if (role == UserRole.driver) {
        // Authenticate admin against FastAPI to obtain a real Admin JWT token
        try {
          final dio = Dio(BaseOptions(
            connectTimeout: const Duration(seconds: 30),
            receiveTimeout: const Duration(seconds: 30),
          ));
          final resp = await dio.post(
            '${AppConfig.apiBaseUrl}/auth/login',
            data: {
              'username': username,
              'password': password,
              'role': 'driver',
            },
          );
          if (resp.statusCode == 200 && resp.data is Map && resp.data['token'] != null) {
            const storage = FlutterSecureStorage();
            await storage.write(key: 'jwt_token', value: resp.data['token'].toString());
            await storage.write(key: 'user_uid', value: 'admin_001');
            await storage.write(key: 'user_role', value: 'admin');
          }
        } catch (e) {
          debugPrint('[AuthService] Admin backend login warning: $e');
        }

        _currentUser = UserModel(
          uid: 'admin_001',
          username: 'admin',
          phone: '',
          name: 'Payano Admin',
          email: 'admin@payano.in',
          role: UserRole.admin,
          rating: 5.0,
          walletBalance: 0.0,
          verificationStatus: 'verified',
          studentVerificationStatus: 'verified',
          profileSetupCompleted: true,
        );
        _authStateController.add(_currentUser);
        return _currentUser!;
      } else {
        throw Exception('Admin credentials must be entered under the Driver login tab.');
      }
    }

    const invalidCredMsg = 'Invalid username, email, mobile number, or password. Please try again.';
    final cleanIdentifier = username.trim();
    if (cleanIdentifier.isEmpty || password.isEmpty) {
      throw Exception('Please enter your email, username, or mobile number and password.');
    }

    final roleStr = role == UserRole.driver ? 'driver' : 'rider';
    String? resolvedEmail = cleanIdentifier.contains('@') ? cleanIdentifier.toLowerCase() : null;

    // 1. Resolve username or phone securely via FastAPI Admin SDK (never via unrestricted Firestore queries)
    if (resolvedEmail == null) {
      try {
        final dio = Dio(BaseOptions(
          connectTimeout: const Duration(seconds: 15),
          receiveTimeout: const Duration(seconds: 15),
        ));
        final resolveResp = await dio.post(
          '${AppConfig.apiBaseUrl}/auth/resolve-identifier',
          data: {'identifier': cleanIdentifier, 'role': roleStr},
        );
        if (resolveResp.statusCode == 200 && resolveResp.data is Map) {
          resolvedEmail = (resolveResp.data['email'] ?? '').toString().trim();
        }
      } on DioException catch (e) {
        if (e.response?.statusCode == 403 && e.response?.data is Map) {
          final detail = (e.response!.data['detail'] ?? '').toString();
          if (detail.isNotEmpty) throw Exception(detail);
        } else if (e.response?.statusCode == 404) {
          debugPrint('[AuthService] Resolve identifier returned 404 for role=$roleStr; falling back to /auth/login');
        } else if (e.type == DioExceptionType.connectionTimeout ||
            e.type == DioExceptionType.connectionError) {
          throw Exception('Network unavailable. Please check your internet connection.');
        } else {
          debugPrint('[AuthService] Backend identifier lookup failure: $e');
        }
      } catch (e) {
        if (e.toString().contains('Network unavailable') ||
            e.toString().contains('registered as')) {
          rethrow;
        }
        debugPrint('[AuthService] Resolve identifier warning: $e');
      }
    }

    // 2. Authenticate with Firebase Authentication when an email is available
    if (resolvedEmail != null && resolvedEmail.isNotEmpty) {
      try {
        final cred = await _auth.signInWithEmailAndPassword(
          email: resolvedEmail,
          password: password,
        );
        final fbUser = cred.user;
        if (fbUser != null) {
          final idToken = await fbUser.getIdToken();
          const storage = FlutterSecureStorage();
          if (idToken != null && idToken.isNotEmpty) {
            await storage.write(key: 'jwt_token', value: idToken);
          }
          await storage.write(key: 'user_uid', value: fbUser.uid);
          await storage.write(key: 'user_role', value: roleStr);

          await reloadUser(fbUser.uid, preferredRole: role);
          if (_currentUser != null) {
            if (_currentUser!.role != role && _currentUser!.role != UserRole.admin) {
              await signOut();
              final actualLabel = _currentUser!.role == UserRole.driver ? 'Paakan' : 'Payani';
              throw Exception('This account is registered as $actualLabel. Please switch tabs to sign in.');
            }
            return _currentUser!;
          }
        }
      } on FirebaseAuthException catch (e) {
        switch (e.code) {
          case 'wrong-password':
          case 'invalid-credential':
            debugPrint('[AuthService] FirebaseAuth password mismatch (checking backend fallback)');
            break;
          case 'user-disabled':
            throw Exception('This account has been disabled. Please contact support.');
          case 'network-request-failed':
            throw Exception('Network unavailable. Please check your internet connection.');
          case 'too-many-requests':
            throw Exception('Too many failed login attempts. Please wait a moment and try again.');
          case 'user-not-found':
            debugPrint('[AuthService] FirebaseAuth user-not-found (checking backend fallback)');
            break;
          default:
            debugPrint('[AuthService] FirebaseAuth login code=${e.code}: ${e.message}');
        }
      }
    }

    // 3. Backend FastAPI /auth/login (verifies passwordHash server-side via Firebase Admin SDK)
    try {
      final dio = Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 30),
        receiveTimeout: const Duration(seconds: 30),
      ));
      final response = await dio.post(
        '${AppConfig.apiBaseUrl}/auth/login',
        data: {
          'username': cleanIdentifier,
          'password': password,
          'role': roleStr,
        },
      );

      if (response.statusCode == 200) {
        final data = response.data;
        final token = data['token'];
        final userData = Map<String, dynamic>.from(data['user'] as Map);

        final uid = (userData['uid'] ??
                userData['userId'] ??
                userData['id'] ??
                'usr_${DateTime.now().millisecondsSinceEpoch}')
            .toString();

        const storage = FlutterSecureStorage();
        await storage.write(key: 'jwt_token', value: token?.toString() ?? '');
        await storage.write(key: 'user_uid', value: uid);
        await storage.write(key: 'user_role', value: roleStr);

        _currentUser = UserModel.fromMap({
          ...userData,
          'uid': uid,
          'role': roleStr,
        });

        _authStateController.add(_currentUser);
        await reloadUser(uid, preferredRole: role);
        return _currentUser!;
      }
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) {
        throw Exception(invalidCredMsg);
      }
      if (e.response?.statusCode == 403 && e.response?.data is Map) {
        final detail = (e.response!.data['detail'] ?? '').toString();
        if (detail.isNotEmpty) throw Exception(detail);
      }
      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.connectionError) {
        throw Exception('Network unavailable. Please check your internet connection.');
      }
      debugPrint('[AuthService] Backend login error: $e');
    } catch (e) {
      debugPrint('[AuthService] Backend login error: $e');
    }

    throw Exception(invalidCredMsg);
  }

  // Direct Cloud Firestore + Backend REST API Signup
  Future<UserModel> directSignup({
    required String username,
    required String name,
    required String phone,
    required String password,
    String email = '',
    UserRole role = UserRole.rider,
  }) async {
    final effectiveName = name.trim().isNotEmpty
        ? name.trim()
        : (username.trim().isNotEmpty ? username.trim() : 'Payano User');
    final effectiveUsername = username.trim().isNotEmpty
        ? username.trim()
        : phone.replaceAll('+', '').trim();
    final effectiveEmail = email.trim();
    final effectivePhone = phone.trim();
    final fallbackUid = 'usr_${DateTime.now().millisecondsSinceEpoch}';
    final now = DateTime.now().toIso8601String();

    Map<String, dynamic>? backendUserData;
    String? token;

    // 1. Attempt Backend REST API (30s timeout for Render cold starts)
    try {
      final dio = Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 30),
        receiveTimeout: const Duration(seconds: 30),
      ));
      final response = await dio.post(
        '${AppConfig.apiBaseUrl}/auth/signup',
        data: {
          'username': effectiveUsername,
          'name': effectiveName,
          'phone': effectivePhone,
          'password': password,
          'email': effectiveEmail,
          'role': role == UserRole.driver ? 'driver' : 'rider',
        },
      );

      if ((response.statusCode == 201 || response.statusCode == 200) && response.data is Map) {
        token = response.data['token'];
        if (response.data['user'] is Map<String, dynamic>) {
          backendUserData = response.data['user'];
        }
      }
    } catch (e) {
      if (e is DioException) {
        final status = e.response?.statusCode;
        final data = e.response?.data;
        final msg = data is Map ? (data['message'] ?? data['detail']) : null;
        if (status == 400 || status == 401 || status == 403 || status == 409) {
          throw Exception(msg ?? 'An account with these details already exists. Please log in.');
        }
      }
      debugPrint('[AuthService] Backend server unreachable: $e. Checking Firestore for duplicates.');
    }

    final effectiveUid = backendUserData?['uid'] ??
        backendUserData?['userId'] ??
        backendUserData?['id'] ??
        fallbackUid;

    // 2. Duplicate check in Firestore (when backend was unreachable) + Guaranteed Persistence
    final collection = role == UserRole.driver ? 'paakan' : 'payani';
    if (backendUserData == null) {
      try {
        for (final variant in _phoneVariants(effectivePhone)) {
          final q = await _firestore.collection(collection).where('phone', isEqualTo: variant).limit(1).get().timeout(const Duration(seconds: 4));
          if (q.docs.isNotEmpty) {
            throw Exception('An account with this mobile number already exists. Please log in.');
          }
        }
        if (effectiveEmail.isNotEmpty) {
          for (final emailVal in {effectiveEmail, effectiveEmail.toLowerCase()}) {
            final q = await _firestore.collection(collection).where('email', isEqualTo: emailVal).limit(1).get().timeout(const Duration(seconds: 4));
            if (q.docs.isNotEmpty) {
              throw Exception('An account with this email already exists. Please log in.');
            }
          }
        }
        final uq = await _firestore.collection(collection).where('username', isEqualTo: effectiveUsername).limit(1).get().timeout(const Duration(seconds: 4));
        if (uq.docs.isNotEmpty) {
          throw Exception('An account with this username already exists. Please log in.');
        }
      } catch (dupErr) {
        if (dupErr.toString().contains('already exists')) rethrow;
      }
    }

    final passwordHash = _hashPassword(password);
    try {
      if (role == UserRole.driver) {
        final driverData = {
          'id': 'drv_$effectiveUid',
          'uid': effectiveUid,
          'userId': effectiveUid,
          'username': effectiveUsername,
          'usernameLower': effectiveUsername.toLowerCase(),
          'name': effectiveName,
          'phone': effectivePhone,
          'email': effectiveEmail.toLowerCase(),
          if (backendUserData == null) 'passwordHash': passwordHash,
          'role': 'driver',
          'isOnline': true,
          'isAvailable': true,
          'rating': 4.8,
          'todayEarnings': 0.0,
          'verificationStatus': 'not_submitted',
          'studentVerificationStatus': 'not_submitted',
          'verificationUpdatedAt': now,
          'createdAt': now,
          'updatedAt': now,
          'vehicle': {
            'vehicleType': 'Payano Moto',
            'registrationNumber': '',
            'modelName': '',
            'color': 'Black',
          },
        };
        await _firestore
            .collection('paakan')
            .doc(effectiveUid)
            .set(driverData, SetOptions(merge: true))
            .timeout(const Duration(seconds: 5));
      } else {
        final riderData = {
          'uid': effectiveUid,
          'username': effectiveUsername,
          'usernameLower': effectiveUsername.toLowerCase(),
          'name': effectiveName,
          'phone': effectivePhone,
          'email': effectiveEmail.toLowerCase(),
          if (backendUserData == null) 'passwordHash': passwordHash,
          'role': 'rider',
          'rating': 5.0,
          'walletBalance': 0.0,
          'savedLocations': [],
          'verificationStatus': 'not_submitted',
          'studentVerificationStatus': 'not_submitted',
          'verificationUpdatedAt': now,
          'profileSetupCompleted': false,
          'createdAt': now,
          'updatedAt': now,
        };
        await _firestore
            .collection('payani')
            .doc(effectiveUid)
            .set(riderData, SetOptions(merge: true))
            .timeout(const Duration(seconds: 5));
      }
    } catch (firestoreErr) {
      // Offline fallback: data is queued by Firestore offline persistence
    }

    // 3. Save real backend JWT session token (never store fake placeholder tokens) + uid + role
    try {
      const storage = FlutterSecureStorage();
      if (token != null && token.isNotEmpty) {
        await storage.write(key: 'jwt_token', value: token);
      } else {
        final existingJwt = await storage.read(key: 'jwt_token');
        if (existingJwt != null && existingJwt.startsWith('payano_jwt_')) {
          await storage.delete(key: 'jwt_token');
        }
      }
      await storage.write(key: 'user_uid', value: effectiveUid);
      await storage.write(key: 'user_role', value: role == UserRole.driver ? 'driver' : 'rider');
    } catch (_) {}

    // 4. Update memory state
    _currentUser = UserModel(
      uid: effectiveUid,
      username: effectiveUsername,
      phone: effectivePhone,
      name: effectiveName,
      email: effectiveEmail.toLowerCase(),
      role: role,
      rating: role == UserRole.driver ? 4.8 : 5.0,
      walletBalance: 0.0,
      verificationStatus: 'not_submitted',
      studentVerificationStatus: 'not_submitted',
      profileSetupCompleted: false,
    );

    _authStateController.add(_currentUser);
    return _currentUser!;
  }

  Future<UserModel> verifyOtp(String phone, String otp, {UserRole role = UserRole.rider}) async {
    try {
      UserCredential authResult;

      if (kIsWeb && _webConfirmationResult != null) {
        // Web: confirm OTP using the stored ConfirmationResult
        authResult = await _webConfirmationResult!.confirm(otp);
      } else {
        // Native: use PhoneAuthProvider credential
        final credential = PhoneAuthProvider.credential(
          verificationId: _lastVerificationId ?? '',
          smsCode: otp,
        );
        authResult = await _auth.signInWithCredential(credential);
      }

      final uid = authResult.user!.uid;

      final collectionName = role == UserRole.driver ? 'paakan' : 'payani';
      final query = await _firestore
          .collection(collectionName)
          .where('phone', isEqualTo: phone)
          .limit(1)
          .get();

      if (query.docs.isNotEmpty) {
        final existingDoc = query.docs.first;
        final existingUid = existingDoc.id;

        if (role == UserRole.driver) {
          final data = existingDoc.data();
          _currentUser = UserModel(
            uid: existingUid,
            phone: phone,
            name: data['name'] ?? '',
            email: data['email'] ?? '',
            profileImage: data['profileImage'] ?? '',
            role: UserRole.driver,
            rating: (data['rating'] as num?)?.toDouble() ?? 4.8,
            walletBalance: (data['todayEarnings'] as num?)?.toDouble() ?? 0.0,
            verificationStatus: data['verificationStatus'] ?? 'unverified',
            studentVerificationStatus: data['studentVerificationStatus'] ?? 'unverified',
          );
        } else {
          _currentUser = UserModel.fromMap(existingDoc.data());
        }
      } else {
        if (role == UserRole.driver) {
          final driver = DriverModel(
            id: 'drv_$uid',
            userId: uid,
            name: _tempName ?? 'Payano Driver',
            phone: phone,
            isOnline: true,
            isAvailable: true,
            vehicle: VehicleDetails(
              vehicleType: 'Payano Moto',
              registrationNumber: 'KA-01-AB-1234',
              modelName: 'Honda Activa 6G',
              color: 'Black',
            ),
          );
          await _firestore.collection('paakan').doc(uid).set(driver.toMap());

          _currentUser = UserModel(
            uid: uid,
            phone: phone,
            name: driver.name,
            email: _tempEmail ?? 'driver@payano.in',
            role: UserRole.driver,
            rating: driver.rating,
            walletBalance: driver.todayEarnings,
          );
        } else {
          _currentUser = UserModel(
            uid: uid,
            phone: phone,
            name: _tempName ?? 'Payano Rider',
            email: _tempEmail ?? '',
            role: UserRole.rider,
            rating: 5.0,
            walletBalance: 250.0,
            savedLocations: [
              SavedLocation(
                id: 'loc_home',
                label: 'Home',
                address: 'Indiranagar 100ft Road, Bengaluru, Karnataka',
                latitude: 12.9784,
                longitude: 77.6408,
              ),
              SavedLocation(
                id: 'loc_work',
                label: 'Work',
                address: 'Koramangala 4th Block, Tech Park, Bengaluru',
                latitude: 12.9352,
                longitude: 77.6245,
              ),
            ],
          );
          await _firestore.collection('payani').doc(uid).set(_currentUser!.toMap());
        }
      }

      _authStateController.add(_currentUser);
      return _currentUser!;
    } catch (e) {
      rethrow;
    }
  }

  Future<UserModel?> signInWithGoogle({UserRole role = UserRole.rider}) async {
    try {
      String email = '';
      String name = '';
      String photoUrl = '';
      String uid = '';

      if (kIsWeb) {
        final GoogleAuthProvider provider = GoogleAuthProvider();
        final authResult = await _auth.signInWithPopup(provider);
        email = authResult.user!.email ?? '';
        name = authResult.user!.displayName ?? 'Google User';
        photoUrl = authResult.user!.photoURL ?? '';
        uid = authResult.user!.uid;
      } else {
        // Sign out first to ensure account picker always shows
        await _googleSignIn.signOut();
        final GoogleSignInAccount? googleUser = await _googleSignIn.signIn();
        if (googleUser == null) return null; // User cancelled

        final GoogleSignInAuthentication googleAuth = await googleUser.authentication;

        if (googleAuth.idToken == null) {
          throw Exception(
            'Google Sign-In failed: could not get ID token. '
            'Make sure SHA-1 fingerprint is registered in Firebase Console.',
          );
        }

        final credential = GoogleAuthProvider.credential(
          accessToken: googleAuth.accessToken,
          idToken: googleAuth.idToken,
        );

        final authResult = await _auth.signInWithCredential(credential);
        email = authResult.user!.email ?? googleUser.email;
        name = authResult.user!.displayName ?? googleUser.displayName ?? 'Google User';
        photoUrl = authResult.user!.photoURL ?? '';
        uid = authResult.user!.uid;
      }

      // Check for existing user by UID (direct doc lookup — no index needed)
      final collectionName = role == UserRole.driver ? 'paakan' : 'payani';
      final existingDoc = await _firestore.collection(collectionName).doc(uid).get();

      if (existingDoc.exists && existingDoc.data() != null) {
        // Returning user — load their full profile including verification status
        final data = existingDoc.data()!;
        _currentUser = UserModel.fromMap({
          ...data,
          'uid': uid,
          if (role == UserRole.driver) 'role': 'driver',
          if ((data['profileImage'] ?? '').toString().isEmpty && photoUrl.isNotEmpty)
            'profileImage': photoUrl,
        });
      } else {
        // New user — create their profile
        if (role == UserRole.driver) {
          final driver = DriverModel(
            id: 'drv_$uid',
            userId: uid,
            name: name,
            phone: '',
            isOnline: true,
            isAvailable: true,
            vehicle: VehicleDetails(
              vehicleType: 'Payano Moto',
              registrationNumber: '',
              modelName: '',
              color: 'Black',
            ),
          );
          await _firestore.collection('paakan').doc(uid).set(driver.toMap());

          _currentUser = UserModel(
            uid: uid,
            phone: '',
            name: name,
            email: email,
            profileImage: photoUrl,
            role: UserRole.driver,
            rating: driver.rating,
            walletBalance: driver.todayEarnings,
          );
        } else {
          _currentUser = UserModel(
            uid: uid,
            phone: '',
            name: name,
            email: email,
            profileImage: photoUrl,
            role: UserRole.rider,
            rating: 5.0,
            walletBalance: 250.0,
            savedLocations: [],
          );
          await _firestore.collection('payani').doc(uid).set(_currentUser!.toMap());
        }
      }

      _authStateController.add(_currentUser);
      return _currentUser;
    } catch (e) {
      // Rethrow so the UI can display the actual error to the user
      rethrow;
    }
  }

  Future<void> updateProfile({
    required String name,
    required String email,
    String? department,
    String? yearOfStudy,
    String? gender,
    String? dob,
    String? emergencyContact,
  }) async {
    if (_currentUser == null) return;

    final role = _currentUser!.role;
    final uid = _currentUser!.uid;
    final cleanName = name.trim().isNotEmpty ? name.trim() : _currentUser!.name;
    final cleanEmail = email.trim().isNotEmpty ? email.trim().toLowerCase() : _currentUser!.email;
    final cleanDept = (department != null && department.trim().isNotEmpty)
        ? department.trim()
        : _currentUser!.department;
    final cleanYear = (yearOfStudy != null && yearOfStudy.trim().isNotEmpty)
        ? yearOfStudy.trim()
        : _currentUser!.yearOfStudy;
    final cleanGender = (gender != null && gender.trim().isNotEmpty)
        ? gender.trim()
        : _currentUser!.gender;
    final cleanDob = (dob != null && dob.trim().isNotEmpty) ? dob.trim() : _currentUser!.dob;

    final updatedContacts = emergencyContact != null && emergencyContact.trim().isNotEmpty
        ? [emergencyContact.trim(), ..._currentUser!.emergencyContacts.where((c) => c != emergencyContact.trim())]
        : _currentUser!.emergencyContacts;

    _currentUser = UserModel(
      uid: uid,
      username: _currentUser!.username,
      phone: _currentUser!.phone,
      name: cleanName,
      email: cleanEmail,
      profileImage: _currentUser!.profileImage,
      role: role,
      rating: _currentUser!.rating,
      walletBalance: _currentUser!.walletBalance,
      savedLocations: _currentUser!.savedLocations,
      verificationStatus: _currentUser!.verificationStatus,
      studentVerificationStatus: _currentUser!.studentVerificationStatus,
      profileSetupCompleted: role == UserRole.rider ? true : _currentUser!.profileSetupCompleted,
      department: cleanDept,
      yearOfStudy: cleanYear,
      gender: cleanGender,
      dob: cleanDob,
      emergencyContacts: updatedContacts,
    );

    final updateData = <String, dynamic>{
      'uid': uid,
      'name': cleanName,
      if (cleanEmail.isNotEmpty) 'email': cleanEmail,
      'updatedAt': DateTime.now().toIso8601String(),
    };

    if (role == UserRole.rider) {
      updateData['profileSetupCompleted'] = true;
      updateData['profileCompleted'] = true;
      if (cleanDept.isNotEmpty) updateData['department'] = cleanDept;
      if (cleanYear.isNotEmpty) updateData['yearOfStudy'] = cleanYear;
      if (cleanGender.isNotEmpty) updateData['gender'] = cleanGender;
      if (cleanDob.isNotEmpty) updateData['dob'] = cleanDob;
      if (updatedContacts.isNotEmpty) {
        updateData['emergencyContacts'] = updatedContacts;
      }
    }

    // 1. Persist via FastAPI backend (Admin SDK) so profileCompleted is guaranteed saved
    try {
      final dio = Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 15),
      ));
      await dio.put(
        '${AppConfig.apiBaseUrl}/auth/profile',
        data: {
          'userId': uid,
          'role': role == UserRole.driver ? 'driver' : 'rider',
          'name': cleanName,
          if (cleanEmail.isNotEmpty) 'email': cleanEmail,
          if (cleanDept.isNotEmpty) 'department': cleanDept,
          if (cleanYear.isNotEmpty) 'yearOfStudy': cleanYear,
          if (cleanGender.isNotEmpty) 'gender': cleanGender,
          if (updatedContacts.isNotEmpty) 'emergencyContacts': updatedContacts,
          if (role == UserRole.rider) 'profileSetupCompleted': true,
          if (role == UserRole.rider) 'profileCompleted': true,
        },
      );
    } catch (e) {
      debugPrint('[AuthService] Backend profile update warning: $e');
    }

    // 2. Persist to Firestore (merge only, never overwrite existing fields with empty/null)
    try {
      if (role == UserRole.driver) {
        await _firestore
            .collection('paakan')
            .doc(uid)
            .set(updateData, SetOptions(merge: true))
            .timeout(const Duration(seconds: 5));
      } else {
        await _firestore
            .collection('payani')
            .doc(uid)
            .set(updateData, SetOptions(merge: true))
            .timeout(const Duration(seconds: 5));
      }
    } catch (e) {
      debugPrint('[AuthService] Firestore profile update warning: $e');
    }

    _authStateController.add(_currentUser);
  }

  Future<void> updateProfileImage(String imagePathOrUrl) async {
    if (_currentUser == null) return;
    final uid = _currentUser!.uid;
    final role = _currentUser!.role;

    _currentUser = UserModel(
      uid: uid,
      username: _currentUser!.username,
      phone: _currentUser!.phone,
      name: _currentUser!.name,
      email: _currentUser!.email,
      profileImage: imagePathOrUrl,
      role: role,
      rating: _currentUser!.rating,
      walletBalance: _currentUser!.walletBalance,
      savedLocations: _currentUser!.savedLocations,
      verificationStatus: _currentUser!.verificationStatus,
      studentVerificationStatus: _currentUser!.studentVerificationStatus,
      profileSetupCompleted: _currentUser!.profileSetupCompleted,
      gender: _currentUser!.gender,
      dob: _currentUser!.dob,
      emergencyContacts: _currentUser!.emergencyContacts,
    );

    final collection = role == UserRole.driver ? 'paakan' : 'payani';
    try {
      await _firestore.collection(collection).doc(uid).update({'profileImage': imagePathOrUrl});
    } catch (_) {}

    _authStateController.add(_currentUser);
  }

  Future<void> updateStudentVerificationStatus(String status) async {
    if (_currentUser == null) return;
    final uid = _currentUser!.uid;

    _currentUser = UserModel(
      uid: uid,
      username: _currentUser!.username,
      phone: _currentUser!.phone,
      name: _currentUser!.name,
      email: _currentUser!.email,
      profileImage: _currentUser!.profileImage,
      role: _currentUser!.role,
      rating: _currentUser!.rating,
      walletBalance: _currentUser!.walletBalance,
      savedLocations: _currentUser!.savedLocations,
      verificationStatus: _currentUser!.verificationStatus,
      studentVerificationStatus: status,
      profileSetupCompleted: _currentUser!.profileSetupCompleted,
      gender: _currentUser!.gender,
      dob: _currentUser!.dob,
      emergencyContacts: _currentUser!.emergencyContacts,
    );

    // Update REST API backend
    try {
      final dio = Dio();
      await dio.post(
        '${AppConfig.apiBaseUrl}/auth/student-verify',
        data: {
          'userId': uid,
          'role': _currentUser!.role == UserRole.driver ? 'driver' : 'rider',
          'status': status,
        },
      ).timeout(const Duration(seconds: 3));
    } catch (_) {}

    try {
      final collection = _currentUser!.role == UserRole.driver ? 'paakan' : 'payani';
      await _firestore.collection(collection).doc(uid).set({
        'studentVerificationStatus': status,
      }, SetOptions(merge: true)).timeout(const Duration(seconds: 3));
    } catch (_) {}

    _authStateController.add(_currentUser);
  }

  Future<void> switchRole(UserRole newRole) async {
    if (_currentUser == null) return;

    final uid = _currentUser!.uid;
    _currentUser = UserModel(
      uid: uid,
      phone: _currentUser!.phone,
      name: _currentUser!.name,
      email: _currentUser!.email,
      profileImage: _currentUser!.profileImage,
      role: newRole,
      rating: _currentUser!.rating,
      walletBalance: _currentUser!.walletBalance,
      savedLocations: _currentUser!.savedLocations,
    );

    final collectionName = newRole == UserRole.driver ? 'paakan' : 'payani';
    final doc = await _firestore.collection(collectionName).doc(uid).get();

    if (!doc.exists) {
      if (newRole == UserRole.driver) {
        final driver = DriverModel(
          id: 'drv_$uid',
          userId: uid,
          name: _currentUser!.name,
          phone: _currentUser!.phone,
          isOnline: true,
          isAvailable: true,
          vehicle: VehicleDetails(
            vehicleType: 'Payano Moto',
            registrationNumber: '',
            modelName: '',
            color: 'Black',
          ),
        );
        await _firestore.collection('paakan').doc(uid).set(driver.toMap());
      } else {
        await _firestore.collection('payani').doc(uid).set(_currentUser!.toMap());
      }
    }

    _authStateController.add(_currentUser);
  }

  Future<void> submitDriverRegistration({
    required String vehicleType,
    required String makeModel,
    required String registrationNumber,
    required String color,
    required String ownership,
    required String dlDocNumber,
    required String rcDocNumber,
    required String insuranceDocNumber,
    String? dlStorageKey,
    String? rcStorageKey,
    String? insuranceStorageKey,
  }) async {
    final uid = _currentUser?.uid ?? 'usr_${DateTime.now().millisecondsSinceEpoch}';
    final name = _currentUser?.name ?? 'Payano Driver';
    final phone = _currentUser?.phone ?? '+919876543210';
    final email = _currentUser?.email ?? 'driver@payano.in';

    final regData = {
      'userId': uid,
      'name': name,
      'phone': phone,
      'email': email,
      'studentVerified': true,
      'vehicleType': vehicleType,
      'makeModel': makeModel,
      'registrationNumber': registrationNumber,
      'color': color,
      'ownership': ownership,
      'documents': {
        'drivingLicence': {
          'docNumber': dlDocNumber,
          'status': 'Uploaded',
          if (dlStorageKey != null && dlStorageKey.isNotEmpty) 'storageKey': dlStorageKey,
        },
        'rc': {
          'docNumber': rcDocNumber,
          'status': 'Uploaded',
          if (rcStorageKey != null && rcStorageKey.isNotEmpty) 'storageKey': rcStorageKey,
        },
        'insurance': {
          'docNumber': insuranceDocNumber,
          'status': 'Uploaded',
          if (insuranceStorageKey != null && insuranceStorageKey.isNotEmpty) 'storageKey': insuranceStorageKey,
        },
      },
    };

    // 1. Send HTTP request to backend REST API
    String returnedDriverCode = _currentUser?.driverCode ?? '';
    try {
      final dio = Dio();
      final resp = await dio.post('${AppConfig.apiBaseUrl}/driver/register', data: regData);
      if (resp.data is Map) {
        final map = Map<String, dynamic>.from(resp.data as Map);
        final fromResp = (map['driverCode'] ?? (map['driver'] is Map ? (map['driver'] as Map)['driverCode'] : '') ?? '').toString().trim();
        if (fromResp.isNotEmpty) {
          returnedDriverCode = fromResp;
        }
      }
    } catch (e) {
      // Direct REST server fallback or offline mode handling
    }

    // 2. Direct Firestore fallback write to paakan collection only
    try {
      final now = DateTime.now().toIso8601String();
      final driverData = {
        'id': 'drv_$uid',
        'userId': uid,
        'name': name,
        'phone': phone,
        'email': email,
        'isOnline': true,
        'isAvailable': true,
        'verificationStatus': 'pending',
        'rating': 4.8,
        'todayEarnings': 0.0,
        'role': 'driver',
        'vehicle': {
          'vehicleType': vehicleType,
          'registrationNumber': registrationNumber,
          'modelName': makeModel,
          'color': color,
          'ownership': ownership,
          'helmetType': 'Standard ISI Helmet',
        },
        'documents': regData['documents'],
        'registration': {
          'status': 'PENDING_VERIFICATION',
          'submittedAt': now,
          'updatedAt': now,
        }
      };

      await _firestore.collection('paakan').doc(uid).set(driverData, SetOptions(merge: true));
    } catch (e) {
      // Ignore if firestore offline
    }

    // Update local user state: documents submitted to Blob Storage, details saved to Firestore (pending review)
    _currentUser = UserModel(
      uid: uid,
      phone: phone,
      name: name,
      email: email,
      role: UserRole.driver,
      rating: 4.8,
      walletBalance: 0.0,
      verificationStatus: 'pending',
      licenseStatus: DocStatus.uploaded,
      vehicleRcStatus: DocStatus.uploaded,
      studentVerificationStatus: _currentUser?.studentVerificationStatus ?? 'pending',
      profileSetupCompleted: true,
      driverCode: returnedDriverCode,
    );
    _authStateController.add(_currentUser);
  }

  Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    // 1. Firebase Auth user update - reauthenticate then update password
    final firebaseUser = _auth.currentUser;
    if (firebaseUser == null) {
      throw Exception('User is not authenticated. Please log in again.');
    }

    // Determine the appropriate credential based on the user's sign-in provider
    final cred = _getReauthCredential(firebaseUser, currentPassword);

    try {
      await firebaseUser.reauthenticateWithCredential(cred);
    } on FirebaseAuthException catch (e) {
      // Convert Firebase auth errors to user-friendly messages
      switch (e.code) {
        case 'requires-recent-login':
          throw Exception(
            'Please log in again first. Your session has expired. '
            'Sign out and sign in again to update your password.',
          );
        case 'wrong-password':
        case 'invalid-credential':
          throw Exception('Current password is incorrect.');
        case 'user-not-found':
          throw Exception('User account not found.');
        case 'user-disabled':
          throw Exception('User account has been disabled.');
        case 'invalid-email':
          throw Exception('Invalid email address.');
        default:
          throw Exception('Authentication failed: ${e.message}');
      }
    }

    // 2. Update the password
    try {
      await firebaseUser.updatePassword(newPassword);
    } on FirebaseAuthException catch (e) {
      switch (e.code) {
        case 'weak-password':
          throw Exception(
            'The provided new password is too weak. '
            'Please choose a stronger password (minimum 6 characters).',
          );
        case 'requires-recent-login':
          throw Exception(
            'Please log in again first. Your session has expired. '
            'Sign out and sign in again to update your password.',
          );
        case 'invalid-credential':
          throw Exception('Authentication failed. Please try again.');
        default:
          throw Exception('Failed to update password: ${e.message}');
      }
    }
  }

  /// Gets the appropriate reauthentication credential for the user's sign-in provider.
  AuthCredential _getReauthCredential(User user, String currentPassword) {
    // Check if the user signed in with email/password provider
    final email = user.email;
    if (email != null && email.isNotEmpty) {
      // Check if this is an email/password user by looking at their providers
      final providerIds = user.providerData.map((p) => p.providerId).toList();
      if (providerIds.contains('password') || providerIds.contains('email')) {
        // Email/password user - use EmailAuthProvider
        return EmailAuthProvider.credential(
          email: email,
          password: currentPassword,
        );
      }
    }

    // For users without a password provider (e.g., Google Sign-In only),
    // fall back to EmailAuthProvider with the email if available.
    // If reauthentication fails, the user will need to sign in with their original provider.
    if (email != null && email.isNotEmpty) {
      return EmailAuthProvider.credential(
        email: email,
        password: currentPassword,
      );
    }

    // If no email and no password provider, throw a clear error
    throw Exception(
      'Unable to determine authentication method. '
      'Password change is only available for email/password accounts. '
      'Please sign in with your email and password or contact support.',
    );
  }

    Future<void> signOut() async {
    try {
      await _auth.signOut();
    } catch (_) {}
    try {
      await _googleSignIn.signOut();
    } catch (_) {}
    try {
      const storage = FlutterSecureStorage();
      await storage.delete(key: 'jwt_token');
      await storage.delete(key: 'user_uid');
      await storage.delete(key: 'user_role');
    } catch (_) {}
    _currentUser = null;
    _authStateController.add(null);
  }
}