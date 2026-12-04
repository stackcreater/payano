# Payano — Modern Two-Wheeler Mobility & Bike-Taxi Platform

**Payano** is a full-stack urban two-wheeler ride-hailing and bike-taxi platform engineered for modern urban commuting. It features a unified cross-platform Flutter app (Rider, Captain/Driver, and Admin) backed by a **100% Python FastAPI** server with Firebase Admin SDK, Upstash Redis telemetry, and real-time WebSockets.

---

## ✨ Key Features

- **Auth & Verification:** Email/Phone login, Firebase ID token login (`/auth/firebase-login`), Student/ID verification, Captain document & UPI registration.
- **Rider Experience:** Live map & Google Places autocomplete, Saved Places (Home/Work/College), 4-digit start OTP, Multi-stop rides, Mid-ride drop change, Scheduled rides, Parcel delivery mode, Promo codes & Referral rewards, Ride receipts/invoices, and Live trip share links.
- **Safety & Real-Time:** WebSocket live tracking (`/ws/ride/{ride_id}`, `/ws/drivers`), In-ride chat, SOS emergency alerts, Masked call proxy, Cancellation fee policy, and FCM push notifications + in-app inbox.
- **Captain (Driver) Tools:** Online/Offline toggle, Pre-online helmet safety check, Go-To home-direction filter, Dynamic surge & demand zones, Daily/Weekly quests & incentives, and P2P UPI ride payment confirmation.

---

## 📑 Core Documentation

- 📘 **[Full App Explanation & Operational Terms of Use (APP_EXPLANATION.md)](docs/APP_EXPLANATION.md)**: End-to-end user journeys (Rider, Driver, Admin), payment architecture, and terms & conditions.
- 📱 **[Mobile App Guide (mobile/README.md)](mobile/README.md)**: Setup, architecture, and feature modules for the Flutter application.
- 📐 **[System Architecture (docs/ARCHITECTURE.md)](docs/ARCHITECTURE.md)**: Clean architecture, Riverpod state management, and ride state machine.
- 🗄️ **[Database Specification (docs/DATABASE.md)](docs/DATABASE.md)**: Cloud Firestore schemas for users, drivers, rides, and transactions.
- 🌐 **[REST API Specification (docs/API.md)](docs/API.md)**: FastAPI REST & WebSocket endpoints.

---

## 🏗️ Repository Layout

```text
payano/
├── mobile/             # Flutter Cross-Platform Application (Rider + Driver + Admin)
├── backend/            # 100% Python FastAPI Backend + Upstash Redis Telemetry
│   ├── main.py         # FastAPI REST APIs, Firebase Admin SDK & WebSocket streams
│   ├── redis_client.py # Upstash Redis caching & activity logging
│   └── run.bat         # Windows launcher for the Python FastAPI server
└── docs/               # System documentation & Terms of Use
```
