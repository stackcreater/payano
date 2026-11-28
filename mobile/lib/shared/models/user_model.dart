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
  final String verificationStatus;       // overall driver: pending/verified/rejected
  final String studentVerificationStatus; // rider/driver student ID step

  // Document upload statuses (each doc independently tracked)
  final DocStatus aadhaarStatus;
  final DocStatus licenseStatus;         // driver only
  final DocStatus vehicleRcStatus;       // driver only
  final DocStatus photoStatus;
  final DocStatus studentIdStatus;       // rider

  // Profile completeness
  final bool profileSetupCompleted;

  // Extended profile fields
  final String gender;
  final String dob;
  final List<String> emergencyContacts;

  // Driver-specific: UPI
  final String upiId;          // e.g. ravi.captain@okaxis
  final bool upiVerified;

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
    this.verificationStatus = 'unverified',
    this.studentVerificationStatus = 'unverified',
    this.aadhaarStatus = DocStatus.notUploaded,
    this.licenseStatus = DocStatus.notUploaded,
    this.vehicleRcStatus = DocStatus.notUploaded,
    this.photoStatus = DocStatus.notUploaded,
    this.studentIdStatus = DocStatus.notUploaded,
    this.profileSetupCompleted = false,
    this.gender = '',
    this.dob = '',
    this.emergencyContacts = const [],
    this.upiId = '',
    this.upiVerified = false,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  // ── Documents submitted = all required docs at least uploaded ────────────
  bool get documentsSubmitted {
    if (role == UserRole.driver) {
      return aadhaarStatus != DocStatus.notUploaded &&
          licenseStatus != DocStatus.notUploaded &&
          vehicleRcStatus != DocStatus.notUploaded &&
          photoStatus != DocStatus.notUploaded &&
          upiId.isNotEmpty;
    }
    // Rider: at least student ID uploaded
    return studentIdStatus != DocStatus.notUploaded ||
        studentVerificationStatus == 'submitted' ||
        studentVerificationStatus == 'verified';
  }

  bool get documentsVerified {
    if (role == UserRole.driver) return verificationStatus == 'verified';
    return studentVerificationStatus == 'verified';
  }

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
        'aadhaarStatus': aadhaarStatus.name,
        'licenseStatus': licenseStatus.name,
        'vehicleRcStatus': vehicleRcStatus.name,
        'photoStatus': photoStatus.name,
        'studentIdStatus': studentIdStatus.name,
        'profileSetupCompleted': profileSetupCompleted,
        'gender': gender,
        'dob': dob,
        'emergencyContacts': emergencyContacts,
        'upiId': upiId,
        'upiVerified': upiVerified,
        'createdAt': createdAt.toIso8601String(),
      };

  factory UserModel.fromMap(Map<String, dynamic> map) {
    DocStatus _ds(String? v) =>
        DocStatus.values.firstWhere((e) => e.name == v, orElse: () => DocStatus.notUploaded);
    return UserModel(
      uid: map['uid'] ?? map['userId'] ?? '',
      username: map['username'] ?? '',
      phone: map['phone'] ?? '',
      name: map['name'] ?? '',
      email: map['email'] ?? '',
      profileImage: map['profileImage'] ?? '',
      role: UserRole.values.firstWhere(
        (e) => e.name == map['role'],
        orElse: () => UserRole.rider,
      ),
      rating: (map['rating'] as num?)?.toDouble() ?? 5.0,
      walletBalance: (map['walletBalance'] ?? map['todayEarnings'] as num?)?.toDouble() ?? 0.0,
      savedLocations: (map['savedLocations'] as List<dynamic>?)
              ?.map((x) => SavedLocation.fromMap(Map<String, dynamic>.from(x)))
              .toList() ??
          [],
      verificationStatus: map['verificationStatus'] ?? 'unverified',
      studentVerificationStatus: map['studentVerificationStatus'] ?? 'unverified',
      aadhaarStatus: _ds(map['aadhaarStatus']),
      licenseStatus: _ds(map['licenseStatus']),
      vehicleRcStatus: _ds(map['vehicleRcStatus']),
      photoStatus: _ds(map['photoStatus']),
      studentIdStatus: _ds(map['studentIdStatus']),
      profileSetupCompleted: map['profileSetupCompleted'] ?? false,
      gender: map['gender'] ?? '',
      dob: map['dob'] ?? '',
      emergencyContacts: (map['emergencyContacts'] as List<dynamic>?)
              ?.map((x) => x.toString())
              .toList() ??
          [],
      upiId: map['upiId'] ?? '',
      upiVerified: map['upiVerified'] ?? false,
      createdAt: map['createdAt'] != null
          ? DateTime.tryParse(map['createdAt']) ?? DateTime.now()
          : DateTime.now(),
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
    DocStatus? aadhaarStatus,
    DocStatus? licenseStatus,
    DocStatus? vehicleRcStatus,
    DocStatus? photoStatus,
    DocStatus? studentIdStatus,
    bool? profileSetupCompleted,
    String? gender,
    String? dob,
    List<String>? emergencyContacts,
    String? upiId,
    bool? upiVerified,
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
      aadhaarStatus: aadhaarStatus ?? this.aadhaarStatus,
      licenseStatus: licenseStatus ?? this.licenseStatus,
      vehicleRcStatus: vehicleRcStatus ?? this.vehicleRcStatus,
      photoStatus: photoStatus ?? this.photoStatus,
      studentIdStatus: studentIdStatus ?? this.studentIdStatus,
      profileSetupCompleted: profileSetupCompleted ?? this.profileSetupCompleted,
      gender: gender ?? this.gender,
      dob: dob ?? this.dob,
      emergencyContacts: emergencyContacts ?? this.emergencyContacts,
      upiId: upiId ?? this.upiId,
      upiVerified: upiVerified ?? this.upiVerified,
      createdAt: createdAt ?? this.createdAt,
    );
  }
}
