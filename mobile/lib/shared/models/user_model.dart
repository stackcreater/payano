enum UserRole { rider, driver, admin }

// ── Verification step states ─────────────────────────────────────────────────
enum DocStatus { notUploaded, uploaded, underReview, approved, rejected }

// ── Single-source-of-truth auth state machine ────────────────────────────────
class AuthState {
  final bool isAuthenticated;
  final bool isProfileComplete;
  final bool isDocumentsSubmitted; // user uploaded docs (waiting review)
  final bool isDocumentsVerified;  // admin approved
  final UserRole role;
  final UserModel? profile;

  const AuthState({
    this.isAuthenticated = false,
    this.isProfileComplete = false,
    this.isDocumentsSubmitted = false,
    this.isDocumentsVerified = false,
    this.role = UserRole.rider,
    this.profile,
  });

  /// Guard: may enter home/dashboard
  bool get canEnterApp => isAuthenticated && isDocumentsSubmitted;

  AuthState copyWith({
    bool? isAuthenticated,
    bool? isProfileComplete,
    bool? isDocumentsSubmitted,
    bool? isDocumentsVerified,
    UserRole? role,
    UserModel? profile,
  }) {
    return AuthState(
      isAuthenticated: isAuthenticated ?? this.isAuthenticated,
      isProfileComplete: isProfileComplete ?? this.isProfileComplete,
      isDocumentsSubmitted: isDocumentsSubmitted ?? this.isDocumentsSubmitted,
      isDocumentsVerified: isDocumentsVerified ?? this.isDocumentsVerified,
      role: role ?? this.role,
      profile: profile ?? this.profile,
    );
  }
}

// ── Saved location ────────────────────────────────────────────────────────────
class SavedLocation {
  final String id;
  final String label;
  final String address;
  final double latitude;
  final double longitude;

  SavedLocation({
    required this.id,
    required this.label,
    required this.address,
    required this.latitude,
    required this.longitude,
  });

  Map<String, dynamic> toMap() => {
        'id': id,
        'label': label,
        'address': address,
        'latitude': latitude,
        'longitude': longitude,
      };

  factory SavedLocation.fromMap(Map<String, dynamic> map) => SavedLocation(
        id: map['id'] ?? '',
        label: map['label'] ?? 'Saved Place',
        address: map['address'] ?? '',
        latitude: (map['latitude'] as num?)?.toDouble() ?? 0.0,
        longitude: (map['longitude'] as num?)?.toDouble() ?? 0.0,
      );
}

// ── Core user model (single source of truth) ─────────────────────────────────
class UserModel {
  final String uid;
  final String username;
  final String phone;
  final String name;
  final String email;
  final String profileImage;
  final UserRole role;
  final double rating;
  final double walletBalance;
  final List<SavedLocation> savedLocations;
  final DateTime createdAt;

  // Verification fields
  final String verificationStatus;       // overall driver: not_submitted/pending/approved/rejected
  final String studentVerificationStatus; // rider/driver student ID step
  final String rejectionReason;
  final DateTime? verificationUpdatedAt;

  // Document upload statuses (each doc independently tracked)
  final DocStatus aadhaarStatus;
  final DocStatus licenseStatus;         // driver only
  final DocStatus vehicleRcStatus;       // driver only
  final DocStatus photoStatus;
  final DocStatus studentIdStatus;       // rider

  // Profile completeness
  final bool profileSetupCompleted;

  // Extended profile fields
  final String department;
  final String yearOfStudy;
  final String gender;
  final String dob;
  final List<String> emergencyContacts;

  // Driver-specific: UPI
  final String upiId;          // e.g. ravi.captain@okaxis
  final bool upiVerified;
  final String driverCode;     // Public-facing Driver ID, e.g. DIR-SOM-001

  UserModel({
    required this.uid,
    this.username = '',
    required this.phone,
    required this.name,
    required this.email,
    this.profileImage = '',
    this.role = UserRole.rider,
    this.rating = 5.0,
    this.walletBalance = 0.0,
    this.savedLocations = const [],
    this.verificationStatus = 'not_submitted',
    this.studentVerificationStatus = 'not_submitted',
    this.rejectionReason = '',
    this.verificationUpdatedAt,
    this.aadhaarStatus = DocStatus.notUploaded,
    this.licenseStatus = DocStatus.notUploaded,
    this.vehicleRcStatus = DocStatus.notUploaded,
    this.photoStatus = DocStatus.notUploaded,
    this.studentIdStatus = DocStatus.notUploaded,
    this.profileSetupCompleted = false,
    this.department = '',
    this.yearOfStudy = '',
    this.gender = '',
    this.dob = '',
    this.emergencyContacts = const [],
    this.upiId = '',
    this.upiVerified = false,
    this.driverCode = '',
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  /// Authoritative normalized verification state:
  /// `'not_submitted' | 'pending' | 'approved' | 'rejected'`
  String get effectiveVerificationStatus {
    final raw = (role == UserRole.driver
            ? verificationStatus
            : studentVerificationStatus)
        .trim()
        .toLowerCase();
    if (raw == 'verified' || raw == 'approved') return 'approved';
    if (raw == 'pending' || raw == 'submitted' || raw == 'pending_verification') {
      return 'pending';
    }
    if (raw == 'rejected') return 'rejected';
    return 'not_submitted';
  }

  bool get isVerificationApproved => effectiveVerificationStatus == 'approved';
  bool get isVerificationPending => effectiveVerificationStatus == 'pending';
  bool get isVerificationRejected => effectiveVerificationStatus == 'rejected';

  // ── Documents submitted = all required docs at least uploaded ────────────
  bool get documentsSubmitted {
    if (isVerificationApproved || isVerificationPending) return true;
    if (isVerificationRejected) return false;
    if (role == UserRole.driver) {
      return aadhaarStatus != DocStatus.notUploaded &&
          licenseStatus != DocStatus.notUploaded &&
          vehicleRcStatus != DocStatus.notUploaded &&
          photoStatus != DocStatus.notUploaded &&
          upiId.isNotEmpty;
    }
    // Rider: at least student ID uploaded
    return studentIdStatus != DocStatus.notUploaded;
  }

  bool get documentsVerified => isVerificationApproved;

  // ── Serialise ─────────────────────────────────────────────────────────────
  Map<String, dynamic> toMap() => {
        'uid': uid,
        'username': username,
        'phone': phone,
        'name': name,
        'email': email,
        'profileImage': profileImage,
        'role': role.name,
        'rating': rating,
        'walletBalance': walletBalance,
        'savedLocations': savedLocations.map((x) => x.toMap()).toList(),
        'verificationStatus': verificationStatus,
        'studentVerificationStatus': studentVerificationStatus,
        'rejectionReason': rejectionReason,
        'verificationUpdatedAt': verificationUpdatedAt?.toIso8601String(),
        'aadhaarStatus': aadhaarStatus.name,
        'licenseStatus': licenseStatus.name,
        'vehicleRcStatus': vehicleRcStatus.name,
        'photoStatus': photoStatus.name,
        'studentIdStatus': studentIdStatus.name,
        'profileSetupCompleted': profileSetupCompleted,
        'profileCompleted': profileSetupCompleted,
        'department': department,
        'yearOfStudy': yearOfStudy,
        'gender': gender,
        'dob': dob,
        'emergencyContacts': emergencyContacts,
        'upiId': upiId,
        'upiVerified': upiVerified,
        'driverCode': driverCode,
        'createdAt': createdAt.toIso8601String(),
      };

  factory UserModel.fromMap(Map<String, dynamic> map) {
    DocStatus ds(String? v) =>
        DocStatus.values.firstWhere((e) => e.name == v, orElse: () => DocStatus.notUploaded);

    UserRole parseRole(dynamic rawRole) {
      final r = (rawRole ?? '').toString().trim().toLowerCase();
      if (r == 'admin') return UserRole.admin;
      if (r == 'driver' || r == 'paakan' || r == 'pagan' || r == 'paagan' || r == 'captain') {
        return UserRole.driver;
      }
      return UserRole.rider;
    }

    DateTime? parseDate(dynamic raw) {
      if (raw == null) return null;
      if (raw is DateTime) return raw;
      if (raw is int) return DateTime.fromMillisecondsSinceEpoch(raw);
      if (raw is String) return DateTime.tryParse(raw);
      try {
        // Supports Firestore Timestamp without importing cloud_firestore
        return (raw as dynamic).toDate() as DateTime?;
      } catch (_) {
        return null;
      }
    }

    return UserModel(
      uid: (map['uid'] ?? map['userId'] ?? '').toString(),
      username: (map['username'] ?? '').toString(),
      phone: (map['phone'] ?? '').toString(),
      name: (map['name'] ?? '').toString(),
      email: (map['email'] ?? '').toString(),
      profileImage: (map['profileImage'] ?? '').toString(),
      role: parseRole(map['role']),
      rating: (map['rating'] as num?)?.toDouble() ?? 5.0,
      walletBalance: (map['walletBalance'] ?? map['todayEarnings'] as num?)?.toDouble() ?? 0.0,
      savedLocations: (map['savedLocations'] as List<dynamic>?)
              ?.map((x) => SavedLocation.fromMap(Map<String, dynamic>.from(x)))
              .toList() ??
          [],
      verificationStatus: (map['verificationStatus'] ?? 'not_submitted').toString(),
      studentVerificationStatus: (map['studentVerificationStatus'] ?? 'not_submitted').toString(),
      rejectionReason: (map['rejectionReason'] ?? '').toString(),
      verificationUpdatedAt: parseDate(map['verificationUpdatedAt']),
      aadhaarStatus: ds(map['aadhaarStatus']?.toString()),
      licenseStatus: ds(map['licenseStatus']?.toString()),
      vehicleRcStatus: ds(map['vehicleRcStatus']?.toString()),
      photoStatus: ds(map['photoStatus']?.toString()),
      studentIdStatus: ds(map['studentIdStatus']?.toString()),
      profileSetupCompleted:
          map['profileSetupCompleted'] == true || map['profileCompleted'] == true,
      department: (map['department'] ?? '').toString(),
      yearOfStudy: (map['yearOfStudy'] ?? '').toString(),
      gender: (map['gender'] ?? '').toString(),
      dob: (map['dob'] ?? '').toString(),
      emergencyContacts: (map['emergencyContacts'] as List<dynamic>?)
              ?.map((x) => x.toString())
              .toList() ??
          [],
      upiId: (map['upiId'] ?? '').toString(),
      upiVerified: map['upiVerified'] == true,
      driverCode: (map['driverCode'] ?? '').toString(),
      createdAt: parseDate(map['createdAt']) ?? DateTime.now(),
    );
  }

  UserModel copyWith({
    String? uid,
    String? username,
    String? phone,
    String? name,
    String? email,
    String? profileImage,
    UserRole? role,
    double? rating,
    double? walletBalance,
    List<SavedLocation>? savedLocations,
    String? verificationStatus,
    String? studentVerificationStatus,
    String? rejectionReason,
    DateTime? verificationUpdatedAt,
    DocStatus? aadhaarStatus,
    DocStatus? licenseStatus,
    DocStatus? vehicleRcStatus,
    DocStatus? photoStatus,
    DocStatus? studentIdStatus,
    bool? profileSetupCompleted,
    String? department,
    String? yearOfStudy,
    String? gender,
    String? dob,
    List<String>? emergencyContacts,
    String? upiId,
    bool? upiVerified,
    String? driverCode,
    DateTime? createdAt,
  }) {
    return UserModel(
      uid: uid ?? this.uid,
      username: username ?? this.username,
      phone: phone ?? this.phone,
      name: name ?? this.name,
      email: email ?? this.email,
      profileImage: profileImage ?? this.profileImage,
      role: role ?? this.role,
      rating: rating ?? this.rating,
      walletBalance: walletBalance ?? this.walletBalance,
      savedLocations: savedLocations ?? this.savedLocations,
      verificationStatus: verificationStatus ?? this.verificationStatus,
      studentVerificationStatus: studentVerificationStatus ?? this.studentVerificationStatus,
      rejectionReason: rejectionReason ?? this.rejectionReason,
      verificationUpdatedAt: verificationUpdatedAt ?? this.verificationUpdatedAt,
      aadhaarStatus: aadhaarStatus ?? this.aadhaarStatus,
      licenseStatus: licenseStatus ?? this.licenseStatus,
      vehicleRcStatus: vehicleRcStatus ?? this.vehicleRcStatus,
      photoStatus: photoStatus ?? this.photoStatus,
      studentIdStatus: studentIdStatus ?? this.studentIdStatus,
      profileSetupCompleted: profileSetupCompleted ?? this.profileSetupCompleted,
      department: department ?? this.department,
      yearOfStudy: yearOfStudy ?? this.yearOfStudy,
      gender: gender ?? this.gender,
      dob: dob ?? this.dob,
      emergencyContacts: emergencyContacts ?? this.emergencyContacts,
      upiId: upiId ?? this.upiId,
      upiVerified: upiVerified ?? this.upiVerified,
      driverCode: driverCode ?? this.driverCode,
      createdAt: createdAt ?? this.createdAt,
    );
  }
}
