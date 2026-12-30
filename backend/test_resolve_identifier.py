import pytest
from httpx import AsyncClient, ASGITransport

import main


@pytest.fixture
def anyio_backend():
    return "asyncio"


@pytest.fixture(autouse=True)
def reset_mem_db(monkeypatch):
    monkeypatch.setattr(main, "db", None)
    main._MEM_DB.clear()
    for col in ("payani", "paakan", "rides", "notifications", "wallet_transactions"):
        main._MEM_DB[col] = {}
    yield


@pytest.mark.anyio
async def test_resolve_identifier_for_payani_and_paakan():
    transport = ASGITransport(app=main.app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        # Register Payani & Paakan
        r1 = await client.post(
            "/auth/signup",
            json={
                "username": "payani_user",
                "name": "Payani One",
                "phone": "9876500001",
                "email": "payani1@payano.in",
                "password": "Password123!",
                "role": "rider",
            },
        )
        assert r1.status_code == 200

        r2 = await client.post(
            "/auth/signup",
            json={
                "username": "paakan_user",
                "name": "Paakan One",
                "phone": "9876500002",
                "email": "paakan1@payano.in",
                "password": "Password123!",
                "role": "driver",
            },
        )
        assert r2.status_code == 200

        # Resolve by username, email, mobile for Payani
        for ident in ("payani_user", "payani1@payano.in", "9876500001", "+919876500001"):
            res = await client.post("/auth/resolve-identifier", json={"identifier": ident, "role": "rider"})
            assert res.status_code == 200, res.text
            assert res.json()["email"] == "payani1@payano.in"

        # Resolve by username, email, mobile for Paakan
        for ident in ("paakan_user", "paakan1@payano.in", "9876500002", "+919876500002"):
            res = await client.post("/auth/resolve-identifier", json={"identifier": ident, "role": "driver"})
            assert res.status_code == 200, res.text
            assert res.json()["email"] == "paakan1@payano.in"

        # Role mismatch returns 403
        mismatch = await client.post("/auth/resolve-identifier", json={"identifier": "paakan_user", "role": "rider"})
        assert mismatch.status_code == 403

        # Unknown identifier returns 404
        unknown = await client.post("/auth/resolve-identifier", json={"identifier": "nobody_here", "role": "rider"})
        assert unknown.status_code == 404


@pytest.mark.anyio
async def test_case_insensitive_username_login_and_geocode_no_sona_fallback(monkeypatch):
    transport = ASGITransport(app=main.app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        # Register with mixed-case username
        r = await client.post(
            "/auth/signup",
            json={
                "username": "Subash",
                "name": "Subash",
                "phone": "9876500099",
                "email": "subash_test@payano.in",
                "password": "Subash123",
                "role": "rider",
            },
        )
        assert r.status_code == 200, r.text

        # Resolve and login with lowercase username
        res = await client.post("/auth/resolve-identifier", json={"identifier": "subash", "role": "rider"})
        assert res.status_code == 200, res.text
        assert res.json()["email"] == "subash_test@payano.in"

        login_res = await client.post(
            "/auth/login",
            json={"username": "subash", "password": "Subash123", "role": "rider"},
        )
        assert login_res.status_code == 200, login_res.text
        assert login_res.json()["user"]["username"] == "Subash"

        # Reverse geocode for Krishnagiri should never fall back to Sona College of Technology
        def fail_urlopen(*args, **kwargs):
            raise RuntimeError("offline")

        monkeypatch.setattr(main.urllib.request, "urlopen", fail_urlopen)
        geo = await client.get("/places/geocode", params={"lat": 12.5186, "lng": 78.2137})
        assert geo.status_code == 200, geo.text
        addr = geo.json()["address"]
        assert "Sona College" not in addr
        assert "12.5186" in addr and "78.2137" in addr
