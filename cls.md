# Payano — Complete Architecture, Features & UI Specification (`cls.md`)

> **Use this specification to build the Payano Web application** matching the existing Flutter (`mobile/`) and Python FastAPI (`backend/`) implementation.

---

## 1. Roles & Naming
- **`payani`** — Passenger / Rider (`UserRole.rider`, Firestore collection: `users`, Upstash Blob prefix: `payani/{user_id}/...`)
- **`paakan`** — Driver / Captain (`UserRole.driver`, Firestore collection: `drivers`, Upstash Blob prefix: `paagan/{user_id}/...`)
- **`admin`** — Admin Portal (`UserRole.admin`)

---

## 2. Design System & Theme (Permanent Light Theme)
- **Theme Mode:** Permanent Light (`ThemeMode.light`)
- **Primary Brand Blue:** `#1565C0` / `#2563EB`
- **Deep Navy Accent:** `#0D47A1`
- **Background / Surface:** `#FFFFFF`, subtle card surface `#F1F5F9` / `#EFF6FF`
- **Status Colors:**
  - Verified / Active / In-Trip: `#10B981` / `#108A4E`
  - Pending / Warning: `#F59E0B`
  - Error / Rejected: `#DC2626` / `#EF4444`
- **Logo:** `PAYANO` wordmark (`mobile/assets/images/payano_logo.png`, `mobile/web/favicon.png`)

---

## 3. Backend & Storage Configuration
- **Live Backend Base URL:** `https://payanobackend.onrender.com`
- **WebSocket Base URL:** `wss://payanobackend.onrender.com`
- **Database:** Cloud Firestore (`users` for `payani`, `drivers` for `paakan`, `rides` for trips)
- **Blob Storage:** Upstash Blob (`UPSTASH_BLOB_TOKEN` — server-side only, never exposed to client)
- **Maps & Routing:**
  - Map Canvas: `flutter_map` + `latlong2` (Web/Android/iOS)
  - Routing, Autosuggest & Geocoding: **Mappls (MapmyIndia) REST APIs** (`MAPPLS_REST_API_KEY`) via backend proxies (`/places/autocomplete`, `/places/geocode`, `/routes/directions`) to avoid Web CORS issues.

---

## 4. Authentication & Navigation State Machine
Global `AuthState`:
```text
isAuthenticated: bool
isProfileComplete: bool
isDocumentsSubmitted: bool
isDocumentsVerified: bool
role: 'rider' | 'driver' | 'admin'
profile: UserModel
```

### Routing & Guard Rules
1. **Unauthenticated** → `/login` (public routes allowed: `/`, `/splash`, `/onboarding`, `/login`, `/signup`, `/otp`).
2. **Login (`POST /auth/login`)**:
   - Accepts **username, email, or mobile number + password** under `payani` or `paakan` role tab.
   - Fetches the **complete** user profile (`uid`, `username`, `name`, `email`, `phone`, `profileImage`, `role`, `verificationStatus`, `studentVerificationStatus`, `upiId`, `verificationFiles`) — never displays only the login identifier.
   - Never auto-triggers signup on login failure.
3. **Sign Up (`POST /auth/signup`)**:
   - Forces document verification before entering Home.
4. **Post-Auth Redirect Guard**:
   - If `isAuthenticated && !isDocumentsSubmitted` → redirect to `/verify-documents` (block back navigation to Home).
   - Once documents are submitted:
     - `payani` → `/home` (Passenger Home — **no Earnings menu/tab anywhere**)
     - `paakan` → `/driver/home` (Driver Home)
     - `admin` → `/admin` (Admin Dashboard)

---

## 5. Document Verification & Upstash Blob Flow
- **Endpoint:** `POST /verifications/register-upload` (`multipart/form-data`)
  - Fields: `role` (`payani` | `paakan`), `user_id`, `doc_type`, optional `upi_id`, `file` (or `files`).
  - Allowed types: `image/jpeg`, `image/png`, `application/pdf` (**max 5 MB per file**).
  - Uploads to Upstash Blob at `{payani|paagan}/{user_id}/{doc_type}_{timestamp}.{ext}`.
  - Writes metadata (`verificationStatus: "pending"`, `verificationFiles.{doc_type}`) to Firestore `users` (`payani`) or `drivers` (`paakan`) via Firebase Admin SDK.
  - **Atomic rollback:** If Firestore write fails, the uploaded blob is deleted automatically.
- **Required Documents:**
  - **`payani` (Passenger):**
    1. `studentIdFront` — Student / ID Card (Front)
    2. `studentIdBack` — Student / ID Card (Back)
  - **`paakan` (Driver):**
    1. `photo` — Profile Photo
    2. `aadhaar` — Aadhaar Card
    3. `license` — Driving Licence
    4. `vehicleRc` — Vehicle RC
    5. `studentId` — College ID Card
    6. `upiId` — Mandatory valid Indian UPI ID (regex `^[a-zA-Z0-9.\-_]{2,256}@[a-zA-Z]{2,64}$`, rejects email domains like `@gmail.com`)
- **Supporting Blob Endpoints:**
  - `GET /verifications/signed-url?key=...&expires_in=900` (short-lived private read URL)
  - `GET /verifications/{role}/{user_id}` (list user's stored keys)
  - `PUT /verifications/replace` (upload new version & delete `old_key`)
  - `DELETE /verifications/document?key=...` & `DELETE /verifications/{role}/{user_id}`

---

## 6. Profile Management
- Profile screen binds strictly to `currentUserProvider` (`UserModel`).
- Edit Profile (`/profile-setup`) pre-fills `name`, `profileImage`, `gender`, and `emergencyContacts` from `currentUserProvider` (no hardcoded dummy names).
- Supports both `NetworkImage` (`http...`) and local `FileImage` on mobile.

---

## 7. Real-Time Ride, Tracking & Direct P2P UPI Payment Flow
1. **Ride Booking & Routing (`payani`):**
   - Pickup & destination selection via Mappls Autosuggest (`/places/autocomplete`) + Mappls Route Adv (`/routes/directions`).
   - Live map renders pickup (green), destination (red), nearby online drivers (amber), and route polyline.
2. **Live Tracking:**
   - WebSocket stream updates driver `LatLng` and `heading` in real time.
3. **Zero-Fee Direct P2P UPI Payment:**
   - `POST /api/captains/register` — Registers/validates `paakan` UPI ID.
   - `POST /api/rides/{ride_id}/complete` — Calculates final fare, generates NPCI deep link (`upi://pay?pa=<upi>&pn=<name>&am=<fare>&cu=INR&tn=Payano%20Ride%20<id>`), sets `AWAITING_PAYMENT`, and broadcasts `RIDE_PAYMENT_DUE` via WebSocket.
   - **Rider Payment Screen:** Displays fare, captain name, UPI ID, scannable QR code (`upiUri`), and "Pay via UPI App" button; listens for `RIDE_CLOSED` to navigate to receipt.
   - **Captain Payment Screen:** Displays locked fare, scannable QR code (`upiUri`), "Paid via Cash" toggle, and "Confirm Payment Received" button calling `POST /api/rides/{ride_id}/confirm-payment` → marks `payment_status = 'COMPLETED'` and broadcasts `RIDE_CLOSED`.
