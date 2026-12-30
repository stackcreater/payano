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
async def test_payani_profile_setup_saves_once_and_persists_across_logins():
    transport = ASGITransport(app=main.app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        # 1. New Payani registration -> profileSetupCompleted is False
        signup_res = await client.post(
            "/auth/signup",
            json={
                "username": "payani_profile_test",
                "name": "Subash",
                "phone": "9876501122",
                "email": "subash.profile@payano.in",
                "password": "Password123!",
                "role": "rider",
            },
        )
        assert signup_res.status_code == 200, signup_res.text
        signup_data = signup_res.json()
        uid = signup_data["user"]["uid"]
        token = signup_data["token"]
        assert signup_data["user"]["profileSetupCompleted"] is False

        # 2. Complete Profile Setup via PUT /auth/profile (empty email must NOT overwrite existing email)
        prof_res = await client.put(
            "/auth/profile",
            json={
                "userId": uid,
                "role": "rider",
                "name": "Subash K",
                "email": "",
                "department": "Computer Science",
                "yearOfStudy": "3rd Year",
                "gender": "Male",
                "emergencyContacts": ["+919999988888"],
                "profileSetupCompleted": True,
                "profileCompleted": True,
            },
        )
        assert prof_res.status_code == 200, prof_res.text
        updated = prof_res.json()["user"]
        assert updated["profileSetupCompleted"] is True
        assert updated["profileCompleted"] is True
        assert updated["department"] == "Computer Science"
        assert updated["yearOfStudy"] == "3rd Year"
        assert updated["email"] == "subash.profile@payano.in"

        # 3. Login again -> profileSetupCompleted remains True and details persist
        login_res = await client.post(
            "/auth/login",
            json={
                "username": "payani_profile_test",
                "password": "Password123!",
                "role": "rider",
            },
        )
        assert login_res.status_code == 200, login_res.text
        logged_user = login_res.json()["user"]
        assert logged_user["profileSetupCompleted"] is True
        assert logged_user["profileCompleted"] is True
        assert logged_user["department"] == "Computer Science"
        assert logged_user["yearOfStudy"] == "3rd Year"

        # 4. /auth/me also returns persisted profile completion
        me_res = await client.get(
            "/auth/me",
            headers={"Authorization": f"Bearer {token}"},
        )
        assert me_res.status_code == 200, me_res.text
        assert me_res.json()["user"]["profileSetupCompleted"] is True
