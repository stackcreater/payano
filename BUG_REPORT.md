# PAYANO — Bug Report

**Audit Date:** 2026-12-24  
**Live Target:** `https://payano-49f04.web.app/`  
**Live Backend:** `https://payanobackend.onrender.com`  
**Codebase:** Shared Flutter Web / Android / iOS (`mobile/`) + Python FastAPI (`backend/`)  
**UI Reference Folder Discovered:** `UI - Completed/UI - Current Progress/` (57 PNG screenshots; no folder named `UI complaint` exists in the repository)

---

## Fixed Bugs

### BUG-001 (P0 Critical): Desktop Web Login, Signup, and OTP Screens Render Completely Blank
- **Original Problem:** On desktop web viewports (`>= 768px`), navigating to `/#/login`, `/#/signup`, `/#/otp`, or being redirected from `/#/admin` or `/#/verify-documents` displays a blank `#EFF6FF` page with no form visible. Mobile viewport (`390×844`) renders properly.
- **Evidence:** `qa_screenshots/04_login_desktop.png`, `qa_screenshots/06_signup_desktop.png`, `qa_screenshots/08_admin_redirect_desktop.png`, `qa_screenshots/09_otp_desktop.png`, `qa_screenshots/10_verify_docs_desktop.png` (vs working `05_login_mobile.png`).
- **Root Cause:** `DesktopAuthWrapper` placed a `Scaffold` child (`LoginScreen`, `SignupScreen`, `OtpScreen`) directly inside a `SingleChildScrollView`, giving it unbounded vertical height (`BoxConstraints(0 <= h <= Infinity)`).
- **Modified File:** `mobile/lib/core/widgets/desktop_auth_wrapper.dart`
- **Implemented Solution:** Replaced `SingleChildScrollView` with a centered `Container` given a bounded height clamped to the viewport (`(size.height - 64).clamp(540.0, 820.0)`), allowing each inner `Scaffold` to lay out and scroll internally.
- **Verification Result:** `flutter analyze --no-pub lib` (0 errors, 0 warnings) and `flutter test` (`14/14` passed). Re-deploy to Firebase Hosting required for fix to reflect on the live URL.

---

### BUG-002 (P1 High — Payment Security): Captain Payment Screen Always Fell Back to Hardcoded Stranger UPI ID
- **Original Problem:** In `CaptainRidePaymentScreen`, if `widget.upiUri` was null/empty, the fallback UPI ID evaluated `user?.email.contains('@') == false ? ... : 'ravi.captain@okaxis'`. Because every valid email contains `@`, it **always** generated a QR code paying `ravi.captain@okaxis` instead of the real driver.
- **Root Cause:** Broken conditional logic and hardcoded placeholder UPI string.
- **Modified File:** `mobile/lib/features/driver/presentation/captain_ride_payment_screen.dart`
- **Implemented Solution:** Updated `_effectiveUpiUri` to read the captain's actual `user?.upiId.trim()`. Returns an empty string when no UPI ID is configured instead of directing funds to a hardcoded stranger UPI.
- **Verification Result:** Verified via `flutter analyze --no-pub lib` and `flutter test` (`14/14` passed).

---

### BUG-003 (P1 High — Payment Integrity): Backend Silently Used Dummy UPI ID & Allowed Negative Fares
- **Original Problem:** `POST /api/rides/{ride_id}/complete` silently fell back to `'payano.captain@upi'` if the driver had no registered UPI ID, and accepted arbitrary negative or zero `finalFare` / negative `driverEarnings`.
- **Root Cause:** Missing input validation and silent fallback default in `api_complete_ride_p2p`.
- **Modified File:** `backend/main.py`
- **Implemented Solution:** Added HTTP `400` validation rejecting ride completion when no captain UPI ID is registered, when `finalFare <= 0`, or when `driverEarnings < 0`.
- **Verification Result:** Verified via `TestClient`: negative `finalFare` → `400`, missing captain UPI → `400`, valid captain UPI → `200` with `AWAITING_PAYMENT` and valid `upi://pay?...` deep link.

---

### BUG-004 (P1 High — Authorization Bypass): Unauthenticated Empty Request Could Confirm Payment
- **Original Problem:** `POST /api/rides/{ride_id}/confirm-payment` skipped driver ownership verification whenever both the `Authorization` header and `req.driverId` were omitted (`if assigned_driver_id and caller_id and caller_id != assigned_driver_id:`).
- **Root Cause:** Missing `not caller_id` guard in authorization check.
- **Modified File:** `backend/main.py`
- **Implemented Solution:** Changed guard to `if assigned_driver_id and (not caller_id or caller_id != assigned_driver_id): raise HTTPException(403, ...)`.
- **Verification Result:** Verified via `TestClient`: empty unauthenticated request → `403`, wrong captain → `403`, assigned captain → `200`.

---

### BUG-005 (P1 High — CORS Misconfiguration): Invalid Wildcard Origin with Credentials
- **Original Problem:** `CORSMiddleware` configured `allow_origins=["*"]` with `allow_credentials=True`, which is invalid per the CORS specification.
- **Root Cause:** Overly permissive wildcard CORS setup.
- **Modified File:** `backend/main.py`
- **Implemented Solution:** Restricted `allow_origins` to `https://payano-49f04.web.app` and `https://payano-49f04.firebaseapp.com`, plus `allow_origin_regex=r"^https?://(localhost|127\.0\.0\.1)(:\d+)?$"`.
- **Verification Result:** Verified via `TestClient` OPTIONS preflight: `payano-49f04.web.app` allowed, `evil.example.com` rejected.

---

### BUG-006 (P2 Medium — API Bug): Duplicate `"status"` Key in `confirm-payment` Response
- **Original Problem:** `api_confirm_payment` returned a dictionary containing both `"status": "success"` and `"status": "COMPLETED"`, silently overwriting the first key.
- **Root Cause:** Copy-paste duplicate dictionary key in `backend/main.py`.
- **Modified File:** `backend/main.py`
- **Implemented Solution:** Replaced `"status": "success"` with `"ok": True` while keeping `"status": "COMPLETED"` for backward compatibility with existing tests.
- **Verification Result:** Verified via `TestClient`: response contains `"ok": True` and `"status": "COMPLETED"`.

---

### BUG-007 (P1 High — Product Accuracy & Visual Artifact): Landing Page Shows `"Razorpay Ready"` & Hero Circle Edge Artifact
- **Original Problem:** The live landing page badge displayed `"Razorpay Ready / Instant UPI"` even though Razorpay is not integrated (app uses Direct P2P UPI). The hero 3D JPG also showed a faint dark crescent edge along the right side of the white circular crop.
- **Evidence:** `qa_screenshots/01_landing_desktop.png`, `qa_screenshots/03_landing_mobile.png`.
- **Modified File:** `mobile/lib/features/landing/presentation/landing_screen.dart`
- **Implemented Solution:** Changed pill copy to `"Zero-Fee Direct"` / `"P2P UPI Pay"` with `Icons.qr_code_2_rounded`, and scaled `payano_hero_3d.jpg` by `1.06` inside `ClipOval` to cleanly crop the dark image border.
- **Verification Result:** Verified via `flutter analyze --no-pub lib` and `flutter test`.

---

### BUG-008 (P2 Medium — UI/UX): Onboarding Screen Has Duplicate "Skip" Button & Wide-Screen Stranding
- **Original Problem:** `OnboardingScreen` rendered two `"Skip"` buttons (top-right and bottom-left). The bottom-left `"Skip"` button also failed to call `_markOnboardingDone()`. On desktop width (`1440×900`), the heading was stranded at the far left while the illustration was centered.
- **Evidence:** `qa_screenshots/07_onboarding_desktop.png`.
- **Modified File:** `mobile/lib/features/onboarding/presentation/onboarding_screen.dart`
- **Implemented Solution:** Removed the duplicate bottom-left `"Skip"` button (keeping top-right `"Skip"` which properly calls `_markOnboardingDone()`), right-aligned the `Next` button, and constrained slide content to `maxWidth: 680` centered on desktop.
- **Verification Result:** Verified via `flutter analyze --no-pub lib` and `flutter test`.

---

## Remaining Open Issues (Flagged — Not Auto-Changed to Avoid Breaking Production Access)

| ID | Severity | Area | Description | Recommended Fix |
| :--- | :--- | :--- | :--- | :--- |
| SEC-001 | **Critical** | Client Auth | Hardcoded admin fallback password `'Admin@5645'` in `mobile/lib/core/config/app_config.dart:87` and `mobile/lib/core/services/auth_service.dart:191`. | Remove hardcoded client-side password check completely; authenticate admins solely via server-side JWT (`/auth/login`). |
| SEC-002 | **Critical** | Git Secrets | Real-looking keys (`JWT_SECRET`, `MAPPLS_REST_API_KEY`, `UPSTASH_REDIS_REST_TOKEN`, `UPSTASH_BLOB_TOKEN`, `FIREBASE_API_KEY`) are committed in `backend/.env.example`. | Rotate all exposed keys and replace values in `backend/.env.example` with placeholders. |
| SEC-003 | **High** | Backend Auth | `POST /api/rides/{ride_id}/confirm-payment` still accepts `req.driverId` from the JSON body when no `Authorization` header is sent (kept for backward compatibility with `backend/test_p2p_upi_flow.py`). | Enforce mandatory Bearer JWT verification on `confirm-payment` and update `test_p2p_upi_flow.py` to pass a JWT. |
| SEC-004 | **Medium** | Client Auth | `auth_service.dart:129` falls back to plaintext password comparison (`storedPassword == plain`) if `passwordHash` is absent. | Migrate remaining legacy Firestore users to salted hashes and remove plaintext fallback. |
| UI-001 | **Low** | Landing Mobile | Diagonal blue split creates a sharp vertical seam behind the hero text on `390×844` (`qa_screenshots/03_landing_mobile.png`). | Use a soft vertical gradient on narrow viewports instead of diagonal split. |
| UI-002 | **Low** | Login Screen | No "Forgot Password?" link on `LoginScreen`; footer wraps `"Policy."` onto its own line (`05_login_mobile.png`). | Add Forgot Password flow and adjust footer text spacing. |
| TEST-001 | **Low** | Map Test | `map_and_avatar_test.dart` logs HTTP 400 from Mappls Directions & OSRM before falling back to Valhalla (test still passes). | Fix Mappls/OSRM query parameters or mock HTTP in unit tests. |
| CODE-001 | **Info** | Lint | 17 non-blocking `info` lint hints remain in `local_notification_init.dart`, `notification_service.dart`, `document_verification_screen.dart`, `driver_settings_screen.dart`, and `app_router.dart`. | Optional style cleanup. |
