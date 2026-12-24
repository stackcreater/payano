import asyncio
import io
import os
from types import SimpleNamespace
from unittest.mock import AsyncMock, MagicMock, patch

from fastapi.testclient import TestClient

os.environ.setdefault("UPSTASH_BLOB_TOKEN", "test_token")

import main as backend_main  # noqa: E402
from main import app, create_token, _MEM_DB  # noqa: E402

client = TestClient(app)


def _make_mock_bucket():
    stored_keys: list[str] = []

    bucket = MagicMock()
    bucket.__aenter__ = AsyncMock(return_value=bucket)
    bucket.__aexit__ = AsyncMock(return_value=False)

    async def _put(key, content, content_type=None):
        stored_keys.append(key)
        return SimpleNamespace(etag="etag-ok")

    async def _list(prefix="", limit=5):
        matches = [
            SimpleNamespace(path=k, size=1024, uploaded_at="2026-12-14T00:00:00Z")
            for k in stored_keys
            if k.startswith(prefix)
        ]
        return SimpleNamespace(blobs=matches[:limit])

    async def _delete(key, **kwargs):
        if key in stored_keys:
            stored_keys.remove(key)
        return None

    bucket.put = AsyncMock(side_effect=_put)
    bucket.list = AsyncMock(side_effect=_list)
    bucket.delete = AsyncMock(side_effect=_delete)
    bucket.signed_read_url = AsyncMock(
        return_value=SimpleNamespace(url="https://blob.upstash.io/signed/doc?sig=xyz")
    )
    bucket._stored_keys = stored_keys
    return bucket


def _auth_header(uid: str, role: str = "rider") -> dict[str, str]:
    token = create_token({"uid": uid, "role": role, "email": f"{uid}@payano.in"})
    return {"Authorization": f"Bearer {token}"}


def test_passenger_full_document_upload_submit_and_persistence():
    _MEM_DB.setdefault("users", {}).pop("pax_1", None)
    bucket = _make_mock_bucket()

    with patch("blob_storage.AsyncBucket.from_env", return_value=bucket):
        # 1. Front ID upload
        r1 = client.post(
            "/api/passenger/documents/upload",
            headers=_auth_header("pax_1", "rider"),
            data={"document_type": "id_front"},
            files={"file": ("front.jpg", io.BytesIO(b"\xff\xd8\xff\xe0jpeg"), "image/jpeg")},
        )
        assert r1.status_code == 200, r1.text
        b1 = r1.json()
        assert b1["document"]["storageProvider"] == "upstash_blob"
        assert b1["document"]["uploadStatus"] == "UPLOADED"
        assert b1["document"]["blobUrl"].startswith("passengers/pax_1/documents/id_front/")

        # 2. Back ID upload
        r2 = client.post(
            "/api/passenger/documents/upload",
            headers=_auth_header("pax_1", "rider"),
            data={"document_type": "id_back"},
            files={"file": ("back.pdf", io.BytesIO(b"%PDF-1.4 back"), "application/pdf")},
        )
        assert r2.status_code == 200, r2.text
        b2 = r2.json()
        assert b2["document"]["blobUrl"].startswith("passengers/pax_1/documents/id_back/")

        # 3. Submit documents
        rsub = client.post(
            "/api/passenger/documents/submit",
            headers=_auth_header("pax_1", "rider"),
        )
        assert rsub.status_code == 200, rsub.text
        assert rsub.json()["verificationStatus"] == "PENDING"
        assert rsub.json()["alreadySubmitted"] is False

        # 4. Duplicate submission prevention
        rdup = client.post(
            "/api/passenger/documents/submit",
            headers=_auth_header("pax_1", "rider"),
        )
        assert rdup.status_code == 200
        assert rdup.json()["alreadySubmitted"] is True

        # 5. Persistence across logout/login (status & documents endpoints)
        rstatus = client.get(
            "/api/passenger/documents/status",
            headers=_auth_header("pax_1", "rider"),
        )
        assert rstatus.status_code == 200
        sbody = rstatus.json()
        assert sbody["verificationStatus"] == "PENDING"
        assert "id_front" in sbody["documents"]
        assert "id_back" in sbody["documents"]

        rdocs = client.get(
            "/api/passenger/documents",
            headers=_auth_header("pax_1", "rider"),
        )
        assert rdocs.status_code == 200
        assert "id_front" in rdocs.json()["documents"]

        # 6. Secure signed URL access for owner vs unauthorized user
        key = sbody["documents"]["id_front"]["key"]
        rsig_ok = client.get(
            "/api/documents/signed-url",
            params={"key": key},
            headers=_auth_header("pax_1", "rider"),
        )
        assert rsig_ok.status_code == 200
        assert rsig_ok.json()["signed_url"].startswith("https://")

        rsig_denied = client.get(
            "/api/documents/signed-url",
            params={"key": key},
            headers=_auth_header("other_user", "rider"),
        )
        assert rsig_denied.status_code == 403


def test_unauthorized_and_invalid_uploads():
    # Missing token -> 401
    r_unauth = client.post(
        "/api/passenger/documents/upload",
        data={"document_type": "id_front"},
        files={"file": ("id.png", io.BytesIO(b"\x89PNG"), "image/png")},
    )
    assert r_unauth.status_code == 401

    # Invalid MIME type -> 400
    r_bad_mime = client.post(
        "/api/passenger/documents/upload",
        headers=_auth_header("pax_2", "rider"),
        data={"document_type": "id_front"},
        files={"file": ("virus.exe", io.BytesIO(b"MZ"), "application/x-msdownload")},
    )
    assert r_bad_mime.status_code == 400

    # Invalid doc type -> 400
    r_bad_type = client.post(
        "/api/passenger/documents/upload",
        headers=_auth_header("pax_2", "rider"),
        data={"document_type": "passport"},
        files={"file": ("id.png", io.BytesIO(b"\x89PNG"), "image/png")},
    )
    assert r_bad_type.status_code == 400


def test_submit_without_both_docs_rejected():
    _MEM_DB.setdefault("users", {}).pop("pax_3", None)
    bucket = _make_mock_bucket()
    with patch("blob_storage.AsyncBucket.from_env", return_value=bucket):
        client.post(
            "/api/passenger/documents/upload",
            headers=_auth_header("pax_3", "rider"),
            data={"document_type": "id_front"},
            files={"file": ("front.png", io.BytesIO(b"\x89PNG"), "image/png")},
        )
        rsub = client.post(
            "/api/passenger/documents/submit",
            headers=_auth_header("pax_3", "rider"),
        )
        assert rsub.status_code == 400
        assert "id_back" in rsub.json()["detail"]


def test_driver_document_upload_and_submit():
    _MEM_DB.setdefault("drivers", {}).pop("drv_55", None)
    bucket = _make_mock_bucket()
    with patch("blob_storage.AsyncBucket.from_env", return_value=bucket):
        for doc_type in ("photo", "aadhaar", "license", "vehicle_rc"):
            r = client.post(
                "/api/driver/documents/upload",
                headers=_auth_header("drv_55", "driver"),
                data={"document_type": doc_type},
                files={"file": (f"{doc_type}.jpg", io.BytesIO(b"\xff\xd8\xff\xe0jpg"), "image/jpeg")},
            )
            assert r.status_code == 200, r.text
            assert r.json()["document"]["blobUrl"].startswith(f"drivers/drv_55/documents/{doc_type}/")

        rsub = client.post(
            "/api/driver/documents/submit",
            headers=_auth_header("drv_55", "driver"),
            json={"upiId": "captain55@okaxis"},
        )
        assert rsub.status_code == 200, rsub.text
        assert rsub.json()["verificationStatus"] == "PENDING"

        rstatus = client.get(
            "/api/driver/documents/status",
            headers=_auth_header("drv_55", "driver"),
        )
        assert rstatus.status_code == 200
        assert rstatus.json()["upiId"] == "captain55@okaxis"
        assert rstatus.json()["verificationStatus"] == "PENDING"


def test_admin_portal_endpoints_and_authorization():
    _MEM_DB.setdefault("paakan", {})["drv_admin_test"] = {
        "uid": "drv_admin_test",
        "name": "Ravi Captain",
        "phone": "+919876543210",
        "verificationStatus": "pending",
    }
    _MEM_DB.setdefault("payani", {})["pax_admin_test"] = {
        "uid": "pax_admin_test",
        "name": "Anu Rider",
        "phone": "+919876543211",
        "studentVerificationStatus": "pending",
    }

    # Non-admin user must be denied (403)
    r_forbidden = client.get("/admin/paakan/list", headers=_auth_header("pax_1", "rider"))
    assert r_forbidden.status_code == 403

    # Admin JWT succeeds
    admin_hdr = _auth_header("admin_001", "admin")
    r_list_drv = client.get("/admin/paakan/list", headers=admin_hdr)
    assert r_list_drv.status_code == 200
    assert any(i["uid"] == "drv_admin_test" for i in r_list_drv.json()["items"])

    r_list_pax = client.get("/admin/payani/list", headers=admin_hdr)
    assert r_list_pax.status_code == 200
    assert any(i["uid"] == "pax_admin_test" for i in r_list_pax.json()["items"])

    r_api_drv = client.get("/api/admin/drivers", headers=admin_hdr)
    assert r_api_drv.status_code == 200
    assert r_api_drv.json()["success"] is True
    assert any(i["uid"] == "drv_admin_test" for i in r_api_drv.json()["drivers"])

    r_api_pax = client.get("/api/admin/passengers", headers=admin_hdr)
    assert r_api_pax.status_code == 200
    assert r_api_pax.json()["success"] is True
    assert any(i["uid"] == "pax_admin_test" for i in r_api_pax.json()["passengers"])

    r_app = client.post("/admin/paakan/drv_admin_test/approve", headers=admin_hdr)
    assert r_app.status_code == 200

    r_rej = client.post(
        "/admin/paakan/drv_admin_test/reject",
        headers=admin_hdr,
        json={"rejectionReason": "Blurry RC"},
    )
    assert r_rej.status_code == 200
    assert r_rej.json()["rejectionReason"] == "Blurry RC"

    r_pend = client.post("/admin/paakan/drv_admin_test/pending", headers=admin_hdr)
    assert r_pend.status_code == 200
