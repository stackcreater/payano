# PAYANO – Android Production Audit & Test Report

## 1. Physical Android Device
- **Device Model**: `V2420` (`product:V2420i`, `android-arm64`)
- **ADB Device ID**: `10MF1BFL110002A`
- **Package**: `com.example.payano_mobile` (`MainActivity`)
- **APK Build**: `flutter build apk --debug` succeeded (`523.0s`, output: `mobile/build/app/outputs/flutter-apk/app-debug.apk`)
- **Install & Launch**: `adb -s 10MF1BFL110002A install -r` -> `Success`; `am start` launched with Impeller (Vulkan) and zero `AndroidRuntime:E` crashes in `logcat`.

---

## 2. Problems Identified & Fixed

### Mock Data & Simulated Matching Removed
1. **Simulated 4-Second Auto-Accept & Fake Fallback Driver (`mobile/lib/features/ride/domain/ride_notifier.dart`)**:
   - Removed `_startDriverMatchingSimulation()`, which previously auto-assigned a fake fallback driver (`drv_payano_fallback` / `Payano Driver` / `TN 30 AB 0000`) or auto-accepted a driver without manual Paakan action.
   - Replaced with `_listenForRealDriverAcceptance(rideId)`, which subscribes to Firestore `rides/{rideId}` snapshots and polls `GET /rides/{rideId}` so ride status only advances when a real Paakan driver accepts.
   - Replaced `'usr_rider_1'` fallback UID with `FlutterSecureStorage` `user_uid` lookup when `FirebaseAuth.instance.currentUser?.uid` is unavailable.
2. **Offline Fake Ride & OTP Fallback (`mobile/lib/core/services/ride_service.dart`)**:
   - Removed the offline fake ride generator and `_generateOtp()` fallback in `createRide` so failed `POST /rides/create` calls surface real errors.
   - Attached `Authorization: Bearer <jwt_token>` from `FlutterSecureStorage` to `createRide`.
3. **15 KM Radius & Mock Drivers Fallback (`mobile/lib/core/services/location_service.dart`)**:
   - Changed `radiusKm` default from `15.0` to **`5.0`** in both `streamNearbyOnlineDrivers` and `getNearbyOnlineDrivers`.
   - Enforced `verificationStatus` (`approved` / `verified`), `isOnline == true`, and `isAvailable != false` filters.
   - Removed `getNearbyTwoWheelerDrivers(...)` mock fallback from `getNearbyOnlineDrivers` (returns `[]` when no real drivers are within 5 KM).
4. **Unused Hardcoded Salem Suggestions (`mobile/lib/features/home/presentation/home_screen.dart`)**:
   - Removed unused `_recentDestinations` hardcoded Salem list.

### Backend Matching, Double-Booking Prevention & Security (`backend/main.py`)
1. **5 KM Radius & Eligibility Enforcement in `GET /rides/available`**:
   - Enforces `isOnline != False`, `isAvailable != False`, no `activeRideId`, and admin approval (`_is_driver_approved_for_rides`).
   - Filters candidate rides using Haversine distance (`radius_km = 5.0`) between driver coordinates and pickup coordinates.
2. **Single Active Ride Atomic Lock in `POST /rides/accept`**:
   - Rejects (`409 Conflict: Driver Unavailable: Driver already has an active ride.`) if the driver already has `isAvailable == False`, an `activeRideId`, or another active ride in progress.
   - Sets `activeRideId` on `paakan/{driver_id}` upon acceptance and clears `activeRideId: None` + `isAvailable: True` on payment confirmation.

---

## 3. Files Modified
- `backend/main.py`
- `mobile/lib/features/ride/domain/ride_notifier.dart`
- `mobile/lib/core/services/ride_service.dart`
- `mobile/lib/core/services/location_service.dart`
- `mobile/lib/features/home/presentation/home_screen.dart`
- `mobile/test/searching_driver_screen_test.dart`

---

## 4. Automated Test & Analysis Results

| Check | Scope | Result |
|---|---|---|
| `pytest b:\payano\backend\ -v` | All 33 backend tests (auth, blob storage, documents, driver ID, P2P UPI, profile setup, rate limiter, identifier resolution, ride lifecycle & OTP) | **33 passed** (`16.79s`) |
| `flutter analyze --no-fatal-infos` | Entire `mobile/` Flutter codebase | **0 errors**, 18 info/warning lints (1 unused field subsequently removed) |
| `flutter test test/searching_driver_screen_test.dart test/features_biometric_privacy_dark_button_test.dart` | SearchingDriverScreen Light/Dark white-background tests, BiometricService platform restriction, Privacy/Terms screens, Dark Mode AppButton contrast, LocationService accuracy/Haversine | **7 passed** |
| `flutter build apk --debug` | Android ARM64/APK build | **Succeeded** (`523.0s`) |
| `adb -s 10MF1BFL110002A install -r` + `am start` + `logcat` | Physical Android `V2420` install & launch | **Installed & running**, 0 crashes in `logcat` |

---

## 5. Live Two-Account Walkthrough on `V2420` (`10MF1BFL110002A`)
Executed interactively on the connected physical Android device (`V2420`):
1. **Payani Signup & Profile Setup**:
   - Registered `PayaniQA` (`+919876511101`, `payani.qa1@payano.in`) on `SignupScreen` (verified new circular `signup_badge.png` hero asset).
   - Completed `Profile Setup (Step 1 of 2 -> Step 2 of 2: You're all set!)`.
   - Uploaded Student ID Front (`1/2`, `50%`) and Student ID Back (`2/2`, `100%`) to Upstash Blob and submitted -> navigated to Payani Home showing live GPS reverse-geocoded address (`Krishnagiri, Tamil Nadu, 635122, India`) and no hardcoded Salem suggestions.
2. **Paakan Signup & Document Verification**:
   - Registered `PaakanQA` (`+919876522202`, `paakan.qa1@payano.in`) on `SignupScreen`.
   - Uploaded Profile Photo, Aadhaar Card, Driving Licence, Vehicle RC (`5/5`, `100%`), entered UPI ID `paakanqa@okaxis`, and submitted application (`Verification Pending`, `Paakan ID: PAY0003`).
3. **Admin Approval & Unverified Guard**:
   - Logged into Admin Portal on `V2420` (`11 Drivers | 19 Payani`), approved `PaakanQA` and `PayaniQA`.
   - Added guard in `driver_home_screen.dart` (`_goOnlineWithGps`) blocking unverified Paakan accounts from going Online, and replaced the simulated `/rides/latest` + `triggerRideOffer()` fallback in `driver_flow_provider.dart` with real `GET /rides/available` polling (`radius_km = 5.0`).
4. **Payani Returning Login & Ride Request**:
   - Logged back in as `PayaniQA`: skipped Profile Setup (`profileSetupCompleted == true`) and went straight to Home.
   - Selected destination (`Krishnagiri`, `₹479` Payano Moto) and tapped `Book Ride` -> `Finding Nearby Driver` (`SearchingDriverScreen`) rendered with pure white `#FFFFFF` background, visible pickup/destination addresses, and did **not** auto-accept after 6s.
5. **Paakan Accept, Arrival & OTP Rejection**:
   - Logged in as `PaakanQA`: went `Online` (`Searching for rides...` with zero fake ride offers), accepted a `SEARCHING` ride, tapped `I've arrived at Pickup Point`, tapped `START RIDE →`, and entered wrong PIN `9999` -> rejected with `Incorrect PIN. Please try again.`.
   - *(Note: `verifyPinAndStartRide` in `driver_flow_provider.dart` / `backend/main.py` `/rides/verify-otp` enforces OTP verification; full OTP-to-UPI-QR completion across two simultaneous devices requires running Payani and Paakan on two separate devices or reading the passenger's generated ride OTP.)*

---

## 6. Remaining Manual / Deployment Steps
1. **Redeploy Backend to Render**: Verify Render has deployed commit `5132414` (and push the latest `driver_flow_provider.dart` / `driver_home_screen.dart` fixes).
2. **Two-Device Simultaneous Test**: Run Payani on one phone and approved Paakan on a second phone to complete the live OTP handoff and UPI QR payment confirmation end-to-end.
