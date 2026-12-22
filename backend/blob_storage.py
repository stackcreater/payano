"""
Upstash Blob Storage Service & Verification Endpoints for Payano.

Folder structure (private bucket, user-scoped):
  - payani/{user_id}/{doc_type}_{timestamp}.{ext}   (Rider)
  - paagan/{user_id}/{doc_type}_{timestamp}.{ext}   (Driver)
"""

import os
import re
import time
import uuid
from collections import defaultdict, deque
from datetime import datetime, timedelta, timezone
from typing import Any, Deque, Dict, List, Optional

from fastapi import APIRouter, Depends, File, Form, HTTPException, Query, Request, UploadFile, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from pydantic import BaseModel
from upstash_blob import AsyncBucket  # type: ignore

# ─── Constants & Validation Rules ─────────────────────────────────────────────

ALLOWED_ROLES = {"payani", "paagan", "paakan", "rider", "driver", "passengers", "drivers"}
ALLOWED_PASSENGER_DOC_TYPES = {"id_front", "id_back"}
ALLOWED_DRIVER_DOC_TYPES = {"photo", "aadhaar", "license", "vehicle_rc", "insurance"}
_bearer_scheme = HTTPBearer(auto_error=False)
_RATE_LIMIT_BUCKETS: Dict[str, Deque[float]] = defaultdict(deque)


def _rate_limit_check(key: str, max_calls: int = 30, window_seconds: int = 60) -> None:
    """Simple sliding-window rate limiter per authenticated user and action."""
    now = time.monotonic()
    bucket = _RATE_LIMIT_BUCKETS[key]
    while bucket and (now - bucket[0]) > window_seconds:
        bucket.popleft()
    if len(bucket) >= max_calls:
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail="Too many requests. Please wait a moment and try again.",
        )
    bucket.append(now)


async def verify_authenticated_user(
    credentials: Optional[HTTPAuthorizationCredentials] = Depends(_bearer_scheme),
) -> Dict[str, Any]:
    """Verify Payano JWT or Firebase ID token and derive uid/role strictly from the token."""
    if not credentials or not credentials.credentials:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Authentication token missing. Please log in again.",
        )
    token = credentials.credentials.strip()
    if token.startswith("payano_jwt_"):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Session was created offline without a server token. Please log out and log in again.",
        )

    # 1. Try Payano FastAPI JWT
    try:
        from main import decode_token
        payload = decode_token(token)
        uid = str(payload.get("uid") or payload.get("sub") or "").strip()
        if uid:
            return {
                "uid": uid,
                "role": str(payload.get("role") or "rider").lower(),
                "email": payload.get("email", ""),
            }
    except HTTPException:
        pass
    except Exception:
        pass

    # 2. Try Firebase ID Token via Firebase Admin SDK
    try:
        from firebase_admin import auth as fb_auth  # type: ignore
        decoded = fb_auth.verify_id_token(token)
        uid = str(decoded.get("uid") or decoded.get("user_id") or "").strip()
        if uid:
            return {
                "uid": uid,
                "role": str(decoded.get("role") or "rider").lower(),
                "email": decoded.get("email", ""),
            }
    except Exception:
        pass

    raise HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail="Invalid or expired authentication token. Please log out and log in again.",
    )


def normalize_role(role: str) -> str:
    """Normalize role to blob folder ('payani' or 'paagan') and reject invalid roles."""
    normalized = (role or "").strip().lower()
    if normalized in ("payani", "rider"):
        return "payani"
    if normalized in ("paagan", "paakan", "driver"):
        return "paagan"
    raise HTTPException(
        status_code=status.HTTP_400_BAD_REQUEST,
        detail="Invalid role. Must be 'payani' (Rider) or 'paakan' (Driver).",
    )


def firestore_collection_for_role(norm_role: str) -> str:
    """Return primary Firestore collection ('payani' for riders, 'paakan' for drivers)."""
    return "payani" if norm_role == "payani" else "paakan"


def role_specific_collection(norm_role: str) -> str:
    """Return dedicated role collection ('payani' for riders, 'paakan' for drivers)."""
    return "payani" if norm_role == "payani" else "paakan"

ALLOWED_CONTENT_TYPES: Dict[str, str] = {
    "image/jpeg": "jpg",
    "image/jpg": "jpg",
    "image/png": "png",
    "application/pdf": "pdf",
}

EXT_TO_CONTENT_TYPE: Dict[str, str] = {
    "jpg": "image/jpeg",
    "jpeg": "image/jpeg",
    "png": "image/png",
    "pdf": "application/pdf",
}

MAX_FILE_SIZE_BYTES = 5 * 1024 * 1024  # 5 MB per file
DEFAULT_SIGNED_URL_TTL_SECONDS = 900   # 15 minutes
_SAFE_SEGMENT_RE = re.compile(r"^[a-zA-Z0-9._-]+$")


# ─── Validation Helpers ───────────────────────────────────────────────────────

def sanitize_segment(value: str, field_name: str) -> str:
    """Ensure path segments cannot perform directory traversal."""
    cleaned = (value or "").strip()
    if not cleaned or ".." in cleaned or not _SAFE_SEGMENT_RE.match(cleaned):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=f"Invalid {field_name}. Use only letters, numbers, '.', '_', or '-'.",
        )
    return cleaned


def validate_object_key(key: str) -> str:
    """Ensure a stored blob key belongs to payani/ or paagan/ and is path-safe."""
    cleaned = (key or "").strip().lstrip("/")
    if not cleaned or ".." in cleaned:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Invalid document key.",
        )
    parts = cleaned.split("/")
    if len(parts) < 3 or parts[0] not in ALLOWED_ROLES:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Document key must be scoped under 'payani/{user_id}/...' or 'paagan/{user_id}/...'.",
        )
    return cleaned


async def validate_and_read_upload(upload: UploadFile) -> tuple[bytes, str, str]:
    """Validate MIME type / extension and enforce the 5 MB file size limit."""
    raw_ct = (upload.content_type or "").split(";")[0].strip().lower()
    filename = upload.filename or ""
    ext_from_name = filename.rsplit(".", 1)[-1].lower() if "." in filename else ""

    if raw_ct in ALLOWED_CONTENT_TYPES:
        ext = ALLOWED_CONTENT_TYPES[raw_ct]
        content_type = "image/jpeg" if raw_ct == "image/jpg" else raw_ct
    elif raw_ct in ("", "application/octet-stream") and ext_from_name in EXT_TO_CONTENT_TYPE:
        ext = "jpg" if ext_from_name == "jpeg" else ext_from_name
        content_type = EXT_TO_CONTENT_TYPE[ext_from_name]
    else:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=f"Unsupported file type '{raw_ct or ext_from_name}'. Allowed: JPG, PNG, PDF.",
        )

    content = await upload.read()
    if not content:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=f"Uploaded file '{filename or 'file'}' is empty.",
        )
    if len(content) > MAX_FILE_SIZE_BYTES:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=f"File '{filename or 'file'}' exceeds the 5 MB limit.",
        )

    return content, content_type, ext


def build_object_key(role: str, user_id: str, doc_type: str, ext: str) -> str:
    """Build user-scoped object path: {role}/{user_id}/{doc_type}_{timestamp}.{ext}."""
    ts = int(time.time() * 1000)
    return f"{role}/{user_id}/{doc_type}_{ts}.{ext}"


def build_organized_object_key(folder_prefix: str, user_id: str, doc_type: str, ext: str) -> tuple[str, str]:
    """Build logical path: {passengers|drivers}/{userId}/documents/{docType}/{uniqueFileName}."""
    unique_id = uuid.uuid4().hex[:12]
    ts = int(time.time() * 1000)
    unique_filename = f"{doc_type}_{ts}_{unique_id}.{ext}"
    object_key = f"{folder_prefix}/{user_id}/documents/{doc_type}/{unique_filename}"
    return object_key, unique_filename


# ─── Upstash Blob Async Service ───────────────────────────────────────────────

class UpstashBlobService:
    """Reusable async service wrapping upstash_blob.AsyncBucket.from_env()."""

    @staticmethod
    def _ensure_token_configured() -> None:
        if not os.getenv("UPSTASH_BLOB_TOKEN"):
            raise HTTPException(
                status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
                detail="UPSTASH_BLOB_TOKEN is not configured on the server.",
            )

    @staticmethod
    def _extract_url(signed_result: Any) -> str:
        url = getattr(signed_result, "url", None) or (
            signed_result if isinstance(signed_result, str) else None
        )
        if not url:
            raise RuntimeError("Empty signed URL returned by Upstash Blob.")
        return url

    async def upload_document_at_key(
        self,
        object_key: str,
        filename: str,
        upload: UploadFile,
    ) -> Dict[str, Any]:
        """Upload validated file bytes to Upstash Blob at a pre-validated organized key."""
        self._ensure_token_configured()
        content, content_type, ext = await validate_and_read_upload(upload)
        try:
            async with AsyncBucket.from_env() as bucket:
                put_res = await bucket.put(
                    object_key,
                    content,
                    content_type=content_type,
                )
            return {
                "key": object_key,
                "filename": filename,
                "original_filename": upload.filename or filename,
                "content_type": content_type,
                "size_bytes": len(content),
                "etag": getattr(put_res, "etag", None),
                "uploaded_at": datetime.now(timezone.utc).isoformat(),
                "ext": ext,
            }
        except HTTPException:
            raise
        except Exception as e:
            raise HTTPException(
                status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
                detail=f"Failed to upload document to Upstash Blob: {e}",
            )

    async def verify_blob_exists(self, key: str) -> bool:
        """Confirm that a document blob actually exists in Upstash Blob Storage."""
        self._ensure_token_configured()
        safe_key = validate_object_key(key)
        try:
            async with AsyncBucket.from_env() as bucket:
                page = await bucket.list(prefix=safe_key, limit=5)
                blobs = getattr(page, "blobs", []) or []
                return any(
                    (getattr(b, "path", None) or getattr(b, "pathname", None)) == safe_key
                    for b in blobs
                )
        except Exception as e:
            raise HTTPException(
                status_code=status.HTTP_502_BAD_GATEWAY,
                detail=f"Could not verify Upstash Blob storage: {e}",
            )

    async def upload_document(
        self,
        role: str,
        user_id: str,
        doc_type: str,
        upload: UploadFile,
    ) -> Dict[str, Any]:
        self._ensure_token_configured()
        norm_role = normalize_role(role)
        safe_uid = sanitize_segment(user_id, "user_id")
        safe_doc = sanitize_segment(doc_type, "doc_type").lower()

        content, content_type, ext = await validate_and_read_upload(upload)
        object_key = build_object_key(norm_role, safe_uid, safe_doc, ext)

        try:
            async with AsyncBucket.from_env() as bucket:
                put_res = await bucket.put(
                    object_key,
                    content,
                    content_type=content_type,
                )
            return {
                "key": object_key,
                "role": norm_role,
                "user_id": safe_uid,
                "doc_type": safe_doc,
                "filename": upload.filename or f"{safe_doc}.{ext}",
                "content_type": content_type,
                "size_bytes": len(content),
                "etag": getattr(put_res, "etag", None),
                "uploaded_at": datetime.now(timezone.utc).isoformat(),
            }
        except HTTPException:
            raise
        except Exception as e:
            raise HTTPException(
                status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
                detail=f"Failed to upload document to Upstash Blob: {e}",
            )

    async def get_signed_view_url(
        self,
        key: str,
        expires_in_seconds: int = DEFAULT_SIGNED_URL_TTL_SECONDS,
    ) -> str:
        self._ensure_token_configured()
        safe_key = validate_object_key(key)
        ttl = max(60, min(int(expires_in_seconds), 3600))

        try:
            async with AsyncBucket.from_env() as bucket:
                # Check existence under exact key prefix before signing
                page = await bucket.list(prefix=safe_key, limit=5)
                blobs = getattr(page, "blobs", []) or []
                if not any((getattr(b, "path", None) or getattr(b, "pathname", None)) == safe_key for b in blobs):
                    raise HTTPException(
                        status_code=status.HTTP_404_NOT_FOUND,
                        detail=f"Document not found for key '{safe_key}'.",
                    )

                signed_res = await bucket.signed_read_url(
                    safe_key,
                    expires_in=timedelta(seconds=ttl),
                )
                return self._extract_url(signed_res)
        except HTTPException:
            raise
        except Exception as e:
            raise HTTPException(
                status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
                detail=f"Failed to generate signed URL: {e}",
            )

    async def list_user_documents(
        self,
        role: str,
        user_id: str,
        limit: int = 50,
    ) -> List[Dict[str, Any]]:
        self._ensure_token_configured()
        norm_role = normalize_role(role)
        safe_uid = sanitize_segment(user_id, "user_id")
        prefix = f"{norm_role}/{safe_uid}/"

        try:
            async with AsyncBucket.from_env() as bucket:
                page = await bucket.list(prefix=prefix, limit=min(max(limit, 1), 100))
                blobs = getattr(page, "blobs", []) or []
                return [
                    {
                        "key": getattr(b, "path", None) or getattr(b, "pathname", ""),
                        "size_bytes": getattr(b, "size", None),
                        "uploaded_at": str(getattr(b, "uploaded_at", "")),
                    }
                    for b in blobs
                ]
        except HTTPException:
            raise
        except Exception as e:
            raise HTTPException(
                status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
                detail=f"Failed to list user documents: {e}",
            )

    async def replace_document(
        self,
        role: str,
        user_id: str,
        doc_type: str,
        upload: UploadFile,
        old_key: Optional[str] = None,
    ) -> Dict[str, Any]:
        new_doc = await self.upload_document(role, user_id, doc_type, upload)

        if old_key and old_key.strip():
            safe_old = validate_object_key(old_key)
            expected_prefix = f"{new_doc['role']}/{new_doc['user_id']}/"
            if not safe_old.startswith(expected_prefix):
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="old_key does not belong to this user/role.",
                )
            try:
                async with AsyncBucket.from_env() as bucket:
                    await bucket.delete(safe_old)
            except Exception:
                # Non-fatal if old object was already removed
                pass

        return new_doc

    async def delete_document(self, key: str) -> None:
        self._ensure_token_configured()
        safe_key = validate_object_key(key)
        try:
            async with AsyncBucket.from_env() as bucket:
                page = await bucket.list(prefix=safe_key, limit=5)
                blobs = getattr(page, "blobs", []) or []
                if not any((getattr(b, "path", None) or getattr(b, "pathname", None)) == safe_key for b in blobs):
                    raise HTTPException(
                        status_code=status.HTTP_404_NOT_FOUND,
                        detail=f"Document not found for key '{safe_key}'.",
                    )
                await bucket.delete(safe_key)
        except HTTPException:
            raise
        except Exception as e:
            raise HTTPException(
                status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
                detail=f"Failed to delete document: {e}",
            )

    async def delete_user_documents(self, role: str, user_id: str) -> int:
        self._ensure_token_configured()
        norm_role = normalize_role(role)
        safe_uid = sanitize_segment(user_id, "user_id")
        prefix = f"{norm_role}/{safe_uid}/"
        try:
            async with AsyncBucket.from_env() as bucket:
                page = await bucket.list(prefix=prefix, limit=100)
                blobs = getattr(page, "blobs", []) or []
                if not blobs:
                    return 0
                await bucket.delete(prefix=prefix, all=True)
                return len(blobs)
        except HTTPException:
            raise
        except Exception as e:
            raise HTTPException(
                status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
                detail=f"Failed to delete user documents: {e}",
            )


blob_service = UpstashBlobService()
blob_router = APIRouter(prefix="/verifications", tags=["Verification Documents"])


# ─── FastAPI Routes ───────────────────────────────────────────────────────────

@blob_router.post("/register-upload")
async def register_upload_documents(
    role: str = Form(..., description="'payani' (Rider) or 'paakan' (Driver)"),
    user_id: str = Form(...),
    doc_type: str = Form(..., description="e.g. student_id, driving_license, aadhaar, vehicle_rc"),
    upi_id: Optional[str] = Form(None, description="Mandatory for paakan driver registration"),
    file: Optional[UploadFile] = File(None),
    files: Optional[List[UploadFile]] = File(None),
):
    """Upload verification documents to Upstash Blob and atomically save metadata to Firestore."""
    uploads: List[UploadFile] = []
    if file is not None:
        uploads.append(file)
    if files:
        uploads.extend(files)

    if not uploads:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="At least one file ('file' or 'files') must be provided.",
        )

    uploaded_docs: List[Dict[str, Any]] = []
    for item in uploads:
        meta = await blob_service.upload_document(role, user_id, doc_type, item)
        uploaded_docs.append(meta)

    norm_role = uploaded_docs[0]["role"]
    safe_uid = uploaded_docs[0]["user_id"]
    primary_col = firestore_collection_for_role(norm_role)
    now_iso = datetime.now(timezone.utc).isoformat()

    # Build Firestore metadata (never store raw files/base64, never mark 'verified' on upload)
    firestore_payload: Dict[str, Any] = {
        "uid": safe_uid,
        "role": "driver" if norm_role == "paagan" else "rider",
        "verificationStatus": "pending",
        "updatedAt": now_iso,
    }
    if norm_role == "payani":
        firestore_payload["studentVerificationStatus"] = "pending"

    for idx, doc in enumerate(uploaded_docs):
        field_doc_type = doc["doc_type"] if len(uploaded_docs) == 1 else f"{doc['doc_type']}_{idx + 1}"
        firestore_payload[f"verificationFiles.{field_doc_type}"] = {
            "key": doc["key"],
            "filename": doc["filename"],
            "contentType": doc["content_type"],
            "sizeBytes": doc["size_bytes"],
            "uploadedAt": doc["uploaded_at"],
        }

    if upi_id and upi_id.strip():
        firestore_payload["upiId"] = upi_id.strip()

    try:
        from main import db_set
        ok_primary = await db_set(primary_col, safe_uid, firestore_payload, merge=True)
        if not ok_primary:
            raise RuntimeError(f"Firestore write returned False for {primary_col}/{safe_uid}")
    except Exception as e:
        # Rollback uploaded blobs so no orphan/broken state remains
        for doc in uploaded_docs:
            try:
                await blob_service.delete_document(doc["key"])
            except Exception:
                pass
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail=f"Failed to save verification metadata to Firestore (blob rolled back): {e}",
        )

    return {
        "status": "success",
        "collection": primary_col,
        "role": norm_role,
        "user_id": safe_uid,
        "verificationStatus": "pending",
        "documents": uploaded_docs,
    }


@blob_router.post("/profile-image")
async def upload_profile_image(
    role: str = Form(..., description="'payani' (Rider) or 'paakan' (Driver)"),
    user_id: str = Form(...),
    file: UploadFile = File(...),
):
    """Upload a user's profile image to Upstash Blob and save only its key/details in Firestore."""
    meta = await blob_service.upload_document(role, user_id, "profile_photo", file)
    norm_role = meta["role"]
    safe_uid = meta["user_id"]
    primary_col = firestore_collection_for_role(norm_role)
    role_col = role_specific_collection(norm_role)
    now_iso = datetime.now(timezone.utc).isoformat()

    signed_url = await blob_service.get_signed_view_url(meta["key"], expires_in_seconds=3600)

    profile_payload = {
        "uid": safe_uid,
        "profileImage": signed_url,
        "profileImageKey": meta["key"],
        "profileImageUpdatedAt": now_iso,
        "updatedAt": now_iso,
    }

    try:
        from main import db_set
        ok_primary = await db_set(primary_col, safe_uid, profile_payload, merge=True)
        if not ok_primary:
            raise RuntimeError(f"Firestore write returned False for {primary_col}/{safe_uid}")
    except Exception as e:
        try:
            await blob_service.delete_document(meta["key"])
        except Exception:
            pass
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail=f"Failed to save profile image metadata to Firestore (blob rolled back): {e}",
        )

    return {
        "status": "success",
        "collection": primary_col,
        "role": norm_role,
        "user_id": safe_uid,
        "key": meta["key"],
        "signed_url": signed_url,
        "document": meta,
    }


@blob_router.get("/signed-url")
async def get_document_signed_url(
    key: str = Query(..., description="Stored object key, e.g. payani/usr_1/student_id_123.pdf"),
    expires_in: int = Query(900, ge=60, le=3600, description="URL expiry in seconds (60-3600)"),
):
    """Generate a short-lived signed read URL for a private verification document."""
    signed_url = await blob_service.get_signed_view_url(key, expires_in_seconds=expires_in)
    return {
        "status": "success",
        "key": key,
        "signed_url": signed_url,
        "expires_in": expires_in,
    }


@blob_router.get("/status/{role}/{user_id}")
async def get_verification_status(role: str, user_id: str):
    """Retrieve real verification status and uploaded document metadata from Firestore."""
    norm_role = normalize_role(role)
    safe_uid = sanitize_segment(user_id, "user_id")
    col = firestore_collection_for_role(norm_role)
    from main import db_get
    doc = await db_get(col, safe_uid)
    if not doc:
        return {
            "status": "success",
            "role": norm_role,
            "user_id": safe_uid,
            "verificationStatus": "not_started",
            "studentVerificationStatus": "unverified",
            "verificationFiles": {},
        }
    return {
        "status": "success",
        "role": norm_role,
        "user_id": safe_uid,
        "verificationStatus": doc.get("verificationStatus", "unverified"),
        "studentVerificationStatus": doc.get("studentVerificationStatus", "unverified"),
        "verificationFiles": doc.get("verificationFiles", {}),
    }


@blob_router.get("/{role}/{user_id}")
async def list_user_verification_documents(
    role: str,
    user_id: str,
    limit: int = Query(50, ge=1, le=100),
):
    """List all stored verification document keys for a given role and user_id."""
    norm_role = normalize_role(role)
    safe_uid = sanitize_segment(user_id, "user_id")
    docs = await blob_service.list_user_documents(norm_role, safe_uid, limit=limit)
    return {
        "status": "success",
        "role": norm_role,
        "user_id": safe_uid,
        "count": len(docs),
        "documents": docs,
    }


@blob_router.put("/replace")
async def replace_verification_document(
    role: str = Form(...),
    user_id: str = Form(...),
    doc_type: str = Form(...),
    old_key: Optional[str] = Form(None),
    file: UploadFile = File(...),
):
    """Upload a new document version and optionally delete the previous key."""
    meta = await blob_service.replace_document(role, user_id, doc_type, file, old_key=old_key)
    return {
        "status": "success",
        "replaced_old_key": old_key,
        "document": meta,
    }


@blob_router.delete("/document")
async def delete_verification_document(
    key: str = Query(..., description="Stored object key to delete"),
):
    """Delete a single verification document by its stored key."""
    await blob_service.delete_document(key)
    return {
        "status": "success",
        "deleted_key": key,
    }


@blob_router.delete("/{role}/{user_id}")
async def delete_all_user_documents(role: str, user_id: str):
    """Delete all stored verification documents belonging to a user."""
    deleted_count = await blob_service.delete_user_documents(role, user_id)
    return {
        "status": "success",
        "role": normalize_role(role),
        "user_id": user_id,
        "deleted_count": deleted_count,
    }


# ─── Authenticated Passenger & Driver Document APIs ───────────────────────────

passenger_doc_router = APIRouter(prefix="/api/passenger/documents", tags=["Passenger Documents"])
driver_doc_router = APIRouter(prefix="/api/driver/documents", tags=["Driver Documents"])
documents_router = APIRouter(prefix="/api/documents", tags=["Secure Document Access"])


class DriverSubmitRequest(BaseModel):
    upiId: Optional[str] = None
    vehicleType: Optional[str] = None
    makeModel: Optional[str] = None
    registrationNumber: Optional[str] = None
    color: Optional[str] = None


def _normalize_doc_type(raw_type: str, allowed: set[str], label: str) -> str:
    cleaned = sanitize_segment(raw_type, "document_type").lower()
    aliases = {
        "studentidfront": "id_front",
        "student_id_front": "id_front",
        "studentidback": "id_back",
        "student_id_back": "id_back",
        "vehiclerc": "vehicle_rc",
        "registration_certificate": "vehicle_rc",
        "driving_licence": "license",
        "driving_license": "license",
        "insurance_certificate": "insurance",
    }
    mapped = aliases.get(cleaned, cleaned)
    if mapped not in allowed:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=f"Invalid {label} document_type '{raw_type}'. Allowed: {sorted(allowed)}.",
        )
    return mapped


def _normalize_status_label(raw: Optional[str]) -> str:
    val = (raw or "").strip().lower()
    if val in ("verified", "approved"):
        return "APPROVED"
    if val in ("pending", "submitted", "pending_verification"):
        return "PENDING"
    if val == "rejected":
        return "REJECTED"
    return "NOT_SUBMITTED"


async def _handle_authenticated_upload(
    auth_user: Dict[str, Any],
    folder_prefix: str,
    collection: str,
    doc_type: str,
    file: UploadFile,
) -> Dict[str, Any]:
    uid = sanitize_segment(auth_user["uid"], "user_id")
    _rate_limit_check(f"upload:{uid}", max_calls=30, window_seconds=60)

    # Validate & read upload first so extension matches actual MIME type
    content, content_type, ext = await validate_and_read_upload(file)
    object_key, unique_filename = build_organized_object_key(folder_prefix, uid, doc_type, ext)

    blob_service._ensure_token_configured()
    try:
        async with AsyncBucket.from_env() as bucket:
            await bucket.put(object_key, content, content_type=content_type)
    except HTTPException:
        raise
    except Exception as e:
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail=f"Failed to upload document to Upstash Blob: {e}",
        )

    doc_id = f"doc_{uuid.uuid4().hex[:12]}"
    now_iso = datetime.now(timezone.utc).isoformat()
    doc_metadata = {
        "documentId": doc_id,
        "userId": uid,
        "documentType": doc_type,
        "storageProvider": "upstash_blob",
        "blobUrl": object_key,
        "key": object_key,
        "fileName": unique_filename,
        "mimeType": content_type,
        "fileSize": len(content),
        "uploadStatus": "UPLOADED",
        "verificationStatus": "PENDING",
        "uploadedAt": now_iso,
        "submittedAt": None,
    }

    try:
        from main import db_get, db_set
        existing = await db_get(collection, uid) or {}
        existing_files = dict(existing.get("verificationFiles") or {})
        existing_files[doc_type] = doc_metadata
        payload = {
            "uid": uid,
            "verificationFiles": existing_files,
            "updatedAt": now_iso,
        }
        ok = await db_set(collection, uid, payload, merge=True)
        if not ok:
            raise RuntimeError(f"Firestore write failed for {collection}/{uid}")
    except Exception as e:
        try:
            await blob_service.delete_document(object_key)
        except Exception:
            pass
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail=f"Failed to save document metadata to Firestore: {e}",
        )

    return {
        "status": "success",
        "documentId": doc_id,
        "document": doc_metadata,
    }


@passenger_doc_router.post("/upload")
async def upload_passenger_document(
    document_type: str = Form(..., description="id_front or id_back"),
    file: UploadFile = File(...),
    auth_user: Dict[str, Any] = Depends(verify_authenticated_user),
):
    doc_type = _normalize_doc_type(document_type, ALLOWED_PASSENGER_DOC_TYPES, "passenger")
    return await _handle_authenticated_upload(auth_user, "passengers", "payani", doc_type, file)


@passenger_doc_router.post("/submit")
async def submit_passenger_documents(
    auth_user: Dict[str, Any] = Depends(verify_authenticated_user),
):
    uid = sanitize_segment(auth_user["uid"], "user_id")
    _rate_limit_check(f"submit:{uid}", max_calls=10, window_seconds=60)

    from main import db_get, db_set
    user_doc = await db_get("payani", uid) or {}
    current_status = _normalize_status_label(user_doc.get("studentVerificationStatus"))
    if current_status in ("PENDING", "APPROVED") and user_doc.get("submittedAt"):
        return {
            "status": "success",
            "alreadySubmitted": True,
            "verificationStatus": current_status,
            "submittedAt": user_doc.get("submittedAt"),
            "message": "Documents already submitted.",
        }

    files_map = user_doc.get("verificationFiles") or {}
    for req_doc in ("id_front", "id_back"):
        entry = files_map.get(req_doc)
        if not isinstance(entry, dict) or not entry.get("key"):
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail=f"Missing required document '{req_doc}'. Please upload both front and back IDs.",
            )
        if entry.get("userId") and entry.get("userId") != uid:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Document ownership mismatch.",
            )
        exists = await blob_service.verify_blob_exists(entry["key"])
        if not exists:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail=f"Document '{req_doc}' could not be confirmed in Upstash Blob Storage. Please re-upload.",
            )

    now_iso = datetime.now(timezone.utc).isoformat()
    updated_files = dict(files_map)
    for req_doc in ("id_front", "id_back"):
        entry = dict(updated_files[req_doc])
        entry["submittedAt"] = now_iso
        updated_files[req_doc] = entry

    update_payload: Dict[str, Any] = {
        "uid": uid,
        "studentVerificationStatus": "pending",
        "verificationStatus": "pending",
        "studentIdStatus": "uploaded",
        "rejectionReason": "",
        "submittedAt": now_iso,
        "verificationUpdatedAt": now_iso,
        "updatedAt": now_iso,
        "verificationFiles": updated_files,
    }
    await db_set("payani", uid, update_payload, merge=True)

    return {
        "status": "success",
        "alreadySubmitted": False,
        "verificationStatus": "PENDING",
        "submittedAt": now_iso,
        "message": "Passenger documents submitted for verification.",
    }


@passenger_doc_router.get("/status")
async def get_passenger_documents_status(
    auth_user: Dict[str, Any] = Depends(verify_authenticated_user),
):
    uid = sanitize_segment(auth_user["uid"], "user_id")
    from main import db_get
    doc = await db_get("payani", uid) or {}
    files = doc.get("verificationFiles") or {}
    return {
        "status": "success",
        "userId": uid,
        "verificationStatus": _normalize_status_label(doc.get("studentVerificationStatus") or doc.get("verificationStatus")),
        "rawStatus": doc.get("studentVerificationStatus") or doc.get("verificationStatus") or "not_submitted",
        "rejectionReason": doc.get("rejectionReason", ""),
        "submittedAt": doc.get("submittedAt"),
        "documents": files,
    }


@passenger_doc_router.get("")
async def get_passenger_documents(
    auth_user: Dict[str, Any] = Depends(verify_authenticated_user),
):
    uid = sanitize_segment(auth_user["uid"], "user_id")
    from main import db_get
    doc = await db_get("payani", uid) or {}
    return {
        "status": "success",
        "userId": uid,
        "documents": doc.get("verificationFiles") or {},
    }


@driver_doc_router.post("/upload")
async def upload_driver_document(
    document_type: str = Form(..., description="photo, aadhaar, license, vehicle_rc, or insurance"),
    file: UploadFile = File(...),
    auth_user: Dict[str, Any] = Depends(verify_authenticated_user),
):
    doc_type = _normalize_doc_type(document_type, ALLOWED_DRIVER_DOC_TYPES, "driver")
    return await _handle_authenticated_upload(auth_user, "drivers", "paakan", doc_type, file)


@driver_doc_router.post("/submit")
async def submit_driver_documents(
    req: Optional[DriverSubmitRequest] = None,
    auth_user: Dict[str, Any] = Depends(verify_authenticated_user),
):
    uid = sanitize_segment(auth_user["uid"], "user_id")
    _rate_limit_check(f"submit:{uid}", max_calls=10, window_seconds=60)

    from main import db_get, db_set
    driver_doc = await db_get("paakan", uid) or {}
    current_status = _normalize_status_label(driver_doc.get("verificationStatus"))
    if current_status in ("PENDING", "APPROVED") and driver_doc.get("submittedAt"):
        return {
            "status": "success",
            "alreadySubmitted": True,
            "verificationStatus": current_status,
            "submittedAt": driver_doc.get("submittedAt"),
            "message": "Driver documents already submitted.",
        }

    files_map = driver_doc.get("verificationFiles") or {}
    required = ("photo", "aadhaar", "license", "vehicle_rc")
    for req_doc in required:
        entry = files_map.get(req_doc)
        if not isinstance(entry, dict) or not entry.get("key"):
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail=f"Missing required driver document '{req_doc}'.",
            )
        exists = await blob_service.verify_blob_exists(entry["key"])
        if not exists:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail=f"Driver document '{req_doc}' could not be confirmed in Upstash Blob Storage.",
            )

    now_iso = datetime.now(timezone.utc).isoformat()
    update_payload: Dict[str, Any] = {
        "uid": uid,
        "verificationStatus": "pending",
        "aadhaarStatus": "uploaded",
        "licenseStatus": "uploaded",
        "vehicleRcStatus": "uploaded",
        "photoStatus": "uploaded",
        "rejectionReason": "",
        "submittedAt": now_iso,
        "verificationUpdatedAt": now_iso,
        "updatedAt": now_iso,
    }
    if req and req.upiId and req.upiId.strip():
        update_payload["upiId"] = req.upiId.strip()
        update_payload["upi_id"] = req.upiId.strip()
    await db_set("paakan", uid, update_payload, merge=True)

    return {
        "status": "success",
        "alreadySubmitted": False,
        "verificationStatus": "PENDING",
        "submittedAt": now_iso,
        "message": "Driver documents submitted for verification.",
    }


@driver_doc_router.get("/status")
async def get_driver_documents_status(
    auth_user: Dict[str, Any] = Depends(verify_authenticated_user),
):
    uid = sanitize_segment(auth_user["uid"], "user_id")
    from main import db_get
    doc = await db_get("paakan", uid) or {}
    return {
        "status": "success",
        "userId": uid,
        "verificationStatus": _normalize_status_label(doc.get("verificationStatus")),
        "rawStatus": doc.get("verificationStatus") or "not_submitted",
        "rejectionReason": doc.get("rejectionReason", ""),
        "submittedAt": doc.get("submittedAt"),
        "upiId": doc.get("upiId", ""),
        "documents": doc.get("verificationFiles") or {},
    }


@driver_doc_router.get("")
async def get_driver_documents(
    auth_user: Dict[str, Any] = Depends(verify_authenticated_user),
):
    uid = sanitize_segment(auth_user["uid"], "user_id")
    from main import db_get
    doc = await db_get("paakan", uid) or {}
    return {
        "status": "success",
        "userId": uid,
        "documents": doc.get("verificationFiles") or {},
    }


@documents_router.get("/signed-url")
async def get_secure_signed_url(
    key: str = Query(...),
    expires_in: int = Query(900, ge=60, le=3600),
    auth_user: Dict[str, Any] = Depends(verify_authenticated_user),
):
    """Backend-mediated signed URL access restricted to document owner or admin."""
    safe_key = validate_object_key(key)
    uid = auth_user["uid"]
    is_admin = auth_user.get("role") == "admin"
    allowed_prefixes = (
        f"passengers/{uid}/",
        f"drivers/{uid}/",
        f"payani/{uid}/",
        f"paagan/{uid}/",
    )
    if not is_admin and not safe_key.startswith(allowed_prefixes):
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="You are not authorized to access this document.",
        )
    signed_url = await blob_service.get_signed_view_url(safe_key, expires_in_seconds=expires_in)
    return {
        "status": "success",
        "key": safe_key,
        "signed_url": signed_url,
        "expires_in": expires_in,
    }


@blob_router.post("/api/profile/image")
@documents_router.post("/profile-image")
async def upload_profile_image_v2(
    role: Optional[str] = Form(None),
    user_id: Optional[str] = Form(None),
    file: UploadFile = File(...),
    credentials: Optional[HTTPAuthorizationCredentials] = Depends(_bearer_scheme),
):
    """Authenticated or legacy profile image upload endpoint backed by Upstash Blob."""
    resolved_uid = (user_id or "").strip()
    resolved_role = (role or "payani").strip()
    if credentials and credentials.credentials:
        try:
            auth_user = await verify_authenticated_user(credentials)
            resolved_uid = auth_user["uid"]
            if not role:
                resolved_role = "paakan" if auth_user.get("role") == "driver" else "payani"
        except HTTPException:
            if not resolved_uid:
                raise
    if not resolved_uid:
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="user_id is required.")
    return await upload_profile_image(role=resolved_role, user_id=resolved_uid, file=file)
