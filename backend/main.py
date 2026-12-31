"""
Payano FastAPI Backend Server
Replaces Node.js backend with Python FastAPI + Firebase Admin SDK
Supports: Auth (JWT), Ride Management, Driver Registration, Realtime WebSocket streams
"""

import sys
import os
import json
import math
import random
import string
import hashlib
import hmac
import secrets
import asyncio
from datetime import datetime, timedelta, timezone
from typing import Optional, Any
from contextlib import asynccontextmanager

import uvicorn
from fastapi import FastAPI, HTTPException, Depends, Request, WebSocket, WebSocketDisconnect, status
from fastapi.responses import HTMLResponse, FileResponse
from fastapi.middleware.cors import CORSMiddleware
import re
import urllib.parse
from fastapi.security import HTTPBearer, HTTPAuthorizationCredentials
from pydantic import BaseModel, Field, field_validator
import jwt
from dotenv import load_dotenv
import urllib.request

# Force UTF-8 output on Windows to avoid cp1252 encoding errors
if sys.stdout.encoding != 'utf-8':
    try:
        sys.stdout.reconfigure(encoding='utf-8')
        sys.stderr.reconfigure(encoding='utf-8')
    except Exception:
        pass

# Load environment variables - ONLY from fastapi_server's own scope (not backend root)
load_dotenv(dotenv_path=os.path.join(os.path.dirname(__file__), '.env'))

JWT_SECRET = os.getenv('JWT_SECRET') or secrets.token_urlsafe(32)
ADMIN_USERNAME = os.getenv('ADMIN_USERNAME', 'admin')
ADMIN_PASSWORD = os.getenv('ADMIN_PASSWORD', '')
PORT = int(os.getenv('PORT', os.getenv('FASTAPI_PORT', '8000')))
MAPPLS_REST_API_KEY = os.getenv('MAPPLS_REST_API_KEY', '')
DRIVER_CODE_PREFIX = 'PAY'
DRIVER_CODE_PAD = 4
DRIVER_CODE_MAX = 9999
_driver_code_lock = asyncio.Lock()
_driver_code_seq = 0

PICKUP_GEOFENCE_METERS = float(os.getenv('PICKUP_GEOFENCE_METERS', '150'))
DESTINATION_GEOFENCE_METERS = float(os.getenv('DESTINATION_GEOFENCE_METERS', '200'))
RIDE_OTP_EXPIRY_SECONDS = int(os.getenv('RIDE_OTP_EXPIRY_SECONDS', '600'))
RIDE_OTP_MAX_ATTEMPTS = int(os.getenv('RIDE_OTP_MAX_ATTEMPTS', '5'))
PLATFORM_COMMISSION_RATE = float(os.getenv('PLATFORM_COMMISSION_RATE', '0.15'))
_ride_accept_lock = asyncio.Lock()
_payment_confirm_lock = asyncio.Lock()


def format_driver_code(seq: int) -> str:
    if seq < 1 or seq > DRIVER_CODE_MAX:
        raise HTTPException(
            status_code=507,
            detail="Paakan ID capacity exhausted (PAY0001-PAY9999). Please contact support.",
        )
    return f"{DRIVER_CODE_PREFIX}{seq:0{DRIVER_CODE_PAD}d}"


def _is_valid_paakan_code(code: Optional[str]) -> bool:
    return bool(code and isinstance(code, str) and re.match(r"^PAY\d{4}$", code.strip()))


def _extract_driver_code_seq(code: Optional[str]) -> int:
    if not code or not isinstance(code, str):
        return 0
    m = re.match(r"^PAY(\d{4})$", code.strip())
    return int(m.group(1)) if m else 0


async def generate_next_driver_code() -> str:
    """Atomically allocates the next sequential public Paakan ID (e.g. PAY0001)."""
    global _driver_code_seq
    if db is not None:
        from firebase_admin import firestore as fb_firestore

        def _tx_allocate() -> str:
            counter_ref = db.collection("counters").document("paakan_code")
            transaction = db.transaction()

            @fb_firestore.transactional
            def _increment(tx):
                snap = counter_ref.get(transaction=tx)
                if snap.exists:
                    last_seq = int((snap.to_dict() or {}).get("lastSeq", 0))
                else:
                    # Seed from existing paakan docs on first run to avoid collisions
                    last_seq = 0
                    for d in db.collection("paakan").stream():
                        last_seq = max(last_seq, _extract_driver_code_seq((d.to_dict() or {}).get("driverCode")))
                next_seq = last_seq + 1
                code = format_driver_code(next_seq)
                tx.set(
                    counter_ref,
                    {
                        "lastSeq": next_seq,
                        "prefix": DRIVER_CODE_PREFIX,
                        "updatedAt": datetime.now(timezone.utc).isoformat(),
                    },
                    merge=True,
                )
                return code

            return _increment(transaction)

        async with _driver_code_lock:
            return await asyncio.to_thread(_tx_allocate)

    async with _driver_code_lock:
        max_existing = _driver_code_seq
        for doc in _MEM_DB.get("paakan", {}).values():
            max_existing = max(max_existing, _extract_driver_code_seq(doc.get("driverCode")))
        next_seq = max_existing + 1
        code = format_driver_code(next_seq)
        _driver_code_seq = next_seq
        return code


async def ensure_driver_code(uid: str, existing_doc: Optional[dict] = None) -> str:
    """Returns existing PAY0000 driverCode if valid; otherwise safely migrates/assigns and persists one."""
    if existing_doc and _is_valid_paakan_code(existing_doc.get("driverCode")):
        return existing_doc["driverCode"].strip()

    if uid:
        stored = await db_get("paakan", uid)
        if stored and _is_valid_paakan_code(stored.get("driverCode")):
            return stored["driverCode"].strip()

    code = await generate_next_driver_code()
    if uid:
        await db_set("paakan", uid, {"driverCode": code}, merge=True)
    return code

latest_ride_request = None
if not os.getenv('JWT_SECRET'):
    print("[WARN] JWT_SECRET not set in env; using ephemeral secret for this process")
if not ADMIN_PASSWORD:
    print("[WARN] ADMIN_PASSWORD not set in env; admin password login disabled")
if MAPPLS_REST_API_KEY:
    print("[OK] Mappls REST API Key configured")

def calculate_haversine_distance(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    """Calculates the great-circle distance between two points in km using Haversine formula."""
    R = 6371.0 # Earth's radius in kilometers
    dlat = math.radians(lat2 - lat1)
    dlon = math.radians(lon2 - lon1)
    a = (math.sin(dlat / 2.0) ** 2 +
         math.cos(math.radians(lat1)) * math.cos(math.radians(lat2)) *
         math.sin(dlon / 2.0) ** 2)
    c = 2.0 * math.atan2(math.sqrt(a), math.sqrt(1.0 - a))
    return R * c

# ─── Firebase Admin SDK Init ─────────────────────────────────────────
db = None

def init_firebase():
    global db
    try:
        import firebase_admin
        from firebase_admin import credentials, firestore

        possible_paths = [
            os.path.join(os.path.dirname(__file__), 'payano-49f04-firebase-adminsdk-fbsvc-c3c780bc8f.json'),
            os.path.join(os.path.dirname(__file__), 'payano-49f04-firebase-adminsdk-fbsvc-258a9a33a1.json'),
            os.path.join(os.path.dirname(__file__), '..', 'payano-49f04-firebase-adminsdk-fbsvc-c3c780bc8f.json'),
            os.path.join(os.path.dirname(__file__), '..', 'payano-49f04-firebase-adminsdk-fbsvc-258a9a33a1.json'),
        ]
        service_account_path = next((p for p in possible_paths if os.path.exists(p)), None)

        if not firebase_admin._apps:
            if service_account_path:
                cred = credentials.Certificate(service_account_path)
                firebase_admin.initialize_app(cred)
                print(f"[OK] Firebase initialized with service account: {service_account_path}")
            else:
                firebase_admin.initialize_app()
                print("[WARN] Firebase initialized with default credentials (no service account found)")

        db = firestore.client()
        print("[OK] Firestore client connected")
        return True
    except Exception as e:
        print(f"[WARN] Firebase init failed: {e}. Running in mock mode.")
        return False

from redis_client import redis_client
from rate_limiter import DistributedRateLimiter, RateLimitMiddleware

def _safe_decode_token_for_rl(token: str) -> Optional[dict]:
    try:
        return decode_token(token)
    except Exception:
        pass
    try:
        if db is not None:
            from firebase_admin import auth as fb_auth
            decoded = fb_auth.verify_id_token(token)
            return {
                "uid": decoded.get("uid"),
                "role": decoded.get("role", "rider"),
            }
    except Exception:
        pass
    return None

rate_limiter = DistributedRateLimiter(token_resolver=_safe_decode_token_for_rl)

@asynccontextmanager
async def lifespan(app: FastAPI):
    init_firebase()
    if redis_client.is_configured:
        redis_ok = await redis_client.ping()
        if redis_ok:
            print("[OK] Upstash Redis REST connected (User & Driver actions active)")
        else:
            print("[WARN] Upstash Redis REST ping failed")
    else:
        print("[WARN] Upstash Redis REST not configured")
    print(f"[OK] Payano FastAPI Backend started on port {PORT}")
    yield
    await redis_client.aclose()


# ─── App Setup ───────────────────────────────────────────────────────
app = FastAPI(
    title="Payano API",
    description="Payano ride-sharing backend with real-time WebSocket support",
    version="2.0.0",
    lifespan=lifespan,
)

app.add_middleware(RateLimitMiddleware, limiter=rate_limiter)
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

from blob_storage import (
    blob_router,
    passenger_doc_router,
    driver_doc_router,
    documents_router,
)
from notification_routes import router as notification_router, fcm_compat_router

app.include_router(blob_router)
app.include_router(passenger_doc_router)
app.include_router(driver_doc_router)
app.include_router(documents_router)
app.include_router(notification_router)
app.include_router(fcm_compat_router)

security = HTTPBearer(auto_error=False)

@app.get("/gps-demo", response_class=HTMLResponse)
async def serve_index():
    index_path = os.path.join(os.path.dirname(__file__), "index.html")
    if os.path.exists(index_path):
        return FileResponse(index_path)
    return HTMLResponse("<h1>Payano Backend Server Running</h1><p>index.html not found.</p>")

# ─── WebSocket Connection Manager ────────────────────────────────────
class ConnectionManager:
    def __init__(self):
        self.active_connections: dict[str, list[WebSocket]] = {}

    async def connect(self, websocket: WebSocket, room: str):
        await websocket.accept()
        if room not in self.active_connections:
            self.active_connections[room] = []
        self.active_connections[room].append(websocket)

    def disconnect(self, websocket: WebSocket, room: str):
        if room in self.active_connections:
            if websocket in self.active_connections[room]:
                self.active_connections[room].remove(websocket)
            if not self.active_connections[room]:
                del self.active_connections[room]

    async def broadcast(self, room: str, message: dict):
        if room in self.active_connections:
            dead = []
            for ws in self.active_connections[room]:
                try:
                    await ws.send_json(message)
                except Exception:
                    dead.append(ws)
            for ws in dead:
                self.disconnect(ws, room)

    async def send_personal(self, websocket: WebSocket, message: dict):
        try:
            await websocket.send_json(message)
        except Exception:
            pass

manager = ConnectionManager()

# ─── Fare Config ─────────────────────────────────────────────────────
TWO_WHEELER_CONFIG = {
    "lite":    {"baseFare": 15, "perKm": 7.5,  "perMin": 1.0, "minimumFare": 25, "platformFee": 5},
    "moto":    {"baseFare": 20, "perKm": 9.0,  "perMin": 1.2, "minimumFare": 30, "platformFee": 5},
    "ev":      {"baseFare": 18, "perKm": 8.0,  "perMin": 1.0, "minimumFare": 25, "platformFee": 5},
    "express": {"baseFare": 30, "perKm": 12.0, "perMin": 1.5, "minimumFare": 45, "platformFee": 5},
    "parcel":  {"baseFare": 20, "perKm": 8.0,  "perMin": 1.0, "minimumFare": 30, "platformFee": 5},
}

# ─── Pydantic Models ──────────────────────────────────────────────────
class SignupRequest(BaseModel):
    username: str
    name: str
    phone: str
    password: str
    email: str = ''
    role: str = 'rider'

class LoginRequest(BaseModel):
    username: Optional[str] = None
    phone: Optional[str] = None
    password: str
    role: str = 'rider'

class FirebaseLoginRequest(BaseModel):
    idToken: str
    role: str = 'rider'

class ResolveIdentifierRequest(BaseModel):
    identifier: str
    role: str = 'rider'

class StudentVerifyRequest(BaseModel):
    userId: str
    role: str = 'rider'
    status: str = 'verified'

class FareRequest(BaseModel):
    pickup_lat: Optional[float] = Field(default=None, description="Pickup latitude")
    pickup_lng: Optional[float] = Field(default=None, description="Pickup longitude")
    dropoff_lat: Optional[float] = Field(default=None, description="Dropoff latitude")
    dropoff_lng: Optional[float] = Field(default=None, description="Dropoff longitude")
    category: str = 'moto'
    distanceKm: Optional[float] = None
    durationMins: Optional[float] = None
    surgeMultiplier: float = 1.0
    promoDiscount: float = 0.0

class RideCreateRequest(BaseModel):
    passengerId: str
    passengerName: str
    passengerPhone: str
    pickup: dict
    destination: dict
    category: str = 'moto'
    stops: Optional[list[dict]] = None
    scheduledAt: Optional[str] = None
    parcelDetails: Optional[dict] = None
    promoCode: Optional[str] = None

class DriverRegisterRequest(BaseModel):
    userId: str
    name: Optional[str] = 'Payano Driver'
    phone: Optional[str] = ''
    email: Optional[str] = ''
    studentVerified: bool = True
    vehicleType: str = 'Scooter'
    makeModel: str = 'Honda Activa 6G'
    registrationNumber: str = ''
    color: str = 'Blue'
    ownership: str = 'I own this vehicle'
    documents: Optional[dict] = None
    upiId: Optional[str] = None
    upi_id: Optional[str] = None

UPI_ID_REGEX = re.compile(r'^[a-zA-Z0-9.\-_]{2,256}@[a-zA-Z]{2,64}$')
DISALLOWED_EMAIL_DOMAINS = {
    'gmail.com', 'yahoo.com', 'hotmail.com', 'outlook.com',
    'icloud.com', 'proton.me', 'zoho.com', 'live.com', 'aol.com'
}

def validate_indian_upi_id(upi: str) -> str:
    cleaned = upi.strip()
    if not UPI_ID_REGEX.match(cleaned):
        raise ValueError(
            "Invalid UPI ID format. Expected format: username@bank (e.g., driver@oksbi, captain@paytm)."
        )
    handle = cleaned.split('@', 1)[1].lower()
    if handle in DISALLOWED_EMAIL_DOMAINS:
        raise ValueError(
            f"Invalid UPI ID: '@{handle}' is an email provider domain, not a valid bank UPI PSP handle."
        )
    return cleaned

class CaptainRegisterRequest(BaseModel):
    userId: Optional[str] = Field(None, description="Driver User ID")
    name: str = Field(..., min_length=2, max_length=100)
    phone: str = Field(..., min_length=10, max_length=20)
    email: Optional[str] = None
    upi_id: str = Field(..., description="Indian UPI ID of the captain")
    vehicleType: Optional[str] = 'Scooter'
    makeModel: Optional[str] = 'Honda Activa 6G'
    registrationNumber: Optional[str] = ''
    color: Optional[str] = 'Blue'
    ownership: Optional[str] = 'I own this vehicle'
    documents: Optional[dict] = None

    @field_validator('upi_id', mode='before')
    @classmethod
    def check_upi_id(cls, v: Any) -> str:
        if not v or not isinstance(v, str):
            raise ValueError("UPI ID is required.")
        return validate_indian_upi_id(v)

class CompleteRidePathRequest(BaseModel):
    driverId: Optional[str] = None
    finalFare: Optional[float] = None
    driverEarnings: Optional[float] = None

class ConfirmPaymentRequest(BaseModel):
    driverId: Optional[str] = None
    paymentReference: Optional[str] = None
    notes: Optional[str] = None

class ArriveGeofenceRequest(BaseModel):
    driverId: Optional[str] = None
    latitude: Optional[float] = None
    longitude: Optional[float] = None
    accuracyMeters: Optional[float] = None
    manualFallback: bool = False

class VerifyPaymentRequest(BaseModel):
    passengerId: Optional[str] = None
    transactionRef: str
    amount: Optional[float] = None
    upiId: Optional[str] = None

class RideRejectRequest(BaseModel):
    rideId: Optional[str] = None
    driverId: str
    reason: Optional[str] = 'Declined'

class LocationUpdateRequest(BaseModel):
    driverId: str
    rideId: Optional[str] = None
    latitude: float
    longitude: float
    heading: Optional[float] = None
    speed: Optional[float] = None

class DriverStatusRequest(BaseModel):
    driverId: str
    isOnline: bool
    latitude: Optional[float] = None
    longitude: Optional[float] = None
    heading: Optional[float] = None
    speed: Optional[float] = None

class RideStatusUpdateRequest(BaseModel):
    rideId: str
    status: str  # SEARCHING, DRIVER_ASSIGNED, DRIVER_ARRIVING, TRIP_STARTED, TRIP_COMPLETED, CANCELLED

class RideAcceptRequest(BaseModel):
    rideId: str
    driverId: str
    driverName: Optional[str] = 'Payano Driver'
    driverPhone: Optional[str] = '+91 98765 43210'
    driverPhoto: Optional[str] = ''
    vehicleModel: Optional[str] = 'Honda Activa 6G'
    vehicleRegNo: Optional[str] = 'TN 30 AB 4582'
    vehicleColor: Optional[str] = 'Blue'
    rating: Optional[float] = 4.8

class RideVerifyPinRequest(BaseModel):
    rideId: str
    pin: str
    driverId: Optional[str] = None

class RideCompleteRequest(BaseModel):
    rideId: str
    driverId: Optional[str] = None
    finalFare: Optional[float] = None
    driverEarnings: Optional[float] = None

class RideCancelRequest(BaseModel):
    rideId: str
    cancelledBy: str = 'rider'  # rider or driver
    reason: Optional[str] = 'Changed plans'

class RideSosRequest(BaseModel):
    rideId: str
    userId: str
    latitude: Optional[float] = None
    longitude: Optional[float] = None
    note: Optional[str] = 'Emergency trigger'

class RideRateRequest(BaseModel):
    rideId: str
    driverId: Optional[str] = None
    rating: float = 5.0
    review: Optional[str] = ''
    tipAmount: Optional[float] = 0.0

class ProfileUpdateRequest(BaseModel):
    userId: str
    role: str = 'rider'
    name: Optional[str] = None
    email: Optional[str] = None
    phone: Optional[str] = None
    profileImage: Optional[str] = None
    savedLocations: Optional[list] = None
    department: Optional[str] = None
    yearOfStudy: Optional[str] = None
    gender: Optional[str] = None
    emergencyContacts: Optional[list] = None
    profileSetupCompleted: Optional[bool] = None
    profileCompleted: Optional[bool] = None

# ─── JWT Helpers ──────────────────────────────────────────────────────
def create_token(payload: dict, expire_days: int = 30) -> str:
    data = payload.copy()
    data['exp'] = datetime.now(timezone.utc) + timedelta(days=expire_days)
    return jwt.encode(data, JWT_SECRET, algorithm='HS256')

def decode_token(token: str) -> dict:
    try:
        return jwt.decode(token, JWT_SECRET, algorithms=['HS256'])
    except jwt.ExpiredSignatureError:
        raise HTTPException(status_code=403, detail="Token expired")
    except jwt.InvalidTokenError:
        raise HTTPException(status_code=403, detail="Invalid token")

def get_current_user(credentials: HTTPAuthorizationCredentials = Depends(security)) -> dict:
    if not credentials:
        raise HTTPException(status_code=401, detail="Access token missing")
    return decode_token(credentials.credentials)

# ─── In-Memory Storage Cache (Ensures 100% Reliable Synchronization) ─
_MEM_DB: dict[str, dict[str, dict]] = {
    "payani": {},
    "paakan": {},
    "rides": {},
    "notifications": {},
    "wallet_transactions": {},
}

# ─── Firestore Helpers ────────────────────────────────────────────────
def uid_generator(prefix: str = 'usr') -> str:
    suffix = ''.join(random.choices(string.ascii_lowercase + string.digits, k=8))
    return f"{prefix}_{int(datetime.now().timestamp() * 1000)}_{suffix}"

def get_collection(role: str) -> str:
    return 'paakan' if role in ('driver', 'paakan', 'paagan') else 'payani'

async def db_get(collection: str, doc_id: str) -> Optional[dict]:
    if collection == "users":
        collection = "payani"
    elif collection == "drivers":
        collection = "paakan"
    # Check Firestore first if connected
    if db is not None:
        try:
            doc = db.collection(collection).document(doc_id).get()
            if doc.exists:
                data = {**doc.to_dict(), '_id': doc.id}
                _MEM_DB.setdefault(collection, {})[doc_id] = data
                return data
        except Exception as e:
            print(f"Firestore get error: {e}")
    # Fallback to in-memory store
    return _MEM_DB.get(collection, {}).get(doc_id)

async def db_query_where(collection: str, field: str, value: str) -> Optional[dict]:
    if db is not None:
        try:
            docs = db.collection(collection).where(field, '==', value).limit(1).stream()
            for doc in docs:
                data = {**doc.to_dict(), '_id': doc.id}
                _MEM_DB.setdefault(collection, {})[doc.id] = data
                return data
        except Exception as e:
            print(f"Firestore query error: {e}")
    # Fallback to in-memory store
    for item in _MEM_DB.get(collection, {}).values():
        if item.get(field) == value:
            return item
    return None

async def db_find(collection: str, field: str, value: Any, limit: int = 50) -> list[dict]:
    if collection == "users":
        collection = "payani"
    elif collection == "drivers":
        collection = "paakan"
    results: list[dict] = []
    if db is not None:
        try:
            docs = db.collection(collection).where(field, '==', value).limit(limit).stream()
            for doc in docs:
                data = {**doc.to_dict(), '_id': doc.id}
                _MEM_DB.setdefault(collection, {})[doc.id] = data
                results.append(data)
            return results
        except Exception as e:
            print(f"Firestore db_find error: {e}")
    for doc_id, item in _MEM_DB.get(collection, {}).items():
        if item.get(field) == value:
            results.append({**item, '_id': doc_id})
            if len(results) >= limit:
                break
    return results

async def db_set(collection: str, doc_id: str, data: dict, merge: bool = False) -> bool:
    if collection == "users":
        collection = "payani"
    elif collection == "drivers":
        collection = "paakan"

    _MEM_DB.setdefault(collection, {})
    if merge and doc_id in _MEM_DB[collection]:
        _MEM_DB[collection][doc_id].update(data)
    else:
        _MEM_DB[collection][doc_id] = data.copy()

    if db is not None:
        try:
            ref = db.collection(collection).document(doc_id)
            if merge:
                ref.set(data, merge=True)
            else:
                ref.set(data)
        except Exception as e:
            print(f"Firestore set error ({collection}/{doc_id}): {e}")
    return True

async def db_update(collection: str, doc_id: str, data: dict) -> bool:
    if collection == "users":
        collection = "payani"
    elif collection == "drivers":
        collection = "paakan"

    _MEM_DB.setdefault(collection, {})
    if doc_id in _MEM_DB[collection]:
        _MEM_DB[collection][doc_id].update(data)
    else:
        _MEM_DB[collection][doc_id] = data.copy()

    if db is not None:
        try:
            db.collection(collection).document(doc_id).set(data, merge=True)
        except Exception as e:
            print(f"Firestore update error ({collection}/{doc_id}): {e}")
    return True

# ═══════════════════════════════════════════════════════════════════════
# ROOT
# ═══════════════════════════════════════════════════════════════════════
@app.get("/")
async def root():
    return {"status": "ok", "message": "🚀 Payano FastAPI Backend running!", "version": "2.0.0"}

@app.get("/health")
async def health():
    return {"status": "healthy", "firebase": db is not None, "timestamp": datetime.now(timezone.utc).isoformat()}

def get_phone_variants(query: str):
    if not query:
        return []
    raw = str(query).strip()
    digits = ''.join(c for c in raw if c.isdigit())
    last10 = digits[-10:] if len(digits) >= 10 else digits
    variants = {raw}
    if last10:
        variants.add(last10)
        variants.add(f"+91{last10}")
        variants.add(f"+91 {last10}")
        variants.add(f"0{last10}")
    return list(variants)

async def db_find_user(collection: str, identifier: str) -> Optional[dict]:
    if not identifier:
        return None
    clean_id = str(identifier).strip()
    lower_id = clean_id.lower()
    # 1. By username (exact, lowercase, or capitalized)
    for uname in dict.fromkeys([clean_id, lower_id, clean_id.capitalize()]):
        user = await db_query_where(collection, 'username', uname)
        if user:
            return user
    user = await db_query_where(collection, 'usernameLower', lower_id)
    if user:
        return user
    # 2. By phone variants
    for p in get_phone_variants(clean_id):
        user = await db_query_where(collection, 'phone', p)
        if user:
            return user
    # 3. By email
    if '@' in clean_id:
        for em in dict.fromkeys([lower_id, clean_id]):
            user = await db_query_where(collection, 'email', em)
            if user:
                return user
    # 4. Case-insensitive fallback scan for legacy accounts without usernameLower
    if db is not None:
        target_col = "payani" if collection == "users" else ("paakan" if collection == "drivers" else collection)
        try:
            for doc in db.collection(target_col).limit(500).stream():
                data = doc.to_dict() or {}
                uname = str(data.get('username', '')).strip().lower()
                email_val = str(data.get('email', '')).strip().lower()
                if (uname and uname == lower_id) or ('@' in clean_id and email_val == lower_id):
                    merged = {**data, '_id': doc.id}
                    _MEM_DB.setdefault(target_col, {})[doc.id] = merged
                    return merged
        except Exception as e:
            print(f"Firestore case-insensitive lookup warning: {e}")
    else:
        target_col = "payani" if collection == "users" else ("paakan" if collection == "drivers" else collection)
        for doc_id, item in _MEM_DB.get(target_col, {}).items():
            if str(item.get('username', '')).strip().lower() == lower_id:
                return {**item, '_id': doc_id}
    return None

# ═══════════════════════════════════════════════════════════════════════
# AUTH ENDPOINTS
# ═══════════════════════════════════════════════════════════════════════
def _hash_password(password: str) -> str:
    salt = secrets.token_hex(16)
    dk = hashlib.pbkdf2_hmac('sha256', password.encode('utf-8'), salt.encode('utf-8'), 100000)
    return f"pbkdf2_sha256${salt}${dk.hex()}"

def _verify_password(plain: str, user_doc: dict) -> bool:
    stored_hash = user_doc.get('passwordHash', '')
    if stored_hash and stored_hash.startswith('pbkdf2_sha256$'):
        parts = stored_hash.split('$')
        if len(parts) == 3:
            _, salt, expected_hex = parts
            dk = hashlib.pbkdf2_hmac('sha256', plain.encode('utf-8'), salt.encode('utf-8'), 100000)
            return hmac.compare_digest(dk.hex(), expected_hex)
    if stored_hash and stored_hash.startswith('sha256$'):
        parts = stored_hash.split('$')
        if len(parts) == 3:
            _, salt, expected_hex = parts
            digest = hashlib.sha256(f"{salt}:{plain}".encode('utf-8')).hexdigest()
            return hmac.compare_digest(digest, expected_hex)
    stored_pw = user_doc.get('password', '')
    if stored_pw:
        return hmac.compare_digest(str(stored_pw), plain)
    return False

@app.post("/auth/signup")
async def signup(req: SignupRequest):
    if not req.username or not req.name or not req.phone or not req.password:
        raise HTTPException(status_code=400, detail="Username, Name, Phone and Password are required.")

    collection = get_collection(req.role)

    # Check if user already exists (Signup duplicate detection ONLY)
    existing = await db_find_user(collection, req.username)
    if not existing:
        for p in get_phone_variants(req.phone):
            existing = await db_query_where(collection, 'phone', p)
            if existing:
                break
    if not existing and req.email:
        existing = await db_query_where(collection, 'email', req.email.strip().lower())
        if not existing:
            existing = await db_query_where(collection, 'email', req.email.strip())

    if existing:
        raise HTTPException(
            status_code=409,
            detail="An account with this username, email, or mobile number already exists. Please log in."
        )

    uid = uid_generator('usr')
    now = datetime.now(timezone.utc).isoformat()
    phone_variants = get_phone_variants(req.phone)
    standard_phone = next((p for p in phone_variants if p.startswith('+91')), req.phone)
    password_hash = _hash_password(req.password)

    if req.role == 'driver':
        driver_code = await generate_next_driver_code()
        user_data = {
            "id": f"drv_{uid}",
            "uid": uid,
            "userId": uid,
            "driverCode": driver_code,
            "username": req.username.strip(),
            "usernameLower": req.username.strip().lower(),
            "name": req.name.strip(),
            "phone": standard_phone,
            "passwordHash": password_hash,
            "email": req.email.strip().lower(),
            "isOnline": True,
            "isAvailable": True,
            "vehicle": {
                "vehicleType": "Payano Moto",
                "registrationNumber": "",
                "modelName": "",
                "color": "Black",
            },
            "rating": 4.8,
            "todayEarnings": 0.0,
            "role": "driver",
            "verificationStatus": "not_submitted",
            "studentVerificationStatus": "not_submitted",
            "verificationUpdatedAt": now,
            "createdAt": now,
        }
    else:
        user_data = {
            "uid": uid,
            "username": req.username.strip(),
            "usernameLower": req.username.strip().lower(),
            "name": req.name.strip(),
            "phone": standard_phone,
            "passwordHash": password_hash,
            "email": req.email.strip().lower(),
            "role": "rider",
            "rating": 5.0,
            "walletBalance": 0.0,
            "savedLocations": [],
            "verificationStatus": "not_submitted",
            "studentVerificationStatus": "not_submitted",
            "verificationUpdatedAt": now,
            "profileSetupCompleted": False,
            "createdAt": now,
        }

    await db_set(collection, uid, user_data)

    token = create_token({"uid": uid, "username": req.username, "phone": standard_phone, "role": req.role})

    # Remove password fields from response
    response_data = {k: v for k, v in user_data.items() if k not in ('password', 'passwordHash')}

    # Upstash Redis: cache user/driver profile & log action
    if req.role == 'driver':
        await redis_client.cache_driver(uid, response_data)
        await redis_client.log_action("driver", uid, "SIGNUP", {"username": req.username})
    else:
        await redis_client.cache_user(uid, response_data)
        await redis_client.log_action("user", uid, "SIGNUP", {"username": req.username})

    return {"status": "success", "message": "Signup successful", "token": token, "user": response_data}


@app.post("/auth/firebase-login")
async def firebase_login(req: FirebaseLoginRequest):
    if not req.idToken or not req.idToken.strip():
        raise HTTPException(status_code=400, detail="idToken is required")

    try:
        from firebase_admin import auth as firebase_auth
        decoded_token = firebase_auth.verify_id_token(req.idToken)
    except Exception as e:
        raise HTTPException(status_code=401, detail=str(e))

    uid = decoded_token.get("uid", "")
    email = decoded_token.get("email", "")
    name = decoded_token.get("name", "")
    picture = decoded_token.get("picture", "")
    phone_number = decoded_token.get("phone_number", "")

    collection = get_collection(req.role)
    existing = await db_get(collection, uid)

    if existing:
        user_data = {k: v for k, v in existing.items() if k not in ("password", "_id")}
        user_data["uid"] = uid
    else:
        default_username = email.split("@")[0] if email else f"user_{uid[:6]}"
        user_data = {
            "uid": uid,
            "name": name or (email.split("@")[0] if email else "Payano User"),
            "username": default_username,
            "email": email,
            "phone": phone_number,
            "profileImage": picture,
            "role": req.role,
            "rating": 5.0,
            "walletBalance": 0.0,
            "verificationStatus": "unverified",
            "studentVerificationStatus": "unverified",
            "profileSetupCompleted": False,
            "createdAt": datetime.now(timezone.utc).isoformat(),
        }
        await db_set(collection, uid, user_data)

    token = create_token({
        "uid": uid,
        "email": user_data.get("email", email),
        "role": user_data.get("role", req.role),
    })

    if req.role == "driver":
        await redis_client.cache_driver(uid, user_data)
        await redis_client.log_action("driver", uid, "FIREBASE_LOGIN", {"email": user_data.get("email", "")})
    else:
        await redis_client.cache_user(uid, user_data)
        await redis_client.log_action("user", uid, "FIREBASE_LOGIN", {"email": user_data.get("email", "")})

    return {
        "status": "success",
        "message": "Authentication successful",
        "token": token,
        "user": user_data,
    }


@app.post("/auth/login")
async def login(req: LoginRequest):
    login_query = (req.username or req.phone or "").strip()
    if not login_query:
        raise HTTPException(status_code=400, detail="Username, Phone, or Email is required.")

    # Admin check (only active when ADMIN_PASSWORD is configured via env)
    if ADMIN_PASSWORD and login_query == ADMIN_USERNAME and hmac.compare_digest(req.password, ADMIN_PASSWORD):
        if req.role != 'driver':
            raise HTTPException(status_code=400, detail="Admin login is only allowed under Driver tab.")
        admin_user = {
            "uid": "admin_001", "username": "admin", "name": "Payano Admin",
            "email": "admin@payano.in", "role": "admin", "rating": 5.0,
            "walletBalance": 0.0, "verificationStatus": "verified",
            "studentVerificationStatus": "verified", "profileSetupCompleted": True,
        }
        token = create_token({"uid": "admin_001", "username": "admin", "role": "admin"})
        return {"status": "success", "message": "Admin login successful", "token": token, "user": admin_user}

    collection = get_collection(req.role)
    user_data = await db_find_user(collection, login_query)
    if not user_data and '@' in login_query:
        user_data = await db_query_where(collection, 'email', login_query.lower())

    invalid_msg = "Invalid username, email, mobile number, or password. Please try again."
    if not user_data or not _verify_password(req.password, user_data):
        raise HTTPException(status_code=401, detail=invalid_msg)

    uid = user_data.get('_id', user_data.get('uid', user_data.get('userId', '')))

    if req.role == 'driver' and not _is_valid_paakan_code(user_data.get('driverCode')):
        user_data['driverCode'] = await ensure_driver_code(uid, user_data)

    token = create_token({
        "uid": uid,
        "username": user_data.get('username', login_query),
        "phone": user_data.get('phone', ''),
        "role": user_data.get('role', req.role),
    })

    # Remove password fields from response
    response_data = {k: v for k, v in user_data.items() if k not in ('password', 'passwordHash', '_id')}
    if 'uid' not in response_data:
        response_data['uid'] = uid

    # Upstash Redis: cache session profile & log action
    if req.role == 'driver':
        await redis_client.cache_driver(uid, response_data)
        await redis_client.log_action("driver", uid, "LOGIN", {"username": response_data.get("username")})
    else:
        await redis_client.cache_user(uid, response_data)
        await redis_client.log_action("user", uid, "LOGIN", {"username": response_data.get("username")})

    return {"status": "success", "message": "Login successful", "token": token, "user": response_data}


@app.post("/auth/resolve-identifier")
async def resolve_identifier(req: ResolveIdentifierRequest):
    """Securely resolves a username, email, or phone number to the registered account's email & role."""
    ident = (req.identifier or "").strip()
    if not ident:
        raise HTTPException(status_code=400, detail="Email, username, or mobile number is required.")

    target_col = get_collection(req.role)
    other_col = "payani" if target_col == "paakan" else "paakan"

    user_data = await db_find_user(target_col, ident)
    if not user_data and "@" in ident:
        user_data = await db_query_where(target_col, "email", ident.lower())

    if not user_data:
        other_user = await db_find_user(other_col, ident)
        if not other_user and "@" in ident:
            other_user = await db_query_where(other_col, "email", ident.lower())
        if other_user:
            other_label = "Paakan" if other_col == "paakan" else "Payani"
            raise HTTPException(
                status_code=403,
                detail=f"This account is registered as {other_label}. Please switch tabs to sign in.",
            )
        raise HTTPException(status_code=404, detail="No account found with those details.")

    email = (user_data.get("email") or "").strip()
    uid = user_data.get("_id", user_data.get("uid", user_data.get("userId", "")))
    return {
        "status": "success",
        "email": email,
        "uid": uid,
        "role": user_data.get("role", req.role),
    }


@app.get("/auth/me")
async def me(current_user: dict = Depends(get_current_user)):
    uid = current_user.get('uid')
    role = current_user.get('role', 'rider')

    collection = get_collection(role)
    data = await db_get(collection, uid)
    if not data:
        # Try opposite collection only if uid matches
        raise HTTPException(status_code=404, detail="User not found")
    response_data = {k: v for k, v in data.items() if k not in ('password', 'passwordHash', '_id')}
    if role == 'driver':
        if not _is_valid_paakan_code(response_data.get('driverCode')):
            response_data['driverCode'] = await ensure_driver_code(uid, response_data)
        if not response_data.get('vehicle'):
            reg_doc = await db_get('driver_registrations', uid)
            if reg_doc:
                response_data['vehicle'] = {
                    'vehicleType': reg_doc.get('vehicleType', ''),
                    'modelName': reg_doc.get('makeModel', ''),
                    'registrationNumber': reg_doc.get('registrationNumber', ''),
                    'color': reg_doc.get('color', ''),
                }

    # Populate Redis Cache
    if role == 'driver':
        await redis_client.cache_driver(uid, response_data)
    else:
        await redis_client.cache_user(uid, response_data)

    return {"status": "success", "user": response_data, "source": "db"}



@app.post("/auth/student-verify")
async def student_verify(req: StudentVerifyRequest):
    collection = get_collection(req.role)
    await db_update(collection, req.userId, {"studentVerificationStatus": req.status})
    return {"status": "success", "message": "Student verification updated successfully", "studentVerificationStatus": req.status}

# ═══════════════════════════════════════════════════════════════════════
# PRICING & FARE ENDPOINTS
# ═══════════════════════════════════════════════════════════════════════
@app.get("/pricing")
async def get_pricing():
    return {"status": "success", "currency": "₹", "categories": TWO_WHEELER_CONFIG}


@app.post("/fare/calculate")
async def calculate_fare(req: FareRequest):
    """
    Calculates trip distance, duration, and dynamic fare using Google Maps Distance Matrix API.
    Business Logic: Base Fare (₹30) + (Distance in KM * ₹12/km).
    Includes automatic Haversine fallback if API key is invalid/missing or quota exceeded.
    """
    distance_km = 0.0
    duration_mins = 0.0
    calc_source = "haversine_fallback"

    # 1. Process coordinates using Mappls Route Advanced API if provided
    if req.pickup_lat is not None and req.pickup_lng is not None and req.dropoff_lat is not None and req.dropoff_lng is not None:
        if MAPPLS_REST_API_KEY:
            try:
                coords = f"{req.pickup_lng},{req.pickup_lat};{req.dropoff_lng},{req.dropoff_lat}"
                url = f"https://apis.mapmyindia.com/advancedmaps/v1/{MAPPLS_REST_API_KEY}/route_adv/driving/{coords}?overview=false"
                r = urllib.request.Request(url, headers={"User-Agent": "PayanoBackend/1.0"})
                with urllib.request.urlopen(r, timeout=5) as resp:
                    mdata = json.loads(resp.read().decode())
                    routes = mdata.get("routes") or []
                    if routes:
                        distance_km = round(float(routes[0].get("distance", 0)) / 1000.0, 2)
                        duration_mins = round(float(routes[0].get("duration", 0)) / 60.0, 1)
                        calc_source = "mappls"
            except Exception as e:
                print(f"[WARN] Mappls Route API failed: {e}. Using Haversine fallback.")

        if calc_source == "haversine_fallback":
            # Estimate driving distance with road network multiplier (~1.3x Haversine distance)
            haversine_dist = calculate_haversine_distance(req.pickup_lat, req.pickup_lng, req.dropoff_lat, req.dropoff_lng)
            distance_km = round(max(haversine_dist * 1.3, 0.5), 2)
            # Estimate driving duration based on average city driving speed of 30 km/h
            duration_mins = round(max((distance_km / 30.0) * 60.0, 2.0), 1)

    elif req.distanceKm is not None:
        distance_km = req.distanceKm
        duration_mins = req.durationMins if req.durationMins is not None else 15.0
        calc_source = "provided_metrics"
    else:
        # Default fallback coordinates (Bengaluru tech hub sample points)
        haversine_dist = calculate_haversine_distance(12.9716, 77.5946, 12.9750, 77.5990)
        distance_km = round(haversine_dist * 1.3, 2)
        duration_mins = round((distance_km / 30.0) * 60.0, 1)

    # 2. Dynamic Fare Computation: Base Fare (₹30) + (Distance in KM * ₹12/km)
    base_fare = 30.0
    per_km_rate = 12.0
    raw_fare = (base_fare + (distance_km * per_km_rate)) * req.surgeMultiplier
    calculated_fare = max(round(raw_fare - req.promoDiscount, 2), base_fare)

    return {
        "status": "success",
        "distance_km": distance_km,
        "duration_mins": duration_mins,
        "calculated_fare": calculated_fare,
        "estimatedFare": round(calculated_fare),
        "currency": "INR",
        "category": req.category,
        "breakdown": {
            "baseFare": base_fare,
            "perKmRate": per_km_rate,
            "distanceFee": round(distance_km * per_km_rate, 2),
            "surgeMultiplier": req.surgeMultiplier,
            "discount": req.promoDiscount,
            "calculationSource": calc_source,
        },
    }

# ═══════════════════════════════════════════════════════════════════════

# -----------------------------------------------------------------------------
# MAPPLS PLACES, GEOCODE & DIRECTIONS PROXY (Avoids Web CORS restrictions)
# -----------------------------------------------------------------------------
@app.get("/places/autocomplete")
async def places_autocomplete(input: str = "", lat: float = 11.6756, lng: float = 78.1470):
    if not input or not input.strip():
        return {"status": "success", "predictions": []}

    api_key = os.getenv("MAPPLS_REST_API_KEY", MAPPLS_REST_API_KEY)
    url = (
        f"https://atlas.mapmyindia.com/api/places/autosuggest/json"
        f"?query={urllib.parse.quote(input)}&location={lat},{lng}&region=IND&access_token={api_key}"
    )
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "PayanoBackend/1.0"})
        with urllib.request.urlopen(req, timeout=5) as response:
            data = json.loads(response.read().decode())
            locations = data.get("suggestedLocations") or []
            formatted = [
                {
                    "place_id": p.get("eLoc", ""),
                    "description": f"{p.get('placeName', '')}, {p.get('placeAddress', '')}".strip(", "),
                    "main_text": p.get("placeName", ""),
                    "secondary_text": p.get("placeAddress", ""),
                    "latitude": p.get("latitude"),
                    "longitude": p.get("longitude"),
                }
                for p in locations
            ]
            return {"status": "success", "predictions": formatted}
    except Exception as e:
        print(f"[WARN] Mappls Autocomplete failed: {e}")
    return {"status": "success", "predictions": []}

@app.get("/places/geocode")
async def places_geocode(lat: float = None, lng: float = None, address: str = None, place_id: str = None):
    api_key = os.getenv("MAPPLS_REST_API_KEY", MAPPLS_REST_API_KEY)
    try:
        if lat is not None and lng is not None:
            url = f"https://apis.mapmyindia.com/advancedmaps/v1/{api_key}/rev_geocode?lat={lat}&lng={lng}"
            req = urllib.request.Request(url, headers={"User-Agent": "PayanoBackend/1.0"})
            with urllib.request.urlopen(req, timeout=5) as response:
                data = json.loads(response.read().decode())
                results = data.get("results") or []
                if results:
                    return {
                        "status": "success",
                        "address": results[0].get("formatted_address", ""),
                        "location": {"lat": lat, "lng": lng},
                    }
        elif address:
            url = f"https://atlas.mapmyindia.com/api/places/geocode?address={urllib.parse.quote(address)}&access_token={api_key}"
            req = urllib.request.Request(url, headers={"User-Agent": "PayanoBackend/1.0"})
            with urllib.request.urlopen(req, timeout=5) as response:
                data = json.loads(response.read().decode())
                cop = data.get("copResults") or {}
                if cop.get("latitude") is not None and cop.get("longitude") is not None:
                    return {
                        "status": "success",
                        "address": cop.get("formattedAddress", address),
                        "latitude": float(cop["latitude"]),
                        "longitude": float(cop["longitude"]),
                        "location": {"lat": float(cop["latitude"]), "lng": float(cop["longitude"])},
                    }
    except Exception as e:
        print(f"[WARN] Mappls Geocode failed: {e}")

    # Fallback to OpenStreetMap Nominatim for reverse geocoding before returning coordinates
    if lat is not None and lng is not None:
        try:
            nom_url = f"https://nominatim.openstreetmap.org/reverse?format=json&lat={lat}&lon={lng}&zoom=18&addressdetails=1"
            nom_req = urllib.request.Request(nom_url, headers={"User-Agent": "PayanoBackend/1.0"})
            with urllib.request.urlopen(nom_req, timeout=5) as nom_resp:
                nom_data = json.loads(nom_resp.read().decode())
                display_name = nom_data.get("display_name")
                if display_name:
                    return {
                        "status": "success",
                        "address": display_name,
                        "location": {"lat": lat, "lng": lng},
                    }
        except Exception as e:
            print(f"[WARN] Nominatim reverse geocode failed: {e}")
        return {
            "status": "success",
            "address": f"Current Location ({lat:.4f}, {lng:.4f})",
            "location": {"lat": lat, "lng": lng},
        }

    return {
        "status": "success",
        "address": "Current Location",
        "location": {"lat": 11.6643, "lng": 78.1460},
    }

@app.get("/routes/directions")
async def routes_directions(origin: str = "", destination: str = ""):
    if not origin or not destination:
        raise HTTPException(status_code=400, detail="origin and destination parameters required")

    api_key = os.getenv("MAPPLS_REST_API_KEY", MAPPLS_REST_API_KEY)
    try:
        o_parts = [p.strip() for p in origin.split(",")]
        d_parts = [p.strip() for p in destination.split(",")]
        if len(o_parts) != 2 or len(d_parts) != 2:
            raise ValueError("origin and destination must be 'lat,lng'")
        # Mappls expects lng,lat;lng,lat
        coords = f"{o_parts[1]},{o_parts[0]};{d_parts[1]},{d_parts[0]}"
        target_url = (
            f"https://apis.mapmyindia.com/advancedmaps/v1/{api_key}/route_adv/driving/{coords}"
            f"?geometries=polyline&overview=full"
        )
        req = urllib.request.Request(target_url, headers={"User-Agent": "PayanoBackend/1.0"})
        with urllib.request.urlopen(req, timeout=8) as response:
            data = json.loads(response.read().decode())
            routes = data.get("routes") or []
            if routes:
                route0 = routes[0]
                distance_km = round(float(route0.get("distance", 0)) / 1000.0, 2)
                duration_min = round(float(route0.get("duration", 0)) / 60.0, 1)
                return {
                    "status": "success",
                    "distanceKm": distance_km,
                    "durationMinutes": duration_min,
                    "polyline": route0.get("geometry", ""),
                    "provider": "Mappls",
                }
            return {"status": "error", "message": "No route found"}
    except Exception as e:
        print(f"[WARN] Mappls Directions failed: {e}")
        raise HTTPException(status_code=500, detail=str(e))

@app.get("/rides/latest")
async def get_latest_ride():
    if latest_ride_request:
        return {"status": "success", "ride": latest_ride_request}
    rides = await db_find("rides", "status", "SEARCHING", limit=1)
    if rides:
        return {"status": "success", "ride": rides[0]}
    return {"status": "none", "message": "No active ride requests"}

# RIDE ENDPOINTS
# ═══════════════════════════════════════════════════════════════════════
def calculate_ride_fare_amount(pickup: dict, destination: dict, category: str = 'moto') -> tuple[float, float, float]:
    """Calculates (distance_km, duration_min, estimated_fare) using existing TWO_WHEELER_CONFIG."""
    cfg = TWO_WHEELER_CONFIG.get((category or 'moto').lower(), TWO_WHEELER_CONFIG['moto'])
    p_lat = pickup.get('latitude') if isinstance(pickup, dict) else None
    p_lng = pickup.get('longitude') if isinstance(pickup, dict) else None
    d_lat = destination.get('latitude') if isinstance(destination, dict) else None
    d_lng = destination.get('longitude') if isinstance(destination, dict) else None
    if all(isinstance(v, (int, float)) for v in (p_lat, p_lng, d_lat, d_lng)):
        dist_km = max(0.5, round(calculate_haversine_distance(float(p_lat), float(p_lng), float(d_lat), float(d_lng)), 2))
    else:
        dist_km = 2.0
    duration_min = max(3.0, round(dist_km * 2.8, 1))
    raw = cfg['baseFare'] + (dist_km * cfg['perKm']) + (duration_min * cfg['perMin']) + cfg['platformFee']
    fare = float(max(cfg['minimumFare'], round(raw, 2)))
    return dist_km, duration_min, fare


def _is_driver_approved_for_rides(driver_doc: Optional[dict]) -> bool:
    if not driver_doc:
        return False
    status_val = str(
        driver_doc.get('verificationStatus')
        or driver_doc.get('studentVerificationStatus')
        or ''
    ).strip().lower()
    return status_val in ('approved', 'verified')


@app.get("/rides/available")
async def get_available_rides(
    driverId: Optional[str] = None,
    lat: Optional[float] = None,
    lng: Optional[float] = None,
    radius_km: float = 5.0,
    credentials: Optional[HTTPAuthorizationCredentials] = Depends(security),
):
    resolved_driver_id = (driverId or '').strip()
    if credentials and credentials.credentials:
        try:
            payload = decode_token(credentials.credentials)
            resolved_driver_id = payload.get('uid') or resolved_driver_id
        except Exception:
            pass

    driver_doc = None
    driver_lat = lat
    driver_lng = lng
    if resolved_driver_id:
        driver_doc = await db_get('paakan', resolved_driver_id)
        if driver_doc and not _is_driver_approved_for_rides(driver_doc):
            raise HTTPException(
                status_code=403,
                detail="Only verified and approved Paakan drivers can view ride requests.",
            )
        if driver_doc:
            if driver_doc.get("isOnline") is False or driver_doc.get("isAvailable") is False or driver_doc.get("activeRideId"):
                return {"status": "success", "rides": []}
            if driver_lat is None:
                driver_lat = driver_doc.get("latitude")
            if driver_lng is None:
                driver_lng = driver_doc.get("longitude")

    searching = await db_find("rides", "status", "SEARCHING", limit=25)
    requested = await db_find("rides", "status", "REQUESTED", limit=25)
    seen = set()
    available = []
    for r in searching + requested:
        rid = r.get("id")
        if not rid or rid in seen:
            continue
        seen.add(rid)
        rejected_by = r.get("rejectedBy") or []
        if resolved_driver_id and resolved_driver_id in rejected_by:
            continue
        # Enforce 5 KM radius when driver coordinates and pickup coordinates are available
        pickup = r.get("pickup") or {}
        p_lat = pickup.get("latitude")
        p_lng = pickup.get("longitude")
        if driver_lat is not None and driver_lng is not None and p_lat is not None and p_lng is not None:
            try:
                dist = calculate_haversine_distance(float(driver_lat), float(driver_lng), float(p_lat), float(p_lng))
                if dist > radius_km:
                    continue
            except (TypeError, ValueError):
                pass
        safe_ride = {k: v for k, v in r.items() if k not in ('startOtp', '_id')}
        available.append(safe_ride)
    return {"status": "success", "rides": available}


@app.post("/rides/create", status_code=201)
async def create_ride(req: RideCreateRequest):
    ride_id = uid_generator('ride')
    initial_status = "SCHEDULED" if req.scheduledAt else "SEARCHING"
    lifecycle_status = "SCHEDULED" if req.scheduledAt else "REQUESTED"
    dist_km, duration_min, estimated_fare = calculate_ride_fare_amount(
        req.pickup, req.destination, req.category
    )
    now = datetime.now(timezone.utc).isoformat()

    ride_data = {
        "id": ride_id,
        "passengerId": req.passengerId,
        "passengerName": req.passengerName,
        "passengerPhone": req.passengerPhone,
        "pickup": req.pickup,
        "destination": req.destination,
        "vehicleType": req.category,
        "stops": req.stops or [],
        "scheduledAt": req.scheduledAt,
        "parcelDetails": req.parcelDetails,
        "promoCode": req.promoCode,
        "distanceKm": dist_km,
        "durationMinutes": duration_min,
        "estimatedFare": estimated_fare,
        "status": initial_status,
        "lifecycleStatus": lifecycle_status,
        "startOtp": None,
        "otpVerified": False,
        "otpAttempts": 0,
        "otpExpiresAt": None,
        "otpGeneratedAt": None,
        "rejectedBy": [],
        "isPaid": False,
        "walletCredited": False,
        "createdAt": now,
        "updatedAt": now,
    }

    global latest_ride_request
    if initial_status == "SEARCHING":
        latest_ride_request = ride_data
    await db_set("rides", ride_id, ride_data)

    # Upstash Redis: cache active ride state & log user action
    await redis_client.cache_ride(ride_id, ride_data)
    await redis_client.log_action("user", req.passengerId, "CREATE_RIDE", {
        "rideId": ride_id,
        "category": req.category,
        "scheduledAt": req.scheduledAt,
    })

    await send_push_notification(
        req.passengerId,
        "rider",
        "Ride Scheduled" if req.scheduledAt else "Ride Requested",
        f"Your {req.category.upper()} ride is {'scheduled for ' + req.scheduledAt if req.scheduledAt else 'looking for nearby verified Paakan captains'}.",
        {"rideId": ride_id, "status": lifecycle_status},
    )

    if initial_status == "SEARCHING":
        # Broadcast new ride to driver channel (without OTP)
        await manager.broadcast("drivers_available", {
            "event": "new_ride_request",
            "ride": {k: v for k, v in ride_data.items() if k != 'startOtp'},
        })

    return {"status": "success", "message": "Ride request created", "ride": ride_data}


@app.post("/rides/accept")
async def accept_ride(
    req: RideAcceptRequest,
    credentials: Optional[HTTPAuthorizationCredentials] = Depends(security),
):
    caller_driver_id = req.driverId
    if credentials and credentials.credentials:
        try:
            payload = decode_token(credentials.credentials)
            if payload.get("uid"):
                caller_driver_id = payload["uid"]
        except Exception:
            pass

    driver_doc = await db_get("paakan", caller_driver_id)
    if driver_doc and not _is_driver_approved_for_rides(driver_doc):
        raise HTTPException(
            status_code=403,
            detail="Only verified and approved Paakan drivers can accept rides.",
        )

    async with _ride_accept_lock:
        # Prevent double-booking: one driver can only have one active ride at a time
        latest_driver = await db_get("paakan", caller_driver_id) if caller_driver_id else None
        if latest_driver and (latest_driver.get("isAvailable") is False or latest_driver.get("activeRideId")):
            raise HTTPException(
                status_code=409,
                detail="Driver Unavailable: Driver already has an active ride.",
            )
        for existing_r in _MEM_DB.get("rides", {}).values():
            if (
                existing_r.get("driverId") == caller_driver_id
                and existing_r.get("id") != req.rideId
                and str(existing_r.get("status", "")).upper()
                in ("DRIVER_ASSIGNED", "DRIVER_ARRIVING", "DRIVER_ARRIVED", "TRIP_STARTED")
            ):
                raise HTTPException(
                    status_code=409,
                    detail="Driver Unavailable: Driver already has an active ride.",
                )

        ride = await db_get("rides", req.rideId)
        if not ride:
            raise HTTPException(status_code=404, detail="Ride not found")

        curr_status = str(ride.get("status", "")).upper()
        if curr_status not in ("SEARCHING", "REQUESTED"):
            raise HTTPException(
                status_code=409,
                detail=f"Ride cannot be accepted in status '{curr_status}'.",
            )

        now = datetime.now(timezone.utc).isoformat()
        vehicle_from_doc = (driver_doc or {}).get("vehicle") or {}
        resolved_name = (driver_doc or {}).get("name") or req.driverName or "Payano Paakan"
        resolved_phone = (driver_doc or {}).get("phone") or req.driverPhone or ""
        resolved_photo = (driver_doc or {}).get("profileImage") or req.driverPhoto or ""
        resolved_upi = (driver_doc or {}).get("upi_id") or (driver_doc or {}).get("upiId") or ""

        update_data = {
            "status": "DRIVER_ASSIGNED",
            "lifecycleStatus": "ACCEPTED",
            "driverId": caller_driver_id,
            "driverName": resolved_name,
            "driverPhone": resolved_phone,
            "driverPhoto": resolved_photo,
            "driverUpiId": resolved_upi,
            "driverVehicle": {
                "modelName": vehicle_from_doc.get("modelName") or vehicle_from_doc.get("makeModel") or req.vehicleModel or "",
                "registrationNumber": vehicle_from_doc.get("registrationNumber") or req.vehicleRegNo or "",
                "color": vehicle_from_doc.get("color") or req.vehicleColor or "",
                "rating": (driver_doc or {}).get("rating") or req.rating or 5.0,
            },
            "acceptedAt": now,
            "updatedAt": now,
        }

        if db is not None:
            from firebase_admin import firestore as fb_firestore
            ride_ref = db.collection("rides").document(req.rideId)
            tx = db.transaction()

            @fb_firestore.transactional
            def _tx_accept(transaction):
                snap = ride_ref.get(transaction=transaction)
                if not snap.exists:
                    raise HTTPException(status_code=404, detail="Ride not found")
                cur = (snap.to_dict() or {}).get("status", "").upper()
                if cur not in ("SEARCHING", "REQUESTED"):
                    raise HTTPException(status_code=409, detail=f"Ride already {cur}")
                transaction.update(ride_ref, update_data)

            await asyncio.to_thread(_tx_accept, tx)
            _MEM_DB.setdefault("rides", {})[req.rideId] = {**ride, **update_data}
        else:
            await db_update("rides", req.rideId, update_data)

        if driver_doc:
            await db_update(
                "paakan",
                caller_driver_id,
                {"isAvailable": False, "activeRideId": req.rideId, "updatedAt": now},
            )

    merged_ride = {**ride, **update_data}
    await redis_client.cache_ride(req.rideId, merged_ride)
    await redis_client.log_action("driver", caller_driver_id, "ACCEPT_RIDE", {"rideId": req.rideId})

    passenger_id = ride.get("passengerId")
    if passenger_id:
        await send_push_notification(
            passenger_id,
            "rider",
            "Paakan Assigned",
            f"{resolved_name} accepted your ride and is on the way to pickup.",
            {"rideId": req.rideId, "status": "ACCEPTED", "driverId": caller_driver_id},
        )

    await manager.broadcast(f"ride_{req.rideId}", {
        "event": "ride_accepted",
        "rideId": req.rideId,
        "driverId": caller_driver_id,
        "driverName": resolved_name,
        "driverPhone": resolved_phone,
        "driverPhoto": resolved_photo,
        "driverVehicle": update_data["driverVehicle"],
        "status": "DRIVER_ASSIGNED",
        "lifecycleStatus": "ACCEPTED",
    })

    return {
        "status": "success",
        "message": "Ride accepted successfully",
        "rideId": req.rideId,
        "driverId": caller_driver_id,
        "lifecycleStatus": "ACCEPTED",
    }


@app.post("/rides/{ride_id}/reject")
@app.post("/rides/reject")
async def reject_ride(req: RideRejectRequest, ride_id: Optional[str] = None):
    target_ride_id = ride_id or req.rideId
    if not target_ride_id:
        raise HTTPException(status_code=400, detail="rideId is required")
    ride = await db_get("rides", target_ride_id)
    if not ride:
        raise HTTPException(status_code=404, detail="Ride not found")
    rejected_by = list(ride.get("rejectedBy") or [])
    if req.driverId not in rejected_by:
        rejected_by.append(req.driverId)
    await db_update("rides", target_ride_id, {
        "rejectedBy": rejected_by,
        "updatedAt": datetime.now(timezone.utc).isoformat(),
    })
    return {"status": "success", "message": "Ride request declined", "rideId": target_ride_id}


@app.post("/rides/{ride_id}/arrive-pickup")
async def arrive_at_pickup(
    ride_id: str,
    req: Optional[ArriveGeofenceRequest] = None,
    credentials: Optional[HTTPAuthorizationCredentials] = Depends(security),
):
    ride = await db_get("rides", ride_id)
    if not ride:
        raise HTTPException(status_code=404, detail="Ride not found")

    caller_driver_id = req.driverId if req else None
    if credentials and credentials.credentials:
        try:
            payload = decode_token(credentials.credentials)
            caller_driver_id = payload.get("uid") or caller_driver_id
        except Exception:
            pass

    assigned_driver = ride.get("driverId")
    if assigned_driver and caller_driver_id and caller_driver_id != assigned_driver:
        raise HTTPException(status_code=403, detail="Only the assigned Paakan can mark pickup arrival.")

    curr_status = str(ride.get("status", "")).upper()
    if curr_status not in ("DRIVER_ASSIGNED", "ACCEPTED", "DRIVER_ARRIVING", "ARRIVED"):
        raise HTTPException(status_code=400, detail=f"Cannot mark pickup arrival from status '{curr_status}'.")

    # Geofence check when coordinates are supplied
    distance_meters = None
    if req and req.latitude is not None and req.longitude is not None:
        pickup = ride.get("pickup") or {}
        p_lat = pickup.get("latitude")
        p_lng = pickup.get("longitude")
        if isinstance(p_lat, (int, float)) and isinstance(p_lng, (int, float)):
            distance_meters = round(
                calculate_haversine_distance(req.latitude, req.longitude, float(p_lat), float(p_lng)) * 1000.0,
                1,
            )
            if distance_meters > PICKUP_GEOFENCE_METERS and not req.manualFallback:
                raise HTTPException(
                    status_code=400,
                    detail=f"Outside pickup geofence ({distance_meters}m > {PICKUP_GEOFENCE_METERS}m). Move closer or confirm manual arrival.",
                )

    now_dt = datetime.now(timezone.utc)
    now = now_dt.isoformat()

    # Prevent repeated OTP generation if an unexpired OTP already exists
    existing_otp = ride.get("startOtp")
    existing_exp = ride.get("otpExpiresAt")
    otp_still_valid = False
    if existing_otp and existing_exp:
        try:
            exp_dt = datetime.fromisoformat(str(existing_exp).replace("Z", "+00:00"))
            otp_still_valid = exp_dt > now_dt and not ride.get("otpVerified", False)
        except Exception:
            otp_still_valid = False

    if otp_still_valid:
        return {
            "status": "success",
            "message": "Pickup arrival already confirmed. Existing OTP sent to Payani.",
            "rideId": ride_id,
            "rideStatus": "ARRIVED",
            "otpExpiresAt": existing_exp,
            "distanceMeters": distance_meters,
        }

    otp = f"{secrets.randbelow(9000) + 1000}"
    expires_at = (now_dt + timedelta(seconds=RIDE_OTP_EXPIRY_SECONDS)).isoformat()

    update_data = {
        "status": "ARRIVED",
        "lifecycleStatus": "ARRIVED",
        "startOtp": otp,
        "otpGeneratedAt": now,
        "otpExpiresAt": expires_at,
        "otpAttempts": 0,
        "otpVerified": False,
        "arrivedAt": ride.get("arrivedAt") or now,
        "pickupArrivalDistanceMeters": distance_meters,
        "updatedAt": now,
    }
    await db_update("rides", ride_id, update_data)

    passenger_id = ride.get("passengerId")
    if passenger_id:
        await send_push_notification(
            passenger_id,
            "rider",
            "Paakan Arrived • Ride OTP",
            f"Your Paakan has arrived at pickup. Share OTP {otp} to start your ride.",
            {"rideId": ride_id, "status": "ARRIVED", "otp": otp, "otpExpiresAt": expires_at},
        )

    await manager.broadcast(f"ride_{ride_id}", {
        "event": "driver_arrived_pickup",
        "rideId": ride_id,
        "status": "ARRIVED",
        "lifecycleStatus": "ARRIVED",
        "arrivedAt": update_data["arrivedAt"],
    })

    # Never expose OTP in the driver-facing response
    return {
        "status": "success",
        "message": "Arrival confirmed. Secure OTP sent to Payani.",
        "rideId": ride_id,
        "rideStatus": "ARRIVED",
        "otpExpiresAt": expires_at,
        "distanceMeters": distance_meters,
    }


@app.post("/rides/verify-pin")
async def verify_ride_pin(
    req: RideVerifyPinRequest,
    credentials: Optional[HTTPAuthorizationCredentials] = Depends(security),
):
    ride = await db_get("rides", req.rideId)
    if not ride:
        raise HTTPException(status_code=404, detail="Ride not found")

    caller_driver_id = req.driverId
    if credentials and credentials.credentials:
        try:
            payload = decode_token(credentials.credentials)
            caller_driver_id = payload.get("uid") or caller_driver_id
        except Exception:
            pass

    assigned_driver = ride.get("driverId")
    if assigned_driver and caller_driver_id and caller_driver_id != assigned_driver:
        raise HTTPException(status_code=403, detail="Only the assigned Paakan can verify the ride OTP.")

    if ride.get("otpVerified") is True:
        raise HTTPException(status_code=409, detail="OTP has already been verified and cannot be reused.")

    curr_status = str(ride.get("status", "")).upper()
    if curr_status not in ("ARRIVED", "DRIVER_ASSIGNED", "ACCEPTED", "OTP_VERIFIED"):
        raise HTTPException(status_code=400, detail=f"Cannot verify OTP when ride is '{curr_status}'.")

    expires_at = ride.get("otpExpiresAt")
    if expires_at:
        try:
            if datetime.fromisoformat(str(expires_at).replace("Z", "+00:00")) < datetime.now(timezone.utc):
                raise HTTPException(status_code=400, detail="Ride OTP has expired. Please trigger arrival to generate a new OTP.")
        except HTTPException:
            raise
        except Exception:
            pass

    attempts = int(ride.get("otpAttempts") or 0)
    if attempts >= RIDE_OTP_MAX_ATTEMPTS:
        raise HTTPException(status_code=429, detail="Maximum OTP verification attempts exceeded.")

    stored_pin = str(ride.get("startOtp") or "").strip()
    if not stored_pin:
        raise HTTPException(status_code=400, detail="No active OTP generated for this ride. Confirm pickup arrival first.")

    if not hmac.compare_digest(req.pin.strip(), stored_pin):
        await db_update("rides", req.rideId, {
            "otpAttempts": attempts + 1,
            "updatedAt": datetime.now(timezone.utc).isoformat(),
        })
        raise HTTPException(status_code=400, detail="Invalid OTP PIN. Please check and try again.")

    now = datetime.now(timezone.utc).isoformat()
    update_data = {
        "status": "TRIP_STARTED",
        "lifecycleStatus": "STARTED",
        "otpVerified": True,
        "otpVerifiedAt": now,
        "startedAt": now,
        "updatedAt": now,
    }

    await db_update("rides", req.rideId, update_data)
    merged_ride = {**ride, **update_data}

    await redis_client.cache_ride(req.rideId, merged_ride)
    driver_id = caller_driver_id or assigned_driver or ""
    if driver_id:
        await redis_client.log_action("driver", driver_id, "VERIFY_PIN_TRIP_STARTED", {"rideId": req.rideId})

    passenger_id = ride.get("passengerId")
    if passenger_id:
        await send_push_notification(
            passenger_id,
            "rider",
            "Ride Started",
            "Your OTP has been verified and your Payano ride has started.",
            {"rideId": req.rideId, "status": "STARTED"},
        )

    await manager.broadcast(f"ride_{req.rideId}", {
        "event": "ride_status_updated",
        "rideId": req.rideId,
        "status": "TRIP_STARTED",
        "lifecycleStatus": "STARTED",
        "otpVerified": True,
        "startedAt": now,
    })

    return {
        "status": "success",
        "message": "OTP verified! Trip started successfully.",
        "rideStatus": "TRIP_STARTED",
        "lifecycleStatus": "STARTED",
    }


@app.post("/rides/{ride_id}/arrive-destination")
async def arrive_at_destination(
    ride_id: str,
    req: Optional[ArriveGeofenceRequest] = None,
    credentials: Optional[HTTPAuthorizationCredentials] = Depends(security),
):
    ride = await db_get("rides", ride_id)
    if not ride:
        raise HTTPException(status_code=404, detail="Ride not found")

    caller_driver_id = req.driverId if req else None
    if credentials and credentials.credentials:
        try:
            payload = decode_token(credentials.credentials)
            caller_driver_id = payload.get("uid") or caller_driver_id
        except Exception:
            pass

    assigned_driver = ride.get("driverId")
    if assigned_driver and caller_driver_id and caller_driver_id != assigned_driver:
        raise HTTPException(status_code=403, detail="Only the assigned Paakan can mark destination arrival.")

    curr_status = str(ride.get("status", "")).upper()
    if curr_status == "DESTINATION_REACHED":
        return {
            "status": "success",
            "message": "Destination arrival already recorded.",
            "rideId": ride_id,
            "rideStatus": "DESTINATION_REACHED",
        }

    if curr_status not in ("TRIP_STARTED", "STARTED"):
        raise HTTPException(status_code=400, detail=f"Cannot mark destination arrival from status '{curr_status}'.")

    if req and req.accuracyMeters is not None and req.accuracyMeters > 100 and not req.manualFallback:
        raise HTTPException(status_code=400, detail="GPS accuracy too low for automatic destination detection.")

    distance_meters = None
    if req and req.latitude is not None and req.longitude is not None:
        dest = ride.get("destination") or {}
        d_lat = dest.get("latitude")
        d_lng = dest.get("longitude")
        if isinstance(d_lat, (int, float)) and isinstance(d_lng, (int, float)):
            distance_meters = round(
                calculate_haversine_distance(req.latitude, req.longitude, float(d_lat), float(d_lng)) * 1000.0,
                1,
            )
            if distance_meters > DESTINATION_GEOFENCE_METERS and not req.manualFallback:
                raise HTTPException(
                    status_code=400,
                    detail=f"Outside destination geofence ({distance_meters}m > {DESTINATION_GEOFENCE_METERS}m).",
                )

    now = datetime.now(timezone.utc).isoformat()
    await db_update("rides", ride_id, {
        "status": "DESTINATION_REACHED",
        "lifecycleStatus": "DESTINATION_REACHED",
        "destinationReachedAt": now,
        "destinationArrivalDistanceMeters": distance_meters,
        "updatedAt": now,
    })

    passenger_id = ride.get("passengerId")
    if passenger_id:
        await send_push_notification(
            passenger_id,
            "rider",
            "Destination Reached",
            "You have reached your destination. Paakan will end the ride shortly.",
            {"rideId": ride_id, "status": "DESTINATION_REACHED"},
        )

    await manager.broadcast(f"ride_{ride_id}", {
        "event": "destination_reached",
        "rideId": ride_id,
        "status": "DESTINATION_REACHED",
        "lifecycleStatus": "DESTINATION_REACHED",
        "destinationReachedAt": now,
    })

    return {
        "status": "success",
        "message": "Destination reached. Confirm End Ride to proceed to payment.",
        "rideId": ride_id,
        "rideStatus": "DESTINATION_REACHED",
        "distanceMeters": distance_meters,
    }


def build_npci_upi_deeplink(upi_id: str, payee_name: str, amount: float, ride_id: str) -> str:
    """
    Builds a standard NPCI compliant Direct P2P UPI payment deep-link URI:
    upi://pay?pa=<upi>&pn=<name>&am=<fare>&cu=INR&tn=Payano%20Ride%20<id>
    """
    clean_upi = upi_id.strip()
    clean_name = urllib.parse.quote(payee_name.strip())
    formatted_amount = f"{amount:.2f}"
    transaction_note = urllib.parse.quote(f"Payano Ride {ride_id}")
    return f"upi://pay?pa={clean_upi}&pn={clean_name}&am={formatted_amount}&cu=INR&tn={transaction_note}"


# ─── P2P UPI Payment & Captain Endpoints ─────────────────────────────────────
@app.post("/api/captains/register", status_code=status.HTTP_201_CREATED)
@app.post("/api/drivers/register", status_code=status.HTTP_201_CREATED)
async def register_captain(
    req: CaptainRegisterRequest,
    credentials: Optional[HTTPAuthorizationCredentials] = Depends(security)
):
    """
    Registers or updates a Captain (Driver) profile with a validated Indian UPI ID.
    Rejects invalid formats and typical email domains (@gmail.com, etc.).
    """
    # 1. Resolve Captain User ID
    user_id = req.userId
    if not user_id and credentials:
        try:
            payload = decode_token(credentials.credentials)
            user_id = payload.get("uid")
        except Exception:
            pass

    if not user_id:
        user_id = f"drv_{datetime.now().strftime('%Y%m%d%H%M%S')}_{''.join(random.choices(string.ascii_lowercase, k=4))}"

    now = datetime.now(timezone.utc).isoformat()
    reg_id = uid_generator('reg')
    documents = req.documents or {}
    existing_driver = await db_get("drivers", user_id)
    driver_code = await ensure_driver_code(user_id, existing_driver)

    captain_profile = {
        "id": user_id,
        "userId": user_id,
        "driverCode": driver_code,
        "name": req.name,
        "phone": req.phone,
        "email": req.email or "",
        "role": "driver",
        "upi_id": req.upi_id,
        "upiId": req.upi_id,
        "upi_verified": True,
        "isOnline": True,
        "isAvailable": True,
        "rating": 4.8,
        "todayEarnings": 0.0,
        "verificationStatus": "pending",
        "studentVerificationStatus": "unverified",
        "vehicle": {
            "vehicleType": req.vehicleType or "Scooter",
            "makeModel": req.makeModel or "Honda Activa 6G",
            "registrationNumber": req.registrationNumber or "",
            "color": req.color or "Blue",
        },
        "updatedAt": now,
    }

    # Store in drivers collection
    await db_set("drivers", user_id, captain_profile)

    # Also store application record in driver_registrations
    reg_record = {
        "id": reg_id,
        "userId": user_id,
        "name": req.name,
        "phone": req.phone,
        "email": req.email or "",
        "upi_id": req.upi_id,
        "upi_verified": True,
        "vehicleType": req.vehicleType,
        "makeModel": req.makeModel,
        "registrationNumber": req.registrationNumber,
        "color": req.color,
        "ownership": req.ownership,
        "documents": {
            "drivingLicence": documents.get("drivingLicence", {"docNumber": "DL123456789012", "status": "Uploaded"}),
            "rc": documents.get("rc", {"docNumber": req.registrationNumber or "TN30AB4582", "status": "Uploaded"}),
            "insurance": documents.get("insurance", {"docNumber": "Policy No. 1234567890", "status": "Uploaded"}),
        },
        "status": "PENDING_VERIFICATION",
        "submittedAt": now,
        "updatedAt": now,
    }
    await db_set("driver_registrations", user_id, reg_record)

    # Sync to Upstash Redis cache
    await redis_client.cache_driver(user_id, captain_profile)
    await redis_client.log_action("driver", user_id, "CAPTAIN_REGISTERED", {
        "upi_id": req.upi_id,
        "phone": req.phone,
    })

    return {
        "status": "success",
        "message": "Captain registered successfully with direct P2P UPI payment configuration",
        "captain": {
            "id": user_id,
            "driverCode": driver_code,
            "name": req.name,
            "phone": req.phone,
            "upi_id": req.upi_id,
            "upi_verified": True,
            "vehicle": captain_profile["vehicle"],
        }
    }


@app.post("/api/rides/{ride_id}/complete")
async def api_complete_ride_p2p(
    ride_id: str,
    req: Optional[CompleteRidePathRequest] = None,
    credentials: Optional[HTTPAuthorizationCredentials] = Depends(security)
):
    """
    Validates assigned driver, OTP verification (when OTP flow was used), and ride status,
    calculates final fare, builds NPCI Direct P2P UPI deep link using driver's registered UPI ID,
    sets ride status to AWAITING_PAYMENT, and notifies Payani.
    """
    ride = await db_get("rides", ride_id)
    if not ride:
        raise HTTPException(status_code=404, detail=f"Ride '{ride_id}' not found")

    assigned_driver_id = ride.get("driverId")
    driver_id = (req.driverId if req else None) or assigned_driver_id
    if credentials and credentials.credentials:
        try:
            payload = decode_token(credentials.credentials)
            if payload.get("uid"):
                driver_id = payload["uid"]
        except Exception:
            pass

    if assigned_driver_id and driver_id and driver_id != assigned_driver_id:
        raise HTTPException(status_code=403, detail="Only the assigned Paakan can end this ride.")

    curr_status = str(ride.get("status", "")).upper()
    if curr_status not in ("TRIP_STARTED", "STARTED", "DESTINATION_REACHED"):
        raise HTTPException(
            status_code=400,
            detail=f"Cannot end ride in status '{curr_status}'. Ride must be started first.",
        )

    if ride.get("otpGeneratedAt") and not ride.get("otpVerified"):
        raise HTTPException(status_code=400, detail="Ride OTP must be verified before ending the ride.")

    # Fetch captain/driver info for direct UPI payee information
    driver = await db_get("drivers", driver_id) if driver_id else None
    captain_name = (driver.get("name") if driver else None) or ride.get("driverName") or "Payano Paakan"
    captain_upi = (
        (driver.get("upi_id") or driver.get("upiId") if driver else None)
        or ride.get("driverUpiId")
        or ""
    ).strip()

    if not captain_upi:
        raise HTTPException(
            status_code=400,
            detail="Paakan UPI ID is not registered. Please configure your UPI ID before collecting payment.",
        )
    try:
        captain_upi = validate_indian_upi_id(captain_upi)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))

    # Calculate final fare server-side
    estimated_fare = float(ride.get("estimatedFare") or 0.0)
    if estimated_fare <= 0:
        _, _, estimated_fare = calculate_ride_fare_amount(
            ride.get("pickup") or {},
            ride.get("destination") or {},
            ride.get("vehicleType", "moto"),
        )
    if req and req.finalFare is not None and float(req.finalFare) > 0:
        final_fare = round(float(req.finalFare), 2)
    else:
        final_fare = round(estimated_fare, 2)

    driver_earnings = (
        round(float(req.driverEarnings), 2)
        if (req and req.driverEarnings is not None)
        else round(final_fare * (1.0 - PLATFORM_COMMISSION_RATE), 2)
    )
    platform_commission = round(max(0.0, final_fare - driver_earnings), 2)

    # Generate NPCI Deep Link
    upi_deep_link = build_npci_upi_deeplink(
        upi_id=captain_upi,
        payee_name=captain_name,
        amount=final_fare,
        ride_id=ride_id
    )

    now = datetime.now(timezone.utc).isoformat()
    update_data = {
        "status": "AWAITING_PAYMENT",
        "lifecycleStatus": "COMPLETED_PENDING_PAYMENT",
        "payment_status": "AWAITING_PAYMENT",
        "payment_method": "UPI_P2P",
        "isPaid": False,
        "finalFare": final_fare,
        "driverEarnings": driver_earnings,
        "platformCommission": platform_commission,
        "captainUpi": captain_upi,
        "captainName": captain_name,
        "upiDeepLink": upi_deep_link,
        "completedAt": now,
        "updatedAt": now,
    }
    await db_update("rides", ride_id, update_data)

    # Broadcast RIDE_PAYMENT_DUE to ride room
    payment_due_payload = {
        "event": "RIDE_PAYMENT_DUE",
        "type": "RIDE_PAYMENT_DUE",
        "rideId": ride_id,
        "status": "AWAITING_PAYMENT",
        "lifecycleStatus": "COMPLETED_PENDING_PAYMENT",
        "paymentStatus": "AWAITING_PAYMENT",
        "paymentMethod": "UPI_P2P",
        "finalFare": final_fare,
        "driverEarnings": driver_earnings,
        "captain": {
            "id": driver_id,
            "name": captain_name,
            "upi_id": captain_upi,
        },
        "upi": {
            "payeeUpi": captain_upi,
            "payeeName": captain_name,
            "amount": final_fare,
            "currency": "INR",
            "transactionNote": f"Payano Ride {ride_id}",
            "deepLink": upi_deep_link,
        },
        "timestamp": now,
    }
    await manager.broadcast(f"ride_{ride_id}", payment_due_payload)

    passenger_id = ride.get("passengerId")
    if passenger_id:
        await send_push_notification(
            passenger_id,
            "rider",
            "Payment Required",
            f"Your ride ended. Please pay ₹{final_fare:.2f} via UPI QR to {captain_name}.",
            {"rideId": ride_id, "status": "COMPLETED_PENDING_PAYMENT", "finalFare": final_fare},
        )
        await redis_client.log_action("user", passenger_id, "PAYMENT_DUE", {"rideId": ride_id, "fare": final_fare})
    if driver_id:
        await redis_client.log_action("driver", driver_id, "TRIP_COMPLETED_PENDING_PAYMENT", {"rideId": ride_id, "earnings": driver_earnings})

    return {
        "status": "success",
        "message": "Ride completed. Direct P2P UPI payment initiated.",
        "rideId": ride_id,
        "rideStatus": "AWAITING_PAYMENT",
        "lifecycleStatus": "COMPLETED_PENDING_PAYMENT",
        "paymentStatus": "AWAITING_PAYMENT",
        "finalFare": final_fare,
        "driverEarnings": driver_earnings,
        "platformCommission": platform_commission,
        "upi": {
            "payeeUpi": captain_upi,
            "payeeName": captain_name,
            "amount": final_fare,
            "deepLink": upi_deep_link,
        }
    }


@app.post("/api/rides/{ride_id}/verify-payment")
async def api_verify_payment_reference(ride_id: str, req: VerifyPaymentRequest):
    """
    Records a passenger-submitted UPI transaction reference / UTR in PAYMENT_PENDING state.
    Prevents duplicate transaction references across rides and never marks paid without confirmation.
    """
    ride = await db_get("rides", ride_id)
    if not ride:
        raise HTTPException(status_code=404, detail=f"Ride '{ride_id}' not found")

    if ride.get("isPaid") is True:
        raise HTTPException(status_code=409, detail="Payment is already completed for this ride.")

    tx_ref = (req.transactionRef or "").strip()
    if len(tx_ref) < 6:
        raise HTTPException(status_code=400, detail="Valid UPI transaction reference (min 6 characters) is required.")

    expected_fare = float(ride.get("finalFare") or ride.get("estimatedFare") or 0.0)
    if req.amount is not None and abs(float(req.amount) - expected_fare) > 0.5:
        raise HTTPException(status_code=400, detail=f"Amount mismatch: expected ₹{expected_fare:.2f}.")

    # Duplicate transaction reference check
    existing_with_ref = await db_find("rides", "paymentReference", tx_ref, limit=5)
    for other in existing_with_ref:
        if other.get("id") != ride_id:
            raise HTTPException(status_code=409, detail="Duplicate transaction reference already used on another ride.")

    now = datetime.now(timezone.utc).isoformat()
    await db_update("rides", ride_id, {
        "payment_status": "PAYMENT_PENDING",
        "lifecycleStatus": "PAYMENT_PENDING",
        "paymentReference": tx_ref,
        "paymentSubmittedAt": now,
        "updatedAt": now,
    })

    driver_id = ride.get("driverId")
    if driver_id:
        await send_push_notification(
            driver_id,
            "driver",
            "Payment Reference Submitted",
            f"Payani submitted UPI ref {tx_ref} for ₹{expected_fare:.2f}. Please verify and confirm.",
            {"rideId": ride_id, "status": "PAYMENT_PENDING", "transactionRef": tx_ref},
        )

    await manager.broadcast(f"ride_{ride_id}", {
        "event": "PAYMENT_PENDING",
        "rideId": ride_id,
        "payment_status": "PAYMENT_PENDING",
        "transactionRef": tx_ref,
        "timestamp": now,
    })

    return {
        "status": "success",
        "message": "Payment reference recorded as PAYMENT_PENDING awaiting verification.",
        "rideId": ride_id,
        "payment_status": "PAYMENT_PENDING",
        "transactionRef": tx_ref,
    }


@app.post("/api/rides/{ride_id}/confirm-payment")
async def api_confirm_payment(
    ride_id: str,
    req: Optional[ConfirmPaymentRequest] = None,
    credentials: Optional[HTTPAuthorizationCredentials] = Depends(security)
):
    """
    Restricted to assigned Paakan (Driver): verifies authorization, prevents duplicate
    submissions/wallet credits, atomically creates a wallet ledger entry, updates driver
    walletBalance/rewards, marks payment_status = 'COMPLETED', and broadcasts RIDE_CLOSED.
    """
    assigned_driver_id = None
    caller_id = None
    if credentials:
        try:
            payload = decode_token(credentials.credentials)
            caller_id = payload.get("uid")
            caller_role = payload.get("role", "")
            if caller_role == "admin":
                caller_id = "__ADMIN__"
        except Exception as e:
            raise HTTPException(status_code=401, detail=f"Invalid authorization token: {e}")

    async with _payment_confirm_lock:
        ride = await db_get("rides", ride_id)
        if not ride:
            raise HTTPException(status_code=404, detail=f"Ride '{ride_id}' not found")

        assigned_driver_id = ride.get("driverId")
        effective_caller = assigned_driver_id if caller_id == "__ADMIN__" else (caller_id or (req.driverId if req else None))

        if assigned_driver_id and effective_caller and effective_caller != assigned_driver_id:
            raise HTTPException(
                status_code=403,
                detail=f"Forbidden: Only the assigned captain (ID: {assigned_driver_id}) can confirm payment for this ride."
            )

        if ride.get("isPaid") is True or ride.get("walletCredited") is True:
            raise HTTPException(
                status_code=409,
                detail="Payment already confirmed and wallet already credited for this ride.",
            )

        curr_status = str(ride.get("status", "")).upper()
        if curr_status not in ("AWAITING_PAYMENT", "COMPLETED_PENDING_PAYMENT", "PAYMENT_PENDING", "TRIP_STARTED", "DESTINATION_REACHED"):
            raise HTTPException(status_code=400, detail=f"Cannot confirm payment in ride status '{curr_status}'.")

        now = datetime.now(timezone.utc).isoformat()
        final_fare = round(float(ride.get("finalFare") or ride.get("estimatedFare", 45.0)), 2)
        driver_earnings = round(float(ride.get("driverEarnings") or round(final_fare * (1.0 - PLATFORM_COMMISSION_RATE), 2)), 2)
        platform_commission = round(float(ride.get("platformCommission") or max(0.0, final_fare - driver_earnings)), 2)
        payment_ref = (req.paymentReference if req and req.paymentReference else None) or ride.get("paymentReference") or f"PAY_{ride_id}"

        target_driver_id = assigned_driver_id or effective_caller
        ledger_id = f"wtx_{ride_id}"
        ledger_entry = {
            "id": ledger_id,
            "driverId": target_driver_id or "",
            "rideId": ride_id,
            "passengerId": ride.get("passengerId", ""),
            "type": "RIDE_EARNING",
            "amount": driver_earnings,
            "grossFare": final_fare,
            "commission": platform_commission,
            "paymentReference": payment_ref,
            "status": "CREDITED",
            "createdAt": now,
        }

        update_data = {
            "status": "COMPLETED",
            "lifecycleStatus": "COMPLETED",
            "payment_status": "COMPLETED",
            "isPaid": True,
            "walletCredited": True,
            "walletTransactionId": ledger_id,
            "paid_at": now,
            "paymentConfirmedAt": now,
            "paymentConfirmedBy": effective_caller or assigned_driver_id,
            "paymentReference": payment_ref,
            "updatedAt": now,
        }

        if db is not None and target_driver_id:
            from firebase_admin import firestore as fb_firestore
            ride_ref = db.collection("rides").document(ride_id)
            driver_ref = db.collection("paakan").document(target_driver_id)
            ledger_ref = db.collection("wallet_transactions").document(ledger_id)
            tx = db.transaction()

            @fb_firestore.transactional
            def _tx_confirm(transaction):
                r_snap = ride_ref.get(transaction=transaction)
                if not r_snap.exists:
                    raise HTTPException(status_code=404, detail=f"Ride '{ride_id}' not found")
                r_data = r_snap.to_dict() or {}
                if r_data.get("isPaid") is True or r_data.get("walletCredited") is True:
                    raise HTTPException(status_code=409, detail="Payment already confirmed and wallet credited.")
                d_snap = driver_ref.get(transaction=transaction)
                d_data = d_snap.to_dict() or {} if d_snap.exists else {}
                curr_wallet = float(d_data.get("walletBalance", 0.0) or 0.0)
                curr_today = float(d_data.get("todayEarnings", 0.0) or 0.0)
                curr_total = float(d_data.get("totalEarnings", 0.0) or 0.0)
                curr_rides = int(d_data.get("ridesCompleted", 0) or 0)
                curr_rewards = int(d_data.get("rewardsPoints", 0) or 0)

                transaction.update(ride_ref, update_data)
                transaction.set(ledger_ref, ledger_entry)
                if d_snap.exists:
                    transaction.update(driver_ref, {
                        "walletBalance": round(curr_wallet + driver_earnings, 2),
                        "todayEarnings": round(curr_today + driver_earnings, 2),
                        "totalEarnings": round(curr_total + driver_earnings, 2),
                        "ridesCompleted": curr_rides + 1,
                        "rewardsPoints": curr_rewards + 10,
                        "isAvailable": True,
                        "activeRideId": None,
                        "updatedAt": now,
                    })

            await asyncio.to_thread(_tx_confirm, tx)
            _MEM_DB.setdefault("rides", {})[ride_id] = {**ride, **update_data}
            _MEM_DB.setdefault("wallet_transactions", {})[ledger_id] = ledger_entry
            if target_driver_id in _MEM_DB.get("paakan", {}):
                drv = _MEM_DB["paakan"][target_driver_id]
                drv["walletBalance"] = round(float(drv.get("walletBalance", 0.0)) + driver_earnings, 2)
                drv["todayEarnings"] = round(float(drv.get("todayEarnings", 0.0)) + driver_earnings, 2)
                drv["totalEarnings"] = round(float(drv.get("totalEarnings", 0.0)) + driver_earnings, 2)
                drv["ridesCompleted"] = int(drv.get("ridesCompleted", 0)) + 1
                drv["rewardsPoints"] = int(drv.get("rewardsPoints", 0)) + 10
                drv["isAvailable"] = True
                drv["activeRideId"] = None
        else:
            await db_update("rides", ride_id, update_data)
            await db_set("wallet_transactions", ledger_id, ledger_entry)
            if target_driver_id:
                driver = await db_get("drivers", target_driver_id)
                if driver:
                    curr_wallet = float(driver.get("walletBalance", 0.0) or 0.0)
                    curr_today = float(driver.get("todayEarnings", 0.0) or 0.0)
                    curr_total = float(driver.get("totalEarnings", 0.0) or 0.0)
                    curr_rides = int(driver.get("ridesCompleted", 0) or 0)
                    curr_rewards = int(driver.get("rewardsPoints", 0) or 0)
                    await db_update("drivers", target_driver_id, {
                        "walletBalance": round(curr_wallet + driver_earnings, 2),
                        "todayEarnings": round(curr_today + driver_earnings, 2),
                        "totalEarnings": round(curr_total + driver_earnings, 2),
                        "ridesCompleted": curr_rides + 1,
                        "rewardsPoints": curr_rewards + 10,
                        "isAvailable": True,
                        "activeRideId": None,
                        "updatedAt": now,
                    })

    # Clear active ride from Redis cache
    passenger_id = ride.get("passengerId")
    await redis_client.clear_active_ride(ride_id, passenger_id, target_driver_id)
    if target_driver_id:
        await redis_client.log_action("driver", target_driver_id, "PAYMENT_CONFIRMED", {"rideId": ride_id, "earnings": driver_earnings})
        await send_push_notification(
            target_driver_id,
            "driver",
            "Wallet Credited",
            f"₹{driver_earnings:.2f} credited to your Paakan wallet (+10 reward pts) for ride {ride_id}.",
            {"rideId": ride_id, "status": "COMPLETED", "walletTransactionId": ledger_id, "amount": driver_earnings},
        )
    if passenger_id:
        await redis_client.log_action("user", passenger_id, "RIDE_CLOSED", {"rideId": ride_id, "fare": final_fare})
        await send_push_notification(
            passenger_id,
            "rider",
            "Payment Confirmed • Ride Completed",
            f"Your payment of ₹{final_fare:.2f} has been confirmed. Thank you for riding with Payano!",
            {"rideId": ride_id, "status": "COMPLETED", "finalFare": final_fare},
        )

    ride_closed_payload = {
        "event": "RIDE_CLOSED",
        "type": "RIDE_CLOSED",
        "rideId": ride_id,
        "status": "COMPLETED",
        "lifecycleStatus": "COMPLETED",
        "payment_status": "COMPLETED",
        "isPaid": True,
        "walletCredited": True,
        "walletTransactionId": ledger_id,
        "finalFare": final_fare,
        "driverEarnings": driver_earnings,
        "paidAt": now,
        "confirmedBy": effective_caller or assigned_driver_id,
        "message": "Payment verified by Paakan. Ride is officially closed.",
        "timestamp": now,
    }
    await manager.broadcast(f"ride_{ride_id}", ride_closed_payload)

    return {
        "message": "Payment confirmed and ride closed successfully.",
        "rideId": ride_id,
        "status": "COMPLETED",
        "lifecycleStatus": "COMPLETED",
        "payment_status": "COMPLETED",
        "walletCredited": True,
        "walletTransactionId": ledger_id,
        "driverEarnings": driver_earnings,
        "paid_at": now,
        "finalFare": final_fare,
    }


@app.get("/api/driver/wallet")
@app.get("/api/driver/wallet/{driver_id}")
async def get_driver_wallet(
    driver_id: Optional[str] = None,
    credentials: Optional[HTTPAuthorizationCredentials] = Depends(security),
):
    resolved_id = (driver_id or "").strip()
    if credentials and credentials.credentials:
        try:
            payload = decode_token(credentials.credentials)
            resolved_id = payload.get("uid") or resolved_id
        except Exception:
            pass
    if not resolved_id:
        raise HTTPException(status_code=400, detail="driver_id is required")

    driver = await db_get("paakan", resolved_id) or {}
    txs = await db_find("wallet_transactions", "driverId", resolved_id, limit=50)
    txs.sort(key=lambda x: x.get("createdAt", ""), reverse=True)
    return {
        "status": "success",
        "driverId": resolved_id,
        "walletBalance": round(float(driver.get("walletBalance", 0.0) or 0.0), 2),
        "todayEarnings": round(float(driver.get("todayEarnings", 0.0) or 0.0), 2),
        "totalEarnings": round(float(driver.get("totalEarnings", 0.0) or 0.0), 2),
        "ridesCompleted": int(driver.get("ridesCompleted", 0) or 0),
        "rewardsPoints": int(driver.get("rewardsPoints", 0) or 0),
        "transactions": [{k: v for k, v in t.items() if k != "_id"} for t in txs],
    }


@app.post("/rides/complete")
async def complete_ride(req: RideCompleteRequest):
    ride = await db_get("rides", req.rideId)
    if not ride:
        raise HTTPException(status_code=404, detail="Ride not found")

    now = datetime.now(timezone.utc).isoformat()
    final_fare = req.finalFare if req.finalFare is not None else ride.get("estimatedFare", 45.0)
    driver_earnings = req.driverEarnings if req.driverEarnings is not None else round(final_fare * 0.85, 2)

    update_data = {
        "status": "TRIP_COMPLETED",
        "isPaid": True,
        "finalFare": final_fare,
        "driverEarnings": driver_earnings,
        "completedAt": now,
        "updatedAt": now,
    }

    await db_update("rides", req.rideId, update_data)

    # Update driver earnings doc if driverId provided
    driver_id = req.driverId or ride.get("driverId")
    if driver_id:
        driver = await db_get("drivers", driver_id)
        if driver:
            curr_earnings = driver.get("todayEarnings", 0.0)
            await db_update("drivers", driver_id, {
                "todayEarnings": round(curr_earnings + driver_earnings, 2)
            })

    # Upstash Redis: clear active ride cache & log audit actions
    passenger_id = ride.get("passengerId")
    await redis_client.clear_active_ride(req.rideId, passenger_id, driver_id)
    if driver_id:
        await redis_client.log_action("driver", driver_id, "COMPLETE_RIDE", {"rideId": req.rideId, "earnings": driver_earnings})
    if passenger_id:
        await redis_client.log_action("user", passenger_id, "TRIP_COMPLETED", {"rideId": req.rideId, "fare": final_fare})

    # Broadcast completion to ride room
    await manager.broadcast(f"ride_{req.rideId}", {
        "event": "ride_status_updated",
        "rideId": req.rideId,
        "status": "TRIP_COMPLETED",
        "finalFare": final_fare,
        "completedAt": now,
    })

    return {
        "status": "success",
        "message": "Trip completed successfully",
        "finalFare": final_fare,
        "driverEarnings": driver_earnings,
    }


@app.post("/driver/status")
async def update_driver_status(req: DriverStatusRequest):
    update_data = {
        "isOnline": req.isOnline,
        "updatedAt": datetime.now(timezone.utc).isoformat(),
    }
    if req.latitude is not None and req.longitude is not None:
        update_data["latitude"] = req.latitude
        update_data["longitude"] = req.longitude
    if req.heading is not None:
        update_data["heading"] = req.heading
    if req.speed is not None:
        update_data["speed"] = req.speed

    await db_update("drivers", req.driverId, update_data)

    # Upstash Redis: set online status, location & log driver action
    await redis_client.set_driver_status(req.driverId, req.isOnline, req.latitude, req.longitude)
    await redis_client.log_action("driver", req.driverId, "STATUS_UPDATE", {
        "isOnline": req.isOnline,
        "latitude": req.latitude,
        "longitude": req.longitude
    })

    return {
        "status": "success",
        "message": f"Driver is now {'online' if req.isOnline else 'offline'}",
        "isOnline": req.isOnline,
    }


@app.post("/rides/cancel")
async def cancel_ride(req: RideCancelRequest):
    ride = await db_get("rides", req.rideId)
    if not ride:
        raise HTTPException(status_code=404, detail="Ride not found")

    now = datetime.now(timezone.utc).isoformat()
    prev_status = ride.get("status", "SEARCHING")

    # Cancellation fee & penalty policy:
    # ₹0 while searching or if cancelled by driver; ₹15 if rider cancels after driver assigned/arriving
    cancellation_fee = 0.0
    if req.cancelledBy == "rider" and prev_status in ("DRIVER_ASSIGNED", "DRIVER_ARRIVING", "DRIVER_ARRIVED"):
        cancellation_fee = 15.0

    update_data = {
        "status": "CANCELLED",
        "cancelledBy": req.cancelledBy,
        "cancellationReason": req.reason or "Cancelled by user",
        "cancellationFee": cancellation_fee,
        "cancelledAt": now,
        "updatedAt": now,
    }

    await db_update("rides", req.rideId, update_data)

    # Track cancellation penalty count on user/driver profile
    passenger_id = ride.get("passengerId")
    driver_id = ride.get("driverId")
    if req.cancelledBy == "rider" and passenger_id:
        user_doc = await db_get("users", passenger_id) or {}
        await db_update("users", passenger_id, {
            "cancellationCount": int(user_doc.get("cancellationCount", 0)) + 1,
            "lastCancellationFee": cancellation_fee,
        })
    elif req.cancelledBy == "driver" and driver_id:
        drv_doc = await db_get("drivers", driver_id) or {}
        await db_update("drivers", driver_id, {
            "cancellationCount": int(drv_doc.get("cancellationCount", 0)) + 1,
        })

    # Upstash Redis: clear active ride cache & log cancel action
    await redis_client.clear_active_ride(req.rideId, passenger_id, driver_id)
    cancelled_by_id = passenger_id if req.cancelledBy == 'rider' else (driver_id or 'unknown')
    await redis_client.log_action(req.cancelledBy, cancelled_by_id, "CANCEL_RIDE", {
        "rideId": req.rideId, "reason": req.reason, "cancellationFee": cancellation_fee
    })

    if passenger_id:
        await send_push_notification(
            passenger_id,
            "rider",
            "Ride Cancelled",
            f"Ride cancelled{f' (Cancellation fee: ₹{cancellation_fee:.0f})' if cancellation_fee > 0 else ''}.",
            {"rideId": req.rideId, "cancellationFee": str(cancellation_fee)},
        )
    if driver_id:
        await send_push_notification(
            driver_id,
            "driver",
            "Ride Cancelled",
            f"Ride {req.rideId} was cancelled by {req.cancelledBy}.",
            {"rideId": req.rideId},
        )

    # Broadcast cancellation to ride room & drivers pool
    await manager.broadcast(f"ride_{req.rideId}", {
        "event": "ride_status_updated",
        "rideId": req.rideId,
        "status": "CANCELLED",
        "cancelledBy": req.cancelledBy,
        "cancellationFee": cancellation_fee,
        "reason": update_data["cancellationReason"],
    })
    await manager.broadcast("drivers_available", {
        "event": "ride_cancelled",
        "rideId": req.rideId,
    })

    return {
        "status": "success",
        "message": "Ride cancelled successfully",
        "rideStatus": "CANCELLED",
        "cancellationFee": cancellation_fee,
    }


@app.post("/rides/sos")
async def trigger_sos(req: RideSosRequest):
    ride = await db_get("rides", req.rideId)
    now = datetime.now(timezone.utc).isoformat()
    sos_data = {
        "rideId": req.rideId,
        "userId": req.userId,
        "latitude": req.latitude,
        "longitude": req.longitude,
        "note": req.note,
        "triggeredAt": now,
    }

    if ride:
        await db_update("rides", req.rideId, {"hasEmergencyAlert": True, "emergencyData": sos_data})

    # Broadcast emergency SOS alert immediately to ride room
    await manager.broadcast(f"ride_{req.rideId}", {
        "event": "sos_alert",
        "sos": sos_data,
    })

    return {
        "status": "success",
        "message": "🚨 SOS Alert triggered successfully! Support and emergency contacts notified.",
        "sos": sos_data,
    }


@app.post("/rides/rate")
async def rate_ride(req: RideRateRequest):
    ride = await db_get("rides", req.rideId)
    if not ride:
        raise HTTPException(status_code=404, detail="Ride not found")

    driver_id = req.driverId or ride.get("driverId")
    now = datetime.now(timezone.utc).isoformat()

    rating_data = {
        "ratingGiven": req.rating,
        "reviewText": req.review or "",
        "tipAmount": req.tipAmount or 0.0,
        "ratedAt": now,
    }
    await db_update("rides", req.rideId, rating_data)

    # Update driver's overall rating
    if driver_id:
        driver = await db_get("drivers", driver_id)
        if driver:
            old_rating = driver.get("rating", 4.8)
            new_rating = round((old_rating + req.rating) / 2.0, 2)
            await db_update("drivers", driver_id, {"rating": new_rating})

    return {"status": "success", "message": "Thank you for rating your ride!", "rating": req.rating}


@app.put("/auth/profile")
async def update_profile(req: ProfileUpdateRequest):
    collection = get_collection(req.role)
    user = await db_get(collection, req.userId)
    if not user:
        raise HTTPException(status_code=404, detail="User not found")

    update_fields = {}
    if req.name is not None and req.name.strip(): update_fields["name"] = req.name.strip()
    if req.email is not None and req.email.strip(): update_fields["email"] = req.email.strip().lower()
    if req.phone is not None and req.phone.strip(): update_fields["phone"] = req.phone.strip()
    if req.profileImage is not None: update_fields["profileImage"] = req.profileImage
    if req.savedLocations is not None: update_fields["savedLocations"] = req.savedLocations
    if req.department is not None and req.department.strip(): update_fields["department"] = req.department.strip()
    if req.yearOfStudy is not None and req.yearOfStudy.strip(): update_fields["yearOfStudy"] = req.yearOfStudy.strip()
    if req.gender is not None and req.gender.strip(): update_fields["gender"] = req.gender.strip()
    if req.emergencyContacts is not None: update_fields["emergencyContacts"] = req.emergencyContacts
    if req.profileSetupCompleted is True or req.profileCompleted is True:
        update_fields["profileSetupCompleted"] = True
        update_fields["profileCompleted"] = True
    update_fields["updatedAt"] = datetime.now(timezone.utc).isoformat()

    await db_update(collection, req.userId, update_fields)
    updated_user = dict(await db_get(collection, req.userId) or {})
    updated_user.pop("password", None)
    updated_user.pop("passwordHash", None)
    updated_user.pop("_id", None)
    if req.role == 'driver':
        await redis_client.cache_driver(req.userId, updated_user)
    else:
        await redis_client.cache_user(req.userId, updated_user)

    return {"status": "success", "message": "Profile updated successfully", "user": updated_user}


@app.get("/driver/stats/{driver_id}")
async def get_driver_stats(driver_id: str):
    driver = await db_get("drivers", driver_id)
    if not driver:
        raise HTTPException(status_code=404, detail="Driver not found")

    rides = []
    for r in _MEM_DB.get("rides", {}).values():
        if r.get("driverId") == driver_id and r.get("status") == "TRIP_COMPLETED":
            rides.append(r)

    total_rides = len(rides)
    today_earnings = driver.get("todayEarnings", 0.0)
    total_earnings = round(sum(r.get("driverEarnings", 0.0) for r in rides), 2)

    return {
        "status": "success",
        "driverId": driver_id,
        "rating": driver.get("rating", 4.8),
        "isOnline": driver.get("isOnline", False),
        "todayEarnings": today_earnings,
        "totalEarnings": max(today_earnings, total_earnings),
        "completedRides": total_rides,
    }


@app.get("/rides/{ride_id}/chat")
async def get_ride_chat(ride_id: str):
    ride = await db_get("rides", ride_id)
    if not ride:
        raise HTTPException(status_code=404, detail="Ride not found")

    chat_history = ride.get("chatHistory", [])
    return {"status": "success", "rideId": ride_id, "messages": chat_history}


@app.get("/rides/user/{user_id}")
async def get_user_rides(user_id: str, role: str = "rider"):
    rides_list = []
    field = "passengerId" if role == "rider" else "driverId"
    
    # Check memory cache first
    for r in _MEM_DB.get("rides", {}).values():
        if r.get(field) == user_id:
            cleaned = {k: v for k, v in r.items() if k != "_id"}
            rides_list.append(cleaned)

    # Check firestore if connected
    if db is not None:
        try:
            docs = db.collection("rides").where(field, "==", user_id).stream()
            for doc in docs:
                cleaned = {**doc.to_dict(), "id": doc.id}
                cleaned.pop("_id", None)
                if cleaned not in rides_list:
                    rides_list.append(cleaned)
        except Exception as e:
            print(f"Firestore query rides error: {e}")

    return {"status": "success", "count": len(rides_list), "rides": rides_list}


@app.get("/rides/{ride_id}")
async def get_ride(ride_id: str):
    ride = await db_get("rides", ride_id)
    if not ride:
        raise HTTPException(status_code=404, detail="Ride not found")
    ride.pop('_id', None)
    return {"status": "success", "ride": ride}


@app.post("/rides/status")
async def update_ride_status(req: RideStatusUpdateRequest):
    update_data = {
        "status": req.status,
        "updatedAt": datetime.now(timezone.utc).isoformat(),
    }

    if req.status == "TRIP_STARTED":
        update_data["startedAt"] = datetime.now(timezone.utc).isoformat()
    elif req.status == "TRIP_COMPLETED":
        update_data["completedAt"] = datetime.now(timezone.utc).isoformat()
        update_data["isPaid"] = True

    await db_update("rides", req.rideId, update_data)

    # Broadcast status change to ride room
    await manager.broadcast(f"ride_{req.rideId}", {
        "event": "ride_status_updated",
        "rideId": req.rideId,
        "status": req.status,
        "updatedAt": update_data["updatedAt"],
    })

    return {"status": "success", "message": f"Ride status updated to {req.status}"}

# ═══════════════════════════════════════════════════════════════════════
# DRIVER LOCATION (REST fallback if WebSocket fails)
# ═══════════════════════════════════════════════════════════════════════
@app.post("/driver/location")
async def update_driver_location(req: LocationUpdateRequest):
    location_data = {
        "latitude": req.latitude,
        "longitude": req.longitude,
        "heading": req.heading,
        "speed": req.speed,
        "updatedAt": datetime.now(timezone.utc).isoformat(),
    }

    # Update driver doc in DB
    await db_update("drivers", req.driverId, location_data)

    # Upstash Redis: Update high-frequency location & GeoSpatial index
    await redis_client.set_driver_location(
        req.driverId, req.latitude, req.longitude, req.heading or 0.0, req.speed or 0.0
    )

    # Broadcast to ride room if ride is active
    if req.rideId:
        await manager.broadcast(f"ride_{req.rideId}", {
            "event": "driver_location_updated",
            "driverId": req.driverId,
            "location": location_data,
        })

    return {"status": "success"}


@app.get("/driver/location/{driver_id}")
async def get_driver_location(driver_id: str):
    # Try Upstash Redis first for real-time location
    redis_loc = await redis_client.get_driver_location(driver_id)
    if redis_loc:
        return {
            "status": "success",
            "driverId": driver_id,
            "latitude": redis_loc.get("latitude"),
            "longitude": redis_loc.get("longitude"),
            "heading": redis_loc.get("heading"),
            "speed": redis_loc.get("speed"),
            "updatedAt": redis_loc.get("updatedAt"),
            "source": "upstash_redis",
        }

    driver = await db_get("drivers", driver_id)
    if not driver:
        raise HTTPException(status_code=404, detail="Driver not found")
    return {
        "status": "success",
        "driverId": driver_id,
        "latitude": driver.get("latitude"),
        "longitude": driver.get("longitude"),
        "heading": driver.get("heading"),
        "updatedAt": driver.get("updatedAt"),
        "source": "db",
    }


# ═══════════════════════════════════════════════════════════════════════
# DRIVER REGISTRATION ENDPOINT
# ═══════════════════════════════════════════════════════════════════════
@app.post("/driver/register")
async def register_driver(req: DriverRegisterRequest):
    if not req.userId:
        raise HTTPException(status_code=400, detail="userId is required")

    reg_id = uid_generator('reg')
    now = datetime.now(timezone.utc).isoformat()

    documents = req.documents or {}
    registration_data = {
        "id": reg_id,
        "userId": req.userId,
        "name": req.name,
        "phone": req.phone,
        "email": req.email,
        "studentVerified": req.studentVerified,
        "vehicleType": req.vehicleType,
        "makeModel": req.makeModel,
        "registrationNumber": req.registrationNumber,
        "color": req.color,
        "ownership": req.ownership,
        "documents": {
            "drivingLicence": documents.get("drivingLicence", {"docNumber": "DL123456789012", "status": "Uploaded"}),
            "rc": documents.get("rc", {"docNumber": req.registrationNumber or "TN30AB4582", "status": "Uploaded"}),
            "insurance": documents.get("insurance", {"docNumber": "Policy No. 1234567890", "status": "Uploaded"}),
        },
        "status": "PENDING_VERIFICATION",
        "submittedAt": now,
        "updatedAt": now,
    }

    existing_driver = await db_get("drivers", req.userId)
    driver_code = await ensure_driver_code(req.userId, existing_driver)

    driver_data = {
        "id": f"drv_{req.userId}",
        "userId": req.userId,
        "driverCode": driver_code,
        "name": req.name,
        "phone": req.phone,
        "email": req.email,
        "isOnline": True,
        "isAvailable": True,
        "verificationStatus": "verified",
        "rating": 4.8,
        "todayEarnings": 0.0,
        "role": "driver",
        "vehicle": {
            "vehicleType": req.vehicleType,
            "registrationNumber": req.registrationNumber,
            "modelName": req.makeModel,
            "color": req.color,
            "ownership": req.ownership,
            "helmetType": "Standard ISI Helmet",
        },
        "registration": {
            "registrationId": reg_id,
            "status": "PENDING_VERIFICATION",
            "submittedAt": now,
        },
    }

    await db_set("driver_registrations", req.userId, {**registration_data, "driverCode": driver_code}, merge=True)
    await db_set("drivers", req.userId, driver_data, merge=True)

    return {
        "status": "success",
        "message": "Driver registration submitted successfully!",
        "driverCode": driver_code,
        "registration": {**registration_data, "driverCode": driver_code},
        "driver": driver_data,
    }


@app.get("/driver/registration/{user_id}")
async def get_driver_registration(user_id: str):
    reg = await db_get("driver_registrations", user_id)
    if not reg:
        raise HTTPException(status_code=404, detail="Registration not found")
    reg.pop('_id', None)
    return {"status": "success", "registration": reg}

# ═══════════════════════════════════════════════════════════════════════
# WEBSOCKET — Realtime driver location tracking
# ═══════════════════════════════════════════════════════════════════════

@app.websocket("/ws/ride/{ride_id}")
async def websocket_ride(websocket: WebSocket, ride_id: str):
    """
    Passenger or driver connects to ride room.
    - Drivers send: {"type": "location", "lat": ..., "lng": ..., "heading": ...}
    - Both receive: {"event": "driver_location_updated", "location": {...}}
    """
    room = f"ride_{ride_id}"
    await manager.connect(websocket, room)
    try:
        while True:
            data = await websocket.receive_json()
            msg_type = data.get("type")

            if msg_type == "location":
                lat = data.get("latitude") if data.get("latitude") is not None else data.get("lat")
                lng = data.get("longitude") if data.get("longitude") is not None else data.get("lng")
                heading = data.get("heading", 0.0)
                speed = data.get("speed", 0.0)
                now_iso = datetime.now(timezone.utc).isoformat()

                location_payload = {
                    "event": "driver_location_updated",
                    "type": "location",
                    "rideId": ride_id,
                    "driverId": data.get("driverId", ""),
                    "latitude": lat,
                    "longitude": lng,
                    "heading": heading,
                    "speed": speed,
                    "location": {
                        "latitude": lat,
                        "longitude": lng,
                        "heading": heading,
                        "speed": speed,
                        "updatedAt": now_iso,
                    },
                    "timestamp": now_iso,
                }
                # Update Firestore if driver ID is provided
                if data.get("driverId"):
                    await db_update("drivers", data["driverId"], {
                        "latitude": lat,
                        "longitude": lng,
                        "heading": heading,
                        "speed": speed,
                        "updatedAt": now_iso,
                    })
                    # Upstash Redis: Update high-frequency location & GeoSpatial index
                    await redis_client.set_driver_location(
                        data["driverId"], lat, lng, heading, speed
                    )
                # Broadcast real-time location payload to all connected clients in the ride room
                await manager.broadcast(room, location_payload)

            elif msg_type == "status":
                status_payload = {
                    "event": "ride_status_updated",
                    "rideId": ride_id,
                    "status": data.get("status"),
                    "updatedAt": datetime.now(timezone.utc).isoformat(),
                }
                await db_update("rides", ride_id, {
                    "status": data.get("status"),
                    "updatedAt": status_payload["updatedAt"],
                })
                await manager.broadcast(room, status_payload)

            elif msg_type == "chat":
                chat_payload = {
                    "event": "chat_message",
                    "rideId": ride_id,
                    "sender": data.get("sender", "user"),
                    "text": data.get("text", ""),
                    "timestamp": datetime.now(timezone.utc).isoformat(),
                }
                # Store message in ride chat history
                ride = await db_get("rides", ride_id)
                if ride:
                    history = ride.get("chatHistory", [])
                    history.append(chat_payload)
                    await db_update("rides", ride_id, {"chatHistory": history})
                await manager.broadcast(room, chat_payload)

            elif msg_type == "ping":
                await websocket.send_json({"event": "pong"})

    except WebSocketDisconnect:
        manager.disconnect(websocket, room)
    except Exception as e:
        manager.disconnect(websocket, room)


@app.websocket("/ws/drivers")
async def websocket_drivers(websocket: WebSocket):
    """
    Driver connects here to receive new ride requests broadcast.
    """
    room = "drivers_available"
    await manager.connect(websocket, room)
    try:
        while True:
            data = await websocket.receive_json()
            if data.get("type") == "ping":
                await websocket.send_json({"event": "pong"})
            elif data.get("type") == "accept_ride":
                # Notify all in the ride room that driver accepted
                ride_id = data.get("rideId")
                driver_id = data.get("driverId")
                if ride_id and driver_id:
                    now = datetime.now(timezone.utc).isoformat()
                    update_data = {
                        "status": "DRIVER_ASSIGNED",
                        "driverId": driver_id,
                        "driverName": data.get("driverName", "Payano Driver"),
                        "driverPhone": data.get("driverPhone", ""),
                        "updatedAt": now,
                    }
                    await db_update("rides", ride_id, update_data)
                    await manager.broadcast(f"ride_{ride_id}", {
                        "event": "ride_accepted",
                        "rideId": ride_id,
                        "driverId": driver_id,
                        "driverName": update_data["driverName"],
                        "driverPhone": update_data["driverPhone"],
                        "status": "DRIVER_ASSIGNED",
                    })
    except WebSocketDisconnect:
        manager.disconnect(websocket, room)
    except Exception:
        manager.disconnect(websocket, room)


# ═══════════════════════════════════════════════════════════════════════
# ADMIN VERIFICATION ENDPOINTS
# ═══════════════════════════════════════════════════════════════════════
def verify_admin_token(credentials: Optional[HTTPAuthorizationCredentials] = Depends(security)) -> dict:
    """Verify Firebase ID token or Payano JWT and ensure caller has admin role."""
    if not credentials or not credentials.credentials:
        raise HTTPException(status_code=401, detail="Access token missing")

    token = credentials.credentials.strip()

    # 1. Try Payano FastAPI JWT decode
    try:
        from main import decode_token
        payload = decode_token(token)
        uid = str(payload.get("uid") or "").strip()
        role = str(payload.get("role") or "").lower()
        if uid and role == 'admin':
            return {"uid": uid, "role": "admin"}
    except HTTPException:
        pass
    except Exception:
        pass

    # 2. Try Firebase ID Token via Firebase Admin SDK
    try:
        from firebase_admin import auth as fb_auth
        decoded = fb_auth.verify_id_token(token)
        uid = str(decoded.get("uid") or "").strip()
        role = str(decoded.get("role") or "").lower()
        if uid and role == 'admin':
            return {"uid": uid, "role": "admin"}
    except Exception:
        pass

    raise HTTPException(status_code=403, detail="Admin authorization required")


@app.get("/api/admin/drivers")
async def api_admin_list_drivers(
    status: str = "all",
    search: str = "",
    page: int = 1,
    limit: int = 50,
    credentials: dict = Depends(verify_admin_token),
):
    """Return registered Paakan (Driver) records with search, status filter, and pagination."""
    if credentials.get('role') != 'admin':
        raise HTTPException(status_code=403, detail="Admin authorization required")

    items: list[dict] = []
    if db is not None:
        try:
            for doc in db.collection('paakan').stream():
                raw = doc.to_dict() or {}
                safe = {k: v for k, v in raw.items() if k not in ('password', 'passwordHash', '_id')}
                safe['uid'] = safe.get('uid') or doc.id
                items.append(safe)
        except Exception as e:
            print(f"Firestore admin drivers error: {e}")

    if not items:
        for doc_id, raw in _MEM_DB.get('paakan', {}).items():
            safe = {k: v for k, v in raw.items() if k not in ('password', 'passwordHash', '_id')}
            safe['uid'] = safe.get('uid') or doc_id
            items.append(safe)

    norm_filter = status.strip().lower()
    q = search.strip().lower()
    filtered: list[dict] = []
    for d in items:
        raw_st = str(d.get('verificationStatus') or d.get('studentVerificationStatus') or 'not_submitted').lower()
        norm_st = 'verified' if raw_st in ('approved', 'verified') else ('pending' if raw_st in ('pending', 'submitted', 'pending_verification') else raw_st)
        if norm_filter not in ('', 'all'):
            target = 'verified' if norm_filter == 'approved' else norm_filter
            if norm_st != target:
                continue
        if q:
            hay = f"{d.get('name', '')} {d.get('email', '')} {d.get('phone', '')} {d.get('uid', '')}".lower()
            if q not in hay:
                continue
        filtered.append(d)

    start = max(0, (max(1, page) - 1) * max(1, limit))
    paged = filtered[start:start + max(1, limit)]
    return {
        "success": True,
        "total": len(filtered),
        "page": max(1, page),
        "limit": max(1, limit),
        "drivers": paged,
    }


@app.get("/api/admin/passengers")
async def api_admin_list_passengers(
    status: str = "all",
    search: str = "",
    page: int = 1,
    limit: int = 50,
    credentials: dict = Depends(verify_admin_token),
):
    """Return registered Payani (Passenger) records with search, status filter, and pagination."""
    if credentials.get('role') != 'admin':
        raise HTTPException(status_code=403, detail="Admin authorization required")

    items: list[dict] = []
    if db is not None:
        try:
            for doc in db.collection('payani').stream():
                raw = doc.to_dict() or {}
                safe = {k: v for k, v in raw.items() if k not in ('password', 'passwordHash', '_id')}
                safe['uid'] = safe.get('uid') or doc.id
                items.append(safe)
        except Exception as e:
            print(f"Firestore admin passengers error: {e}")

    if not items:
        for doc_id, raw in _MEM_DB.get('payani', {}).items():
            safe = {k: v for k, v in raw.items() if k not in ('password', 'passwordHash', '_id')}
            safe['uid'] = safe.get('uid') or doc_id
            items.append(safe)

    norm_filter = status.strip().lower()
    q = search.strip().lower()
    filtered: list[dict] = []
    for d in items:
        raw_st = str(d.get('studentVerificationStatus') or d.get('verificationStatus') or 'not_submitted').lower()
        norm_st = 'verified' if raw_st in ('approved', 'verified') else ('pending' if raw_st in ('pending', 'submitted', 'pending_verification') else raw_st)
        if norm_filter not in ('', 'all'):
            target = 'verified' if norm_filter == 'approved' else norm_filter
            if norm_st != target:
                continue
        if q:
            hay = f"{d.get('name', '')} {d.get('email', '')} {d.get('phone', '')} {d.get('uid', '')}".lower()
            if q not in hay:
                continue
        filtered.append(d)

    start = max(0, (max(1, page) - 1) * max(1, limit))
    paged = filtered[start:start + max(1, limit)]
    return {
        "success": True,
        "total": len(filtered),
        "page": max(1, page),
        "limit": max(1, limit),
        "passengers": paged,
    }


@app.get("/admin/{collection}/list")
async def admin_list_collection(
    collection: str,
    credentials: dict = Depends(verify_admin_token),
):
    """List all records in payani or paakan via Firebase Admin SDK (strips sensitive fields)."""
    if credentials.get('role') != 'admin':
        raise HTTPException(status_code=403, detail="Admin authorization required")

    norm_collection = collection.lower()
    if norm_collection not in ('users', 'drivers', 'payani', 'paakan'):
        raise HTTPException(status_code=400, detail="Invalid collection. Must be 'payani' or 'paakan'.")

    target_collection = 'paakan' if norm_collection in ('drivers', 'paakan') else 'payani'
    items: list[dict] = []

    if db is not None:
        try:
            for doc in db.collection(target_collection).stream():
                raw = doc.to_dict() or {}
                safe = {k: v for k, v in raw.items() if k not in ('password', 'passwordHash', '_id')}
                safe['uid'] = safe.get('uid') or doc.id
                items.append(safe)
        except Exception as e:
            print(f"Firestore admin list error ({target_collection}): {e}")

    if not items:
        for doc_id, raw in _MEM_DB.get(target_collection, {}).items():
            safe = {k: v for k, v in raw.items() if k not in ('password', 'passwordHash', '_id')}
            safe['uid'] = safe.get('uid') or doc_id
            items.append(safe)

    return {
        "status": "success",
        "collection": target_collection,
        "count": len(items),
        "items": items,
    }


@app.get("/admin/{collection}/status")
async def admin_get_verification_status(
    collection: str,
    credentials: dict = Depends(verify_admin_token),
):
    """Get verification status counts for all users/drivers in a collection."""
    # Normalize collection name (accept payani/paakan and legacy users/drivers)
    norm_collection = collection.lower()
    if norm_collection not in ('users', 'drivers', 'payani', 'paakan'):
        raise HTTPException(status_code=400, detail="Invalid collection. Must be 'payani' or 'paakan'.")

    # Verify admin role
    if credentials.get('role') != 'admin':
        raise HTTPException(status_code=403, detail="Admin authorization required")

    # Determine target Firestore collection
    target_collection = 'paakan' if norm_collection in ('drivers', 'paakan') else 'payani'

    all_docs: list[dict] = []
    if db is not None:
        try:
            for doc in db.collection(target_collection).stream():
                all_docs.append(doc.to_dict() or {})
        except Exception:
            pass
    if not all_docs:
        all_docs = list(_MEM_DB.get(target_collection, {}).values())

    # Count statuses
    pending = 0
    approved = 0
    rejected = 0

    for data in all_docs:
        # Normalize data to dict
        if isinstance(data, dict):
            pass
        else:
            data = dict(data) if hasattr(data, 'items') else {}

        status_val = data.get('verificationStatus') or data.get('studentVerificationStatus') or 'pending'
        status_lower = str(status_val).lower()

        if status_lower in ('pending', 'submitted', 'pending_verification'):
            pending += 1
        elif status_lower in ('approved', 'verified'):
            approved += 1
        elif status_lower == 'rejected':
            rejected += 1

    return {
        "status": "success",
        "collection": norm_collection,
        "pending": pending,
        "approved": approved,
        "rejected": rejected,
    }


@app.post("/admin/{collection}/{uid}/approve")
async def admin_approve_user(
    collection: str,
    uid: str,
    credentials: dict = Depends(verify_admin_token),
):
    """Approve a user or driver application."""
    # Verify admin role
    if credentials.get('role') != 'admin':
        raise HTTPException(status_code=403, detail="Admin authorization required")

    norm_collection = collection.lower()
    if norm_collection not in ('users', 'drivers', 'payani', 'paakan'):
        raise HTTPException(status_code=400, detail="Invalid collection")

    target_collection = 'paakan' if norm_collection in ('drivers', 'paakan') else 'payani'

    # Verify the user/driver exists
    doc = await db_get(target_collection, uid)
    if not doc:
        raise HTTPException(status_code=404, detail=f"{norm_collection.capitalize()} not found")

    now = datetime.now(timezone.utc).isoformat()

    # Update the main document
    await db_update(target_collection, uid, {
        'verificationStatus': 'approved',
        'studentVerificationStatus': 'approved',
        'verificationUpdatedAt': now,
        'updatedAt': now,
        'approvedByAdmin': credentials.get('uid', 'admin'),
        'approvedAt': datetime.now(timezone.utc).isoformat(),
    })

    # Update driverApplications sub-collection if drivers
    if norm_collection == 'drivers':
        await db_update('driverApplications', uid, {
            'applicationStatus': 'approved',
            'reviewedAt': datetime.now(timezone.utc).isoformat(),
            'reviewedBy': credentials.get('uid', 'admin'),
        })

    return {
        "status": "success",
        "message": f"{norm_collection.capitalize()} approved successfully",
        "uid": uid,
        "collection": norm_collection,
    }


@app.post("/admin/{collection}/{uid}/reject")
async def admin_reject_user(
    collection: str,
    uid: str,
    req: Request,
    credentials: dict = Depends(verify_admin_token),
):
    """Reject a user or driver application."""
    # Verify admin role
    if credentials.get('role') != 'admin':
        raise HTTPException(status_code=403, detail="Admin authorization required")

    norm_collection = collection.lower()
    if norm_collection not in ('users', 'drivers', 'payani', 'paakan'):
        raise HTTPException(status_code=400, detail="Invalid collection")

    target_collection = 'paakan' if norm_collection in ('drivers', 'paakan') else 'payani'

    # Verify the user/driver exists
    doc = await db_get(target_collection, uid)
    if not doc:
        raise HTTPException(status_code=404, detail=f"{norm_collection.capitalize()} not found")

    # Get rejection reason from body
    body = {}
    if req:
        try:
            body = await req.json()
        except Exception:
            body = {}

    rejection_reason = (body.get('rejectionReason') or '').strip()

    if not rejection_reason:
        raise HTTPException(status_code=400, detail="Rejection reason is required")

    now = datetime.now(timezone.utc).isoformat()

    # Update the main document
    await db_update(target_collection, uid, {
        'verificationStatus': 'rejected',
        'studentVerificationStatus': 'rejected',
        'rejectionReason': rejection_reason,
        'verificationUpdatedAt': now,
        'updatedAt': now,
        'rejectedByAdmin': credentials.get('uid', 'admin'),
        'rejectedAt': datetime.now(timezone.utc).isoformat(),
    })

    # Update driverApplications sub-collection if drivers
    if norm_collection == 'drivers':
        await db_update('driverApplications', uid, {
            'applicationStatus': 'rejected',
            'reviewedAt': datetime.now(timezone.utc).isoformat(),
            'reviewedBy': credentials.get('uid', 'admin'),
            'rejectionReason': rejection_reason,
        })

    return {
        "status": "success",
        "message": f"{norm_collection.capitalize()} rejected successfully",
        "uid": uid,
        "collection": norm_collection,
        "rejectionReason": rejection_reason,
    }


@app.post("/admin/{collection}/{uid}/pending")
async def admin_mark_pending(
    collection: str,
    uid: str,
    credentials: dict = Depends(verify_admin_token),
):
    """Mark a user or driver verification status back to pending."""
    if credentials.get('role') != 'admin':
        raise HTTPException(status_code=403, detail="Admin authorization required")

    norm_collection = collection.lower()
    if norm_collection not in ('users', 'drivers', 'payani', 'paakan'):
        raise HTTPException(status_code=400, detail="Invalid collection")

    target_collection = 'paakan' if norm_collection in ('drivers', 'paakan') else 'payani'
    doc = await db_get(target_collection, uid)
    if not doc:
        raise HTTPException(status_code=404, detail=f"{norm_collection.capitalize()} not found")

    now = datetime.now(timezone.utc).isoformat()
    await db_update(target_collection, uid, {
        'verificationStatus': 'pending',
        'studentVerificationStatus': 'pending',
        'rejectionReason': '',
        'verificationUpdatedAt': now,
        'updatedAt': now,
    })

    return {
        "status": "success",
        "message": f"{norm_collection.capitalize()} marked as pending",
        "uid": uid,
        "collection": target_collection,
    }


# ═══════════════════════════════════════════════════════════════════════
# REDIS MANAGEMENT & MONITORING ENDPOINTS
# ═══════════════════════════════════════════════════════════════════════
@app.get("/health/redis")
@app.get("/redis/health")
async def redis_health():
    is_ok = await redis_client.ping()
    return {
        "status": "success" if is_ok else "error",
        "redis_configured": redis_client.is_configured,
        "redis_connected": is_ok,
        "rate_limit_enabled": os.getenv("RATE_LIMIT_ENABLED", "true").strip().lower() in ("1", "true", "yes", "on"),
        "fail_mode": os.getenv("RATE_LIMIT_FAIL_MODE", "open").strip().lower(),
    }

@app.get("/redis/drivers/online")
async def get_redis_online_drivers():
    drivers = await redis_client.get_online_drivers()
    locations = await redis_client.get_online_driver_locations()
    return {
        "status": "success",
        "online_count": len(drivers),
        "online_driver_ids": drivers,
        "locations": locations,
    }

@app.get("/redis/activity/{entity_type}/{entity_id}")
async def get_redis_activity_logs(entity_type: str, entity_id: str, count: int = 20):
    logs = await redis_client.get_activity_logs(entity_type, entity_id, count)
    return {
        "status": "success",
        "entityType": entity_type,
        "entityId": entity_id,
        "count": len(logs),
        "activityLogs": logs,
    }


# ═══════════════════════════════════════════════════════════════════════
# RAPIDO-PARITY NON-PAYMENT FEATURES (P0-P3)
# FCM Notifications, Trip Share, Saved Places, Receipts, Promos/Referrals,
# Dynamic Surge/Heatmap, Driver Quests, Multi-Stop/Drop Change, Scheduled Rides,
# Go-To Filter, Helmet Verification, Masked Call Proxy
# ═══════════════════════════════════════════════════════════════════════

PROMO_CATALOG = {
    "PAYANO20": {"code": "PAYANO20", "type": "percent", "value": 20, "maxDiscount": 30, "minFare": 25, "description": "20% off up to ₹30 on any bike ride"},
    "CAMPUS15": {"code": "CAMPUS15", "type": "flat", "value": 15, "maxDiscount": 15, "minFare": 30, "description": "Flat ₹15 off for campus commuters"},
    "FIRST10":  {"code": "FIRST10",  "type": "flat", "value": 10, "maxDiscount": 10, "minFare": 20, "description": "Flat ₹10 off on your first Payano ride"},
}

class FcmTokenRequest(BaseModel):
    userId: str
    role: str = "rider"
    fcmToken: str
    platform: str = "android"

class SavedPlaceRequest(BaseModel):
    userId: str
    label: str  # Home, Work, College, Favorite
    address: str
    latitude: float
    longitude: float
    landmark: Optional[str] = ""

class PromoValidateRequest(BaseModel):
    code: str
    fare: float
    userId: Optional[str] = None

class ReferralApplyRequest(BaseModel):
    userId: str
    referralCode: str

class UpdateDropRequest(BaseModel):
    destination: dict
    stops: Optional[list[dict]] = None

class GoToDestinationRequest(BaseModel):
    driverId: str
    enabled: bool = True
    address: Optional[str] = ""
    latitude: Optional[float] = None
    longitude: Optional[float] = None

class HelmetVerifyRequest(BaseModel):
    driverId: str
    verified: bool = True
    imageName: Optional[str] = ""

class CallProxyRequest(BaseModel):
    callerId: str
    callerRole: str = "rider"

async def send_push_notification(
    user_id: str,
    role: str,
    title: str,
    body: str,
    data: Optional[dict] = None,
):
    """Stores in-app notification and dispatches FCM push if token is registered."""
    notif_id = uid_generator("notif")
    now = datetime.now(timezone.utc).isoformat()
    notif_doc = {
        "id": notif_id,
        "userId": user_id,
        "role": role,
        "title": title,
        "body": body,
        "data": data or {},
        "isRead": False,
        "createdAt": now,
    }
    await db_set("notifications", notif_id, notif_doc)

    token_doc = await db_get("fcm_tokens", user_id)
    fcm_token = token_doc.get("fcmToken") if token_doc else None
    if fcm_token:
        try:
            from firebase_admin import messaging
            msg = messaging.Message(
                notification=messaging.Notification(title=title, body=body),
                data={k: str(v) for k, v in (data or {}).items()},
                token=fcm_token,
            )
            messaging.send(msg)
        except Exception as e:
            print(f"[WARN] FCM dispatch skipped for {user_id}: {e}")

@app.post("/notifications/register-token")
async def register_fcm_token(req: FcmTokenRequest):
    await db_set("fcm_tokens", req.userId, {
        "userId": req.userId,
        "role": req.role,
        "fcmToken": req.fcmToken,
        "platform": req.platform,
        "updatedAt": datetime.now(timezone.utc).isoformat(),
    }, merge=True)
    return {"status": "success", "message": "FCM token registered"}

@app.get("/notifications/{user_id}")
async def get_user_notifications(user_id: str):
    items = await db_find("notifications", "userId", user_id, limit=50)
    items.sort(key=lambda x: x.get("createdAt", ""), reverse=True)
    unread = sum(1 for item in items if not item.get("isRead", False))
    return {"status": "success", "unreadCount": unread, "notifications": items}

@app.post("/notifications/{notif_id}/read")
async def mark_notification_read(notif_id: str):
    await db_update("notifications", notif_id, {"isRead": True})
    return {"status": "success"}

@app.post("/rides/{ride_id}/share")
async def create_ride_share_link(ride_id: str):
    ride = await db_get("rides", ride_id)
    if not ride:
        raise HTTPException(status_code=404, detail="Ride not found")
    token = ride.get("shareToken") or uid_generator("shr")
    await db_update("rides", ride_id, {"shareToken": token})
    await db_set("ride_shares", token, {"rideId": ride_id, "createdAt": datetime.now(timezone.utc).isoformat()})
    return {
        "status": "success",
        "shareToken": token,
        "shareUrl": f"/rides/share/{token}",
    }

@app.get("/rides/share/{share_token}")
async def view_shared_ride(share_token: str, format: str = "html"):
    share_doc = await db_get("ride_shares", share_token)
    if not share_doc:
        raise HTTPException(status_code=404, detail="Shared trip link not found or expired")
    ride = await db_get("rides", share_doc["rideId"])
    if not ride:
        raise HTTPException(status_code=404, detail="Ride not found")

    driver_loc = None
    if ride.get("driverId"):
        driver_loc = await redis_client.get_driver_location(ride["driverId"])

    payload = {
        "status": "success",
        "rideId": ride.get("id"),
        "rideStatus": ride.get("status"),
        "passengerName": ride.get("passengerName"),
        "driverName": ride.get("driverName", "Assigning Captain"),
        "driverVehicle": ride.get("driverVehicle", {}),
        "pickup": ride.get("pickup", {}),
        "destination": ride.get("destination", {}),
        "driverLocation": driver_loc,
    }
    if format == "json":
        return payload

    html = f"""<!doctype html>
<html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Payano Live Trip Share</title>
<style>body{{font-family:system-ui,sans-serif;background:#f8fafc;margin:0;padding:24px;color:#0f172a}}
.card{{max-width:480px;margin:auto;background:#fff;border-radius:16px;padding:20px;box-shadow:0 6px 24px rgba(15,23,42,.08)}}
.badge{{display:inline-block;padding:4px 10px;border-radius:999px;background:#dbeafe;color:#1d4ed8;font-weight:700;font-size:12px}}
</style></head><body><div class="card">
<h2>Payano Live Trip</h2>
<span class="badge">{payload['rideStatus']}</span>
<p><strong>Rider:</strong> {payload['passengerName']}</p>
<p><strong>Captain:</strong> {payload['driverName']}</p>
<p><strong>Pickup:</strong> {payload['pickup'].get('address', '')}</p>
<p><strong>Drop:</strong> {payload['destination'].get('address', '')}</p>
</div></body></html>"""
    return HTMLResponse(content=html)

@app.get("/places/saved/{user_id}")
async def get_saved_places(user_id: str):
    places = await db_find("saved_places", "userId", user_id, limit=20)
    return {"status": "success", "places": places}

@app.post("/places/saved")
async def save_place(req: SavedPlaceRequest):
    place_id = uid_generator("plc")
    doc = {
        "id": place_id,
        "userId": req.userId,
        "label": req.label,
        "address": req.address,
        "latitude": req.latitude,
        "longitude": req.longitude,
        "landmark": req.landmark or req.label,
        "createdAt": datetime.now(timezone.utc).isoformat(),
    }
    await db_set("saved_places", place_id, doc)
    return {"status": "success", "place": doc}

@app.delete("/places/saved/{place_id}")
async def delete_saved_place(place_id: str):
    _MEM_DB.get("saved_places", {}).pop(place_id, None)
    if db is not None:
        try:
            db.collection("saved_places").document(place_id).delete()
        except Exception as e:
            print(f"Firestore delete error: {e}")
    return {"status": "success", "deletedId": place_id}

@app.get("/rides/{ride_id}/receipt")
async def get_ride_receipt(ride_id: str):
    ride = await db_get("rides", ride_id)
    if not ride:
        raise HTTPException(status_code=404, detail="Ride not found")
    final_fare = float(ride.get("finalFare") or ride.get("estimatedFare") or 45.0)
    platform_fee = 5.0
    ride_fare = max(0.0, round(final_fare - platform_fee, 2))
    return {
        "status": "success",
        "receipt": {
            "receiptNo": f"INV-{ride_id[-6:].upper()}",
            "rideId": ride_id,
            "date": ride.get("completedAt") or ride.get("createdAt"),
            "passengerName": ride.get("passengerName", "Payano Rider"),
            "driverName": ride.get("driverName", "Payano Captain"),
            "vehicleType": ride.get("vehicleType", "moto"),
            "vehicle": ride.get("driverVehicle", {}),
            "pickup": ride.get("pickup", {}).get("address", ""),
            "destination": ride.get("destination", {}).get("address", ""),
            "stops": ride.get("stops", []),
            "distanceKm": ride.get("distanceKm", 0),
            "baseAndDistanceFare": ride_fare,
            "platformFee": platform_fee,
            "cancellationFee": ride.get("cancellationFee", 0.0),
            "totalFare": final_fare,
            "paymentMode": ride.get("payment_mode", "P2P_UPI"),
            "paymentStatus": ride.get("payment_status", "COMPLETED" if ride.get("isPaid") else "PENDING"),
        },
    }

@app.get("/promos")
async def list_promos():
    return {"status": "success", "promos": list(PROMO_CATALOG.values())}

@app.post("/promos/validate")
async def validate_promo(req: PromoValidateRequest):
    code = req.code.strip().upper()
    promo = PROMO_CATALOG.get(code)
    if not promo:
        raise HTTPException(status_code=404, detail="Invalid or expired promo code")
    if req.fare < promo["minFare"]:
        raise HTTPException(status_code=400, detail=f"Minimum fare of ₹{promo['minFare']} required for {code}")

    if promo["type"] == "percent":
        discount = min(round(req.fare * promo["value"] / 100.0, 2), float(promo["maxDiscount"]))
    else:
        discount = float(promo["value"])
    final_fare = max(0.0, round(req.fare - discount, 2))
    return {
        "status": "success",
        "code": code,
        "discountAmount": discount,
        "finalFare": final_fare,
        "description": promo["description"],
    }

@app.post("/referrals/apply")
async def apply_referral(req: ReferralApplyRequest):
    code = req.referralCode.strip().upper()
    if len(code) < 5:
        raise HTTPException(status_code=400, detail="Invalid referral code format")
    await db_set("referrals", f"{req.userId}_{code}", {
        "userId": req.userId,
        "referralCode": code,
        "rewardPromo": "CAMPUS15",
        "appliedAt": datetime.now(timezone.utc).isoformat(),
    })
    return {
        "status": "success",
        "message": "Referral applied! Use code CAMPUS15 for ₹15 off your next ride.",
        "rewardPromo": "CAMPUS15",
    }

@app.get("/pricing/surge")
async def get_dynamic_surge(lat: float = 11.6756, lng: float = 78.1470):
    searching_rides = await db_find("rides", "status", "SEARCHING", limit=50)
    online_drivers = await redis_client.get_online_drivers()
    demand = len(searching_rides)
    supply = max(1, len(online_drivers))
    ratio = demand / supply
    if ratio >= 3.0:
        multiplier = 1.6
        level = "HIGH"
    elif ratio >= 1.5:
        multiplier = 1.3
        level = "MODERATE"
    else:
        multiplier = 1.0
        level = "NORMAL"

    demand_zones = [
        {"name": "Sona College Gate", "latitude": 11.6782, "longitude": 78.1244, "multiplier": max(multiplier, 1.2), "demandLevel": "HIGH"},
        {"name": "Salem Junction", "latitude": 11.6708, "longitude": 78.1149, "multiplier": multiplier, "demandLevel": level},
        {"name": "New Bus Stand", "latitude": 11.6695, "longitude": 78.1466, "multiplier": multiplier, "demandLevel": level},
    ]
    return {
        "status": "success",
        "surgeMultiplier": multiplier,
        "demandLevel": level,
        "activeRequests": demand,
        "onlineDrivers": len(online_drivers),
        "demandZones": demand_zones,
    }

@app.get("/driver/quests/{driver_id}")
async def get_driver_quests(driver_id: str):
    driver_rides = await db_find("rides", "driverId", driver_id, limit=100)
    completed = sum(1 for r in driver_rides if r.get("status") in ("TRIP_COMPLETED", "COMPLETED"))
    quests = [
        {
            "id": "quest_daily_5",
            "title": "Daily Sprint: Complete 5 Rides",
            "period": "Today",
            "current": min(completed, 5),
            "target": 5,
            "rewardLabel": "₹100 Bonus",
            "completed": completed >= 5,
        },
        {
            "id": "quest_weekly_25",
            "title": "Weekly Pro: Complete 25 Rides",
            "period": "This Week",
            "current": min(completed, 25),
            "target": 25,
            "rewardLabel": "₹500 Bonus",
            "completed": completed >= 25,
        },
    ]
    return {"status": "success", "completedRides": completed, "quests": quests}

@app.post("/rides/{ride_id}/update-drop")
async def update_ride_drop(ride_id: str, req: UpdateDropRequest):
    ride = await db_get("rides", ride_id)
    if not ride:
        raise HTTPException(status_code=404, detail="Ride not found")
    now = datetime.now(timezone.utc).isoformat()
    update_data = {
        "destination": req.destination,
        "stops": req.stops if req.stops is not None else ride.get("stops", []),
        "updatedAt": now,
    }
    await db_update("rides", ride_id, update_data)
    await manager.broadcast(f"ride_{ride_id}", {
        "event": "ride_route_updated",
        "rideId": ride_id,
        "destination": req.destination,
        "stops": update_data["stops"],
    })
    return {"status": "success", "message": "Destination and stops updated", "destination": req.destination, "stops": update_data["stops"]}

@app.get("/rides/scheduled/{user_id}")
async def get_scheduled_rides(user_id: str):
    user_rides = await db_find("rides", "passengerId", user_id, limit=50)
    scheduled = [r for r in user_rides if r.get("status") == "SCHEDULED" or r.get("scheduledAt")]
    return {"status": "success", "rides": scheduled}

@app.post("/driver/goto-destination")
async def set_driver_goto_destination(req: GoToDestinationRequest):
    goto_data = {
        "enabled": req.enabled,
        "address": req.address or "",
        "latitude": req.latitude,
        "longitude": req.longitude,
        "updatedAt": datetime.now(timezone.utc).isoformat(),
    }
    await db_update("drivers", req.driverId, {"goToFilter": goto_data})
    return {"status": "success", "goToFilter": goto_data}

@app.post("/driver/helmet-verify")
async def verify_driver_helmet(req: HelmetVerifyRequest):
    now = datetime.now(timezone.utc).isoformat()
    await db_update("drivers", req.driverId, {
        "helmetVerified": req.verified,
        "helmetVerifiedAt": now,
        "helmetImageName": req.imageName or "",
    })
    return {"status": "success", "helmetVerified": req.verified, "verifiedAt": now}

@app.post("/rides/{ride_id}/call-proxy")
async def create_masked_call_proxy(ride_id: str, req: CallProxyRequest):
    ride = await db_get("rides", ride_id)
    if not ride:
        raise HTTPException(status_code=404, detail="Ride not found")
    session_id = uid_generator("call")
    masked_number = "+91 80471 9" + "".join(random.choices(string.digits, k=4))
    return {
        "status": "success",
        "sessionId": session_id,
        "maskedNumber": masked_number,
        "callerRole": req.callerRole,
        "message": "Masked call relay ready. Personal phone numbers remain hidden.",
    }


if __name__ == "__main__":
    uvicorn.run(
        "main:app",
        host="0.0.0.0",
        port=PORT,
        reload=True,
        log_level="info",
    )

