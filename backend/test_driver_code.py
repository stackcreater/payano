import asyncio
import os
import pytest
from httpx import AsyncClient, ASGITransport

import main


@pytest.fixture
def anyio_backend():
    return "asyncio"


@pytest.fixture(autouse=True)
def reset_mem_db(monkeypatch):
    """Ensure isolated in-memory DB & clean driver_code sequence per test."""
    monkeypatch.setattr(main, "db", None)
    main._MEM_DB.clear()
    for col in ("payani", "paakan", "rides", "notifications", "driver_registrations", "drivers"):
        main._MEM_DB[col] = {}
    main._driver_code_seq = 0
    monkeypatch.setenv("DRIVER_CODE_PREFIX", "DIR-SOM")
    monkeypatch.setenv("DRIVER_CODE_PAD", "3")
    yield


@pytest.mark.anyio
async def test_sequential_driver_signup_and_persistence():
    transport = ASGITransport(app=main.app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        codes = []
        tokens = []
        for idx in range(1, 4):
            resp = await client.post(
                "/auth/signup",
                json={
                    "username": f"drv_user_{idx}",
                    "name": f"Driver {idx}",
                    "phone": f"987654321{idx}",
                    "email": f"driver{idx}@payano.in",
                    "password": "Password123!",
                    "role": "driver",
                },
            )
            assert resp.status_code == 200, resp.text
            body = resp.json()
            assert body["user"]["driverCode"] == f"DIR-SOM-{idx:03d}"
            assert body["user"]["uid"].startswith("usr_")
            assert body["user"]["id"].startswith("drv_")
            codes.append(body["user"]["driverCode"])
            tokens.append(body["token"])

        assert codes == ["DIR-SOM-001", "DIR-SOM-002", "DIR-SOM-003"]

        # Login again must return the exact same driverCode
        login_resp = await client.post(
            "/auth/login",
            json={
                "username": "drv_user_2",
                "password": "Password123!",
                "role": "driver",
            },
        )
        assert login_resp.status_code == 200, login_resp.text
        assert login_resp.json()["user"]["driverCode"] == "DIR-SOM-002"

        # /auth/me must also return the exact same driverCode
        me_resp = await client.get(
            "/auth/me",
            headers={"Authorization": f"Bearer {tokens[1]}"},
        )
        assert me_resp.status_code == 200, me_resp.text
        assert me_resp.json()["user"]["driverCode"] == "DIR-SOM-002"


@pytest.mark.anyio
async def test_concurrent_driver_registrations_no_duplicates():
    transport = ASGITransport(app=main.app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        async def signup_one(i: int):
            return await client.post(
                "/auth/signup",
                json={
                    "username": f"conc_drv_{i}",
                    "name": f"Concurrent Driver {i}",
                    "phone": f"91234567{i:02d}",
                    "email": f"concdrv{i}@payano.in",
                    "password": "Password123!",
                    "role": "driver",
                },
            )

        responses = await asyncio.gather(*(signup_one(i) for i in range(1, 11)))
        for r in responses:
            assert r.status_code == 200, r.text
        codes = sorted(r.json()["user"]["driverCode"] for r in responses)
        assert len(set(codes)) == 10
        assert codes == [f"DIR-SOM-{i:03d}" for i in range(1, 11)]


@pytest.mark.anyio
async def test_existing_driver_backfill_preserves_internal_ids():
    # Seed a legacy driver record without driverCode
    legacy_uid = "usr_legacy_001"
    legacy_pw_hash = main._hash_password("LegacyPass123!")
    main._MEM_DB["paakan"][legacy_uid] = {
        "id": f"drv_{legacy_uid}",
        "uid": legacy_uid,
        "userId": legacy_uid,
        "username": "legacy_drv",
        "name": "Legacy Driver",
        "phone": "+919000000001",
        "email": "legacy@payano.in",
        "passwordHash": legacy_pw_hash,
        "role": "driver",
        "verificationStatus": "verified",
    }

    transport = ASGITransport(app=main.app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        login_resp = await client.post(
            "/auth/login",
            json={
                "username": "legacy_drv",
                "password": "LegacyPass123!",
                "role": "driver",
            },
        )
        assert login_resp.status_code == 200, login_resp.text
        user = login_resp.json()["user"]
        assert user["driverCode"] == "DIR-SOM-001"
        assert user["uid"] == legacy_uid
        assert user["id"] == f"drv_{legacy_uid}"

        # Second login must keep DIR-SOM-001 without allocating DIR-SOM-002
        login_resp_2 = await client.post(
            "/auth/login",
            json={
                "username": "legacy_drv",
                "password": "LegacyPass123!",
                "role": "driver",
            },
        )
        assert login_resp_2.status_code == 200
        assert login_resp_2.json()["user"]["driverCode"] == "DIR-SOM-001"


@pytest.mark.anyio
async def test_driver_register_and_captain_register_preserve_driver_code():
    transport = ASGITransport(app=main.app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        signup = await client.post(
            "/auth/signup",
            json={
                "username": "drv_keep",
                "name": "Keep Driver",
                "phone": "9988776655",
                "email": "keep@payano.in",
                "password": "Password123!",
                "role": "driver",
            },
        )
        assert signup.status_code == 200
        uid = signup.json()["user"]["uid"]
        assert signup.json()["user"]["driverCode"] == "DIR-SOM-001"

        reg = await client.post(
            "/driver/register",
            json={
                "userId": uid,
                "name": "Keep Driver",
                "phone": "+919988776655",
                "email": "keep@payano.in",
                "vehicleType": "Scooter",
                "makeModel": "Activa",
                "registrationNumber": "TN01AB1234",
                "color": "Blue",
                "ownership": "Owned",
                "documents": {},
            },
        )
        assert reg.status_code == 200, reg.text
        assert reg.json()["driverCode"] == "DIR-SOM-001"
        assert reg.json()["driver"]["driverCode"] == "DIR-SOM-001"


@pytest.mark.anyio
async def test_custom_prefix_and_passenger_unaffected(monkeypatch):
    monkeypatch.setenv("DRIVER_CODE_PREFIX", "PAY-DRV")
    monkeypatch.setenv("DRIVER_CODE_PAD", "4")

    transport = ASGITransport(app=main.app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        drv = await client.post(
            "/auth/signup",
            json={
                "username": "custom_drv",
                "name": "Custom Driver",
                "phone": "9888877777",
                "email": "custom@payano.in",
                "password": "Password123!",
                "role": "driver",
            },
        )
        assert drv.status_code == 200
        assert drv.json()["user"]["driverCode"] == "PAY-DRV-0001"

        rider = await client.post(
            "/auth/signup",
            json={
                "username": "normal_rider",
                "name": "Normal Rider",
                "phone": "9777766666",
                "email": "rider@payano.in",
                "password": "Password123!",
                "role": "rider",
            },
        )
        assert rider.status_code == 200
        assert "driverCode" not in rider.json()["user"]
