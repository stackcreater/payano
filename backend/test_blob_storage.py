import io
import os
from types import SimpleNamespace
from unittest.mock import AsyncMock, MagicMock, patch

from fastapi.testclient import TestClient

os.environ.setdefault("UPSTASH_BLOB_TOKEN", "test_token")

from main import app  # noqa: E402

client = TestClient(app)


def _mock_bucket():
    bucket = MagicMock()
    bucket.__aenter__ = AsyncMock(return_value=bucket)
    bucket.__aexit__ = AsyncMock(return_value=False)
    bucket.put = AsyncMock(return_value=SimpleNamespace(etag="etag-123"))
    bucket.signed_read_url = AsyncMock(
        return_value=SimpleNamespace(url="https://blob.upstash.io/signed/test?sig=abc")
    )
    bucket.list = AsyncMock(
        return_value=SimpleNamespace(
            blobs=[
                SimpleNamespace(
                    path="payani/usr_1/student_id_123.pdf",
                    size=1024,
                    uploaded_at="2026-12-06T00:00:00Z",
                )
            ]
        )
    )
    bucket.delete = AsyncMock(return_value=None)
    return bucket


def test_register_upload_payani_and_paagan():
    bucket = _mock_bucket()
    with patch("blob_storage.AsyncBucket.from_env", return_value=bucket):
        resp = client.post(
            "/verifications/register-upload",
            data={"role": "PAYANI", "user_id": "usr_1", "doc_type": "student_id"},
            files={"file": ("id.pdf", io.BytesIO(b"%PDF-1.4 test"), "application/pdf")},
        )
        assert resp.status_code == 200, resp.text
        body = resp.json()
        assert body["role"] == "payani"
        key = body["documents"][0]["key"]
        assert key.startswith("payani/usr_1/student_id_")
        assert key.endswith(".pdf")

        resp2 = client.post(
            "/verifications/register-upload",
            data={"role": "Paagan", "user_id": "drv_9", "doc_type": "driving_license"},
            files={"file": ("dl.jpg", io.BytesIO(b"\xff\xd8\xff\xe0jpg"), "image/jpeg")},
        )
        assert resp2.status_code == 200, resp2.text
        key2 = resp2.json()["documents"][0]["key"]
        assert key2.startswith("paagan/drv_9/driving_license_")
        assert key2.endswith(".jpg")

        resp3 = client.post(
            "/verifications/register-upload",
            data={"role": "paakan", "user_id": "drv_10", "doc_type": "aadhaar"},
            files={"file": ("aadhaar.png", io.BytesIO(b"\x89PNG\r\n\x1a\n"), "image/png")},
        )
        assert resp3.status_code == 200, resp3.text
        body3 = resp3.json()
        assert body3["role"] == "paagan"
        assert body3["collection"] == "drivers"
        key3 = body3["documents"][0]["key"]
        assert key3.startswith("paagan/drv_10/aadhaar_")
        assert key3.endswith(".png")


def test_reject_invalid_role_type_and_oversized_file():
    resp = client.post(
        "/verifications/register-upload",
        data={"role": "admin", "user_id": "u1", "doc_type": "id"},
        files={"file": ("id.png", io.BytesIO(b"png"), "image/png")},
    )
    assert resp.status_code == 400

    resp = client.post(
        "/verifications/register-upload",
        data={"role": "payani", "user_id": "u1", "doc_type": "id"},
        files={"file": ("bad.exe", io.BytesIO(b"MZ"), "application/x-msdownload")},
    )
    assert resp.status_code == 400

    oversized = b"a" * (5 * 1024 * 1024 + 1)
    resp = client.post(
        "/verifications/register-upload",
        data={"role": "paagan", "user_id": "d1", "doc_type": "aadhaar"},
        files={"file": ("big.png", io.BytesIO(oversized), "image/png")},
    )
    assert resp.status_code == 400


def test_signed_url_list_replace_and_delete():
    bucket = _mock_bucket()
    with patch("blob_storage.AsyncBucket.from_env", return_value=bucket):
        r = client.get(
            "/verifications/signed-url",
            params={"key": "payani/usr_1/student_id_123.pdf", "expires_in": 600},
        )
        assert r.status_code == 200
        assert r.json()["signed_url"].startswith("https://")

        r404 = client.get(
            "/verifications/signed-url",
            params={"key": "payani/usr_1/missing.pdf"},
        )
        assert r404.status_code == 404

        rlist = client.get("/verifications/payani/usr_1")
        assert rlist.status_code == 200
        assert rlist.json()["count"] == 1

        rrep = client.put(
            "/verifications/replace",
            data={
                "role": "payani",
                "user_id": "usr_1",
                "doc_type": "student_id",
                "old_key": "payani/usr_1/student_id_123.pdf",
            },
            files={"file": ("new.png", io.BytesIO(b"\x89PNG"), "image/png")},
        )
        assert rrep.status_code == 200
        bucket.delete.assert_awaited_with("payani/usr_1/student_id_123.pdf")

        rdel = client.delete(
            "/verifications/document",
            params={"key": "payani/usr_1/student_id_123.pdf"},
        )
        assert rdel.status_code == 200


def test_upload_profile_image_to_blob_storage():
    bucket = _mock_bucket()
    bucket.list = AsyncMock(
        side_effect=lambda prefix="", limit=5: SimpleNamespace(
            blobs=[SimpleNamespace(path=prefix, size=512, uploaded_at="2026-12-14T00:00:00Z")]
        )
    )
    with patch("blob_storage.AsyncBucket.from_env", return_value=bucket):
        resp = client.post(
            "/verifications/profile-image",
            data={"role": "payani", "user_id": "usr_1"},
            files={"file": ("avatar.png", io.BytesIO(b"\x89PNG\r\n\x1a\n"), "image/png")},
        )
        assert resp.status_code == 200, resp.text
        body = resp.json()
        assert body["key"].startswith("payani/usr_1/profile_photo_")
        assert body["signed_url"].startswith("https://")
