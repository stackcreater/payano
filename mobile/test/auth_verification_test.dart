import 'package:flutter_test/flutter_test.dart';
import 'package:payano_mobile/shared/models/user_model.dart';

void main() {
  group('UserModel Verification & Role State Tests', () {
    test('New rider starts as not_submitted and documentsSubmitted is false', () {
      final rider = UserModel(
        uid: 'u1',
        phone: '+919876543210',
        name: 'Payani Test',
        email: 'payani@test.com',
        role: UserRole.rider,
      );
      expect(rider.effectiveVerificationStatus, 'not_submitted');
      expect(rider.isVerificationApproved, false);
      expect(rider.isVerificationPending, false);
      expect(rider.isVerificationRejected, false);
      expect(rider.documentsSubmitted, false);
    });

    test('Pending rider has documentsSubmitted true but isVerificationApproved false', () {
      final rider = UserModel(
        uid: 'u2',
        phone: '+919876543210',
        name: 'Payani Pending',
        email: 'pending@test.com',
        role: UserRole.rider,
        studentVerificationStatus: 'pending',
      );
      expect(rider.effectiveVerificationStatus, 'pending');
      expect(rider.isVerificationPending, true);
      expect(rider.isVerificationApproved, false);
      expect(rider.documentsSubmitted, true);
    });

    test('Approved rider (verified) persists through toMap/fromMap', () {
      final original = UserModel(
        uid: 'u3',
        username: 'payani_user',
        phone: '+919876543210',
        name: 'Payani Verified',
        email: 'verified@test.com',
        role: UserRole.rider,
        studentVerificationStatus: 'verified',
        verificationUpdatedAt: DateTime.utc(2026, 12, 12),
      );
      final restored = UserModel.fromMap(original.toMap());
      expect(restored.effectiveVerificationStatus, 'approved');
      expect(restored.isVerificationApproved, true);
      expect(restored.documentsSubmitted, true);
      expect(restored.role, UserRole.rider);
    });

    test('Approved driver (paakan) persists through toMap/fromMap', () {
      final original = UserModel(
        uid: 'd1',
        username: 'paakan_user',
        phone: '+919876543211',
        name: 'Paakan Verified',
        email: 'paakan@test.com',
        role: UserRole.driver,
        verificationStatus: 'approved',
        upiId: 'paakan@okaxis',
      );
      final restored = UserModel.fromMap(original.toMap());
      expect(restored.effectiveVerificationStatus, 'approved');
      expect(restored.isVerificationApproved, true);
      expect(restored.documentsSubmitted, true);
      expect(restored.role, UserRole.driver);
    });

    test('Rejected user allows resubmission (documentsSubmitted is false)', () {
      final driver = UserModel(
        uid: 'd2',
        phone: '+919876543212',
        name: 'Paakan Rejected',
        email: 'rej@test.com',
        role: UserRole.driver,
        verificationStatus: 'rejected',
        rejectionReason: 'Blurry licence photo',
      );
      expect(driver.effectiveVerificationStatus, 'rejected');
      expect(driver.isVerificationRejected, true);
      expect(driver.isVerificationApproved, false);
      expect(driver.documentsSubmitted, false);
    });
  });
}
