import time
import pytest
from httpx import AsyncClient, ASGITransport
from starlette.requests import Request

import main
from rate_limiter import DistributedRateLimiter, get_trusted_client_ip


@pytest.fixture
def anyio_backend():
    return "asyncio"


@pytest.fixture(autouse=True)
def reset_rate_limit_env(monkeypatch):
    monkeypatch.setattr(main, "db", None)
    monkeypatch.setattr(main.redis_client, "url", "")
    monkeypatch.setattr(main.redis_client, "token", "")
    main.rate_limiter.reset_local()
    main._MEM_DB.clear()
    for col in ("payani", "paakan", "rides", "notifications", "wallet_transactions"):
        main._MEM_DB[col] = {}
    monkeypatch.setenv("RATE_LIMIT_ENABLED", "true")
    monkeypatch.setenv("RATE_LIMIT_AUTH", "3")
    monkeypatch.setenv("RATE_LIMIT_LOGIN_WINDOW", "60")
    monkeypatch.setenv("RATE_LIMIT_OTP_VERIFY", "3")
    monkeypatch.setenv("RATE_LIMIT_LOCATION", "120")
    monkeypatch.setenv("RATE_LIMIT_FAIL_MODE", "open")
    yield


@pytest.mark.anyio
async def test_login_rate_limit_and_structured_429_response():
    transport = ASGITransport(app=main.app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        for i in range(3):
            res = await client.post(
                "/auth/login",
                json={"username": "no_such_user", "password": "bad", "role": "rider"},
            )
            assert res.status_code == 401
            assert res.headers.get("X-RateLimit-Limit") == "3"
            assert res.headers.get("X-RateLimit-Remaining") == str(2 - i)

        blocked = await client.post(
            "/auth/login",
            json={"username": "no_such_user", "password": "bad", "role": "rider"},
        )
        assert blocked.status_code == 429
        body = blocked.json()
        assert body["success"] is False
        assert body["error"] == "RATE_LIMIT_EXCEEDED"
        assert "retry_after" in body and body["retry_after"] >= 1
        assert blocked.headers.get("Retry-After") is not None
        assert blocked.headers.get("X-RateLimit-Remaining") == "0"


@pytest.mark.anyio
async def test_independent_user_and_role_limits():
    payani_token_1 = main.create_token({"uid": "p_1", "role": "rider"})
    payani_token_2 = main.create_token({"uid": "p_2", "role": "rider"})
    paakan_token = main.create_token({"uid": "d_1", "role": "driver"})

    transport = ASGITransport(app=main.app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        # Exhaust OTP verify limit for p_1 (limit=3)
        for _ in range(3):
            r = await client.post(
                "/rides/verify-pin",
                json={"rideId": "missing_ride", "pin": "1111"},
                headers={"Authorization": f"Bearer {payani_token_1}"},
            )
            assert r.status_code == 404

        blocked = await client.post(
            "/rides/verify-pin",
            json={"rideId": "missing_ride", "pin": "1111"},
            headers={"Authorization": f"Bearer {payani_token_1}"},
        )
        assert blocked.status_code == 429

        # p_2 and Paakan d_1 must still be allowed independently
        r_p2 = await client.post(
            "/rides/verify-pin",
            json={"rideId": "missing_ride", "pin": "1111"},
            headers={"Authorization": f"Bearer {payani_token_2}"},
        )
        assert r_p2.status_code == 404

        r_drv = await client.post(
            "/rides/verify-pin",
            json={"rideId": "missing_ride", "pin": "1111"},
            headers={"Authorization": f"Bearer {paakan_token}"},
        )
        assert r_drv.status_code == 404


@pytest.mark.anyio
async def test_gps_high_frequency_and_health_endpoints():
    paakan_token = main.create_token({"uid": "gps_drv_1", "role": "driver"})
    transport = ASGITransport(app=main.app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        for i in range(15):
            r = await client.post(
                "/driver/location",
                json={"driverId": "gps_drv_1", "latitude": 11.66 + i * 0.0001, "longitude": 78.14},
                headers={"Authorization": f"Bearer {paakan_token}"},
            )
            assert r.status_code == 200
            assert r.headers.get("X-RateLimit-Limit") == "120"

        h = await client.get("/health")
        assert h.status_code == 200
        assert h.json()["status"] == "healthy"

        hr = await client.get("/health/redis")
        assert hr.status_code == 200
        assert "rest_url" not in hr.json()
        assert "token" not in str(hr.json()).lower()


@pytest.mark.anyio
async def test_shared_redis_across_instances_expiry_and_fail_modes(monkeypatch):
    # Shared fake Redis store simulating two Render backend instances
    store: dict[str, tuple[int, float]] = {}

    async def fake_pipeline(commands):
        now = time.monotonic()
        out = []
        for cmd in commands:
            op = cmd[0]
            key = cmd[1]
            if op == "INCR":
                val, exp = store.get(key, (0, now + 60))
                if now >= exp:
                    val = 0
                    exp = now + 60
                val += 1
                store[key] = (val, exp)
                out.append(val)
            elif op == "TTL":
                _, exp = store.get(key, (0, now - 1))
                out.append(max(-1, int(exp - now)))
        return out

    async def fake_exec_cmd(*args):
        if args[0] == "EXPIRE":
            key, secs = args[1], int(args[2])
            if key in store:
                store[key] = (store[key][0], time.monotonic() + secs)
            return 1
        return None

    monkeypatch.setattr(main.redis_client, "url", "https://fake-redis.upstash.io")
    monkeypatch.setattr(main.redis_client, "token", "fake-token")
    monkeypatch.setattr(main.redis_client, "pipeline", fake_pipeline)
    monkeypatch.setattr(main.redis_client, "exec_cmd", fake_exec_cmd)

    instance_a = DistributedRateLimiter()
    instance_b = DistributedRateLimiter()

    ok1, _, rem1, _ = await instance_a.check_and_consume("auth_login:ip:1.2.3.4", 2, 5)
    ok2, _, rem2, _ = await instance_b.check_and_consume("auth_login:ip:1.2.3.4", 2, 5)
    ok3, _, rem3, _ = await instance_a.check_and_consume("auth_login:ip:1.2.3.4", 2, 5)
    assert (ok1, rem1) == (True, 1)
    assert (ok2, rem2) == (True, 0)
    assert (ok3, rem3) == (False, 0)

    # Simulate window expiration
    store["rl:auth_login:ip:1.2.3.4"] = (2, time.monotonic() - 1)
    ok4, _, rem4, _ = await instance_b.check_and_consume("auth_login:ip:1.2.3.4", 2, 5)
    assert ok4 is True and rem4 == 1

    # Simulate Redis failure under fail-open and fail-closed
    async def broken_pipeline(commands):
        return []

    monkeypatch.setattr(main.redis_client, "pipeline", broken_pipeline)
    monkeypatch.setenv("RATE_LIMIT_FAIL_MODE", "open")
    ok_open, _, _, _ = await instance_a.check_and_consume("k", 2, 60)
    assert ok_open is True

    monkeypatch.setenv("RATE_LIMIT_FAIL_MODE", "closed")
    ok_closed, _, _, _ = await instance_a.check_and_consume("k", 2, 60)
    assert ok_closed is False


def test_trusted_proxy_ip_extraction(monkeypatch):
    monkeypatch.setenv("TRUSTED_PROXY_COUNT", "1")
    scope = {
        "type": "http",
        "method": "GET",
        "path": "/health",
        "headers": [(b"x-forwarded-for", b"9.9.9.9, 203.0.113.5")],
        "client": ("10.0.0.1", 12345),
    }
    req = Request(scope)
    assert get_trusted_client_ip(req) == "203.0.113.5"
