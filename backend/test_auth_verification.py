import asyncio
import sys
from pathlib import Path
import pytest
from fastapi import HTTPException

sys.path.insert(0, str(Path(__file__).resolve().parent))
import main as backend_main  # noqa: E402

backend_main.db = None
backend_main._MEM_DB.clear()
backend_main._MEM_DB.update({
    "users": {},
    "drivers": {},
    "rides": {},
    "driver_registrations": {},
})


async def _noop(*args, **kwargs):
    return None


backend_main.redis_client.cache_user = _noop
backend_main.redis_client.cache_driver = _noop
backend_main.redis_client.log_action = _noop


def test_signup_login_all_identifiers_and_duplicate_checks():
    req = backend_main.SignupRequest(
        username="payani_test_01",
        name="Payani Tester",
        phone="+919900112233",
        password="Password123",
        email="payani01@test.com",
        role="rider",
    )

    # 1. Signup succeeds and does NOT auto-verify or return password/hash
    res = asyncio.run(backend_main.signup(req))
    assert res["status"] == "success"
    assert res["user"]["studentVerificationStatus"] == "not_submitted"
    assert "password" not in res["user"]
    assert "passwordHash" not in res["user"]

    # 2. Duplicate signup is rejected with 409
    with pytest.raises(HTTPException) as exc:
        asyncio.run(backend_main.signup(req))
    assert exc.value.status_code == 409

    # 3. Login with username + password
    r1 = asyncio.run(backend_main.login(backend_main.LoginRequest(
        username="payani_test_01", password="Password123", role="rider",
    )))
    assert r1["user"]["role"] == "rider"

    # 4. Login with email + password
    r2 = asyncio.run(backend_main.login(backend_main.LoginRequest(
        username="payani01@test.com", password="Password123", role="rider",
    )))
    assert r2["user"]["username"] == "payani_test_01"

    # 5. Login with mobile (10-digit) + password
    r3 = asyncio.run(backend_main.login(backend_main.LoginRequest(
        username="9900112233", password="Password123", role="rider",
    )))
    assert r3["user"]["username"] == "payani_test_01"

    # 6. Wrong password -> uniform invalid credentials message
    with pytest.raises(HTTPException) as bad_pw:
        asyncio.run(backend_main.login(backend_main.LoginRequest(
            username="payani_test_01", password="WrongPassword", role="rider",
        )))
    assert bad_pw.value.status_code == 401
    assert bad_pw.value.detail == "Invalid username, email, mobile number, or password. Please try again."

    # 7. Non-existent identifier -> exact same uniform message
    with pytest.raises(HTTPException) as bad_id:
        asyncio.run(backend_main.login(backend_main.LoginRequest(
            username="nonexistent_user_xyz", password="Password123", role="rider",
        )))
    assert bad_id.value.status_code == 401
    assert bad_id.value.detail == "Invalid username, email, mobile number, or password. Please try again."


def test_driver_signup_and_login():
    req = backend_main.SignupRequest(
        username="paakan_test_01",
        name="Paakan Tester",
        phone="+919900112244",
        password="DriverPass123",
        email="paakan01@test.com",
        role="driver",
    )
    res = asyncio.run(backend_main.signup(req))
    assert res["user"]["verificationStatus"] == "not_submitted"

    login_res = asyncio.run(backend_main.login(backend_main.LoginRequest(
        username="paakan_test_01", password="DriverPass123", role="driver",
    )))
    assert login_res["user"]["role"] == "driver"
