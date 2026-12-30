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
