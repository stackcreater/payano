import asyncio
import pytest
from httpx import AsyncClient, ASGITransport

import main


@pytest.fixture
def anyio_backend():
    return "asyncio"


@pytest.fixture(autouse=True)
def reset_mem_db(monkeypatch):
    """Ensure isolated in-memory DB & clean paakan_code sequence per test."""
    monkeypatch.setattr(main, "db", None)
    main._MEM_DB.clear()
    for col in ("payani", "paakan", "rides", "notifications", "driver_registrations", "drivers"):
        main._MEM_DB[col] = {}
    main._driver_code_seq = 0
    monkeypatch.setenv("RATE_LIMIT_ENABLED", "false")
    yield


@pytest.mark.anyio
async def test_sequential_paakan_signup_and_persistence():
    transport = ASGITransport(app=main.app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        codes = []
        tokens = []
        for idx in range(1, 4):
            resp = await client.post(
                "/auth/signup",
                json={
                    "username": f"drv_user_{idx}",
                    "name": f"Paakan {idx}",
                    "phone": f"987654321{idx}",
                    "email": f"driver{idx}@payano.in",
                    "password": "Password123!",
                    "role": "driver",
                },
            )
            assert resp.status_code == 200, resp.text
            body = resp.json()
            assert body["user"]["driverCode"] == f"PAY{idx:04d}"
            assert body["user"]["uid"].startswith("usr_")
            assert body["user"]["id"].startswith("drv_")
            codes.append(body["user"]["driverCode"])
            tokens.append(body["token"])

        assert codes == ["PAY0001", "PAY0002", "PAY0003"]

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
        assert login_resp.json()["user"]["driverCode"] == "PAY0002"

        # /auth/me must also return the exact same driverCode
        me_resp = await client.get(
            "/auth/me",
            headers={"Authorization": f"Bearer {tokens[1]}"},
        )
        assert me_resp.status_code == 200, me_resp.text
        assert me_resp.json()["user"]["driverCode"] == "PAY0002"


@pytest.mark.anyio
async def test_concurrent_paakan_registrations_no_duplicates():
    transport = ASGITransport(app=main.app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        async def signup_one(i: int):
            return await client.post(
                "/auth/signup",
                json={
                    "username": f"conc_drv_{i}",
                    "name": f"Concurrent Paakan {i}",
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
        assert codes == [f"PAY{i:04d}" for i in range(1, 11)]


@pytest.mark.anyio
async def test_existing_legacy_paakan_migration_preserves_internal_ids():
    # Seed a legacy driver record with old DIR-SOM-001 format
    legacy_uid = "usr_legacy_001"
    legacy_pw_hash = main._hash_password("LegacyPass123!")
    main._MEM_DB["paakan"][legacy_uid] = {
        "id": f"drv_{legacy_uid}",
        "uid": legacy_uid,
        "userId": legacy_uid,
        "driverCode": "DIR-SOM-001",
        "username": "legacy_drv",
        "name": "Legacy Paakan",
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
        assert user["driverCode"] == "PAY0001"
        assert user["uid"] == legacy_uid
        assert user["id"] == f"drv_{legacy_uid}"

        # Second login must keep PAY0001 without allocating PAY0002
        login_resp_2 = await client.post(
            "/auth/login",
            json={
                "username": "legacy_drv",
                "password": "LegacyPass123!",
                "role": "driver",
            },
        )
        assert login_resp_2.status_code == 200
        assert login_resp_2.json()["user"]["driverCode"] == "PAY0001"


@pytest.mark.anyio
async def test_driver_register_preserves_paakan_code():
    transport = ASGITransport(app=main.app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        signup = await client.post(
            "/auth/signup",
            json={
                "username": "drv_keep",
                "name": "Keep Paakan",
                "phone": "9988776655",
                "email": "keep@payano.in",
                "password": "Password123!",
                "role": "driver",
            },
        )
        assert signup.status_code == 200
        uid = signup.json()["user"]["uid"]
        assert signup.json()["user"]["driverCode"] == "PAY0001"

        reg = await client.post(
            "/driver/register",
            json={
                "userId": uid,
                "name": "Keep Paakan",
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
        assert reg.json()["driverCode"] == "PAY0001"
        assert reg.json()["driver"]["driverCode"] == "PAY0001"


@pytest.mark.anyio
async def test_capacity_exhaustion_and_passenger_unaffected():
    main._driver_code_seq = 9999
    with pytest.raises(main.HTTPException) as exc:
        await main.generate_next_driver_code()
    assert exc.value.status_code == 507

    main._driver_code_seq = 0
    transport = ASGITransport(app=main.app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        rider = await client.post(
            "/auth/signup",
            json={
                "username": "normal_rider",
                "name": "Normal Payani",
                "phone": "9777766666",
                "email": "rider@payano.in",
                "password": "Password123!",
                "role": "rider",
            },
        )
        assert rider.status_code == 200
        assert "driverCode" not in rider.json()["user"]
