"""
Upstash Blob Storage Service & Verification Endpoints for Payano.

Folder structure (private bucket, user-scoped):
  - payani/{user_id}/{doc_type}_{timestamp}.{ext}   (Rider)
  - paagan/{user_id}/{doc_type}_{timestamp}.{ext}   (Driver)
"""

import os
import re
import time
from datetime import datetime, timedelta, timezone
from typing import Any, Dict, List, Optional

from fastapi import APIRouter, File, Form, HTTPException, Query, UploadFile, status
from upstash_blob import AsyncBucket  # type: ignore

# ─── Constants & Validation Rules ─────────────────────────────────────────────

ALLOWED_ROLES = {"payani", "paagan", "paakan", "rider", "driver"}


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
    """Return primary Firestore collection ('users' for payani, 'drivers' for paakan)."""
    return "users" if norm_role == "payani" else "drivers"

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
    now_iso = datetime.now(timezone.utc).isoformat()

    signed_url = await blob_service.get_signed_view_url(meta["key"], expires_in_seconds=3600)

    try:
        from main import db_set
        ok_primary = await db_set(
            primary_col,
            safe_uid,
            {
                "profileImageKey": meta["key"],
                "profileImageUpdatedAt": now_iso,
                "updatedAt": now_iso,
            },
            merge=True,
        )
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
