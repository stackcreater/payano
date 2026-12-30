"""
Distributed Production-Grade API Rate Limiter for Payano FastAPI Backend
- Uses Upstash Redis REST pipeline (shared across Render instances) with atomic INCR + fixed-window EXPIRE.
- Supports configurable limits via environment variables per API category.
- Auth-aware: uses verified JWT / Firebase ID token UID+role when authenticated, trusted-proxy IP when unauthenticated.
- Graceful fail-open / fail-closed behavior via RATE_LIMIT_FAIL_MODE.
- Structured JSON logging on rate-limit triggers without logging tokens, passwords, OTPs, or PII.
"""

import json
import logging
import os
import time
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Callable, Optional, Tuple

from fastapi import Request
from fastapi.responses import JSONResponse
from starlette.middleware.base import BaseHTTPMiddleware

from redis_client import redis_client

logger = logging.getLogger("payano.rate_limiter")


@dataclass(frozen=True)
class RateLimitRule:
    category: str
    limit: int
    window_seconds: int
    scope: str  # "ip", "user", "driver", "admin"


def _env_int(name: str, default: int) -> int:
    try:
        val = int(os.getenv(name, str(default)))
        return val if val > 0 else default
    except ValueError:
        return default


def _env_bool(name: str, default: bool) -> bool:
    raw = os.getenv(name)
    if raw is None:
        return default
    return raw.strip().lower() in ("1", "true", "yes", "on")


def get_trusted_client_ip(request: Request) -> str:
    """
    Extracts client IP safely behind Render's reverse proxy.
    Reads the rightmost untrusted hop based on TRUSTED_PROXY_COUNT (default 1 on Render).
    """
    xff = request.headers.get("x-forwarded-for", "")
    if xff:
        parts = [p.strip() for p in xff.split(",") if p.strip()]
        if parts:
            proxy_hops = _env_int("TRUSTED_PROXY_COUNT", 1)
            idx = max(0, len(parts) - proxy_hops)
            return parts[idx]
    x_real = request.headers.get("x-real-ip", "").strip()
    if x_real:
        return x_real
    return request.client.host if request.client else "unknown"


def resolve_rule_for_request(path: str, method: str) -> Optional[RateLimitRule]:
    """Maps request path & method to its configured RateLimitRule."""
    p = path.lower().rstrip("/") or "/"
    m = method.upper()

    # Never rate-limit health checks or CORS preflight
    if m == "OPTIONS" or p in ("/", "/health", "/health/redis", "/redis/health"):
        return None

    # Authentication endpoints (IP-based)
    if p == "/auth/login":
        return RateLimitRule(
            "auth_login",
            _env_int("RATE_LIMIT_AUTH", _env_int("RATE_LIMIT_AUTH_LOGIN", 5)),
            _env_int("RATE_LIMIT_LOGIN_WINDOW", 60),
            "ip",
        )
    if p == "/auth/signup":
        return RateLimitRule("auth_signup", _env_int("RATE_LIMIT_AUTH_SIGNUP", 5), 600, "ip")
    if p in ("/auth/reset-password", "/auth/forgot-password", "/auth/resolve-identifier"):
        return RateLimitRule("auth_reset", _env_int("RATE_LIMIT_AUTH_RESET", 10), 600, "ip")
    if p == "/rides/verify-pin":
        return RateLimitRule("otp_verify", _env_int("RATE_LIMIT_OTP_VERIFY", 5), 300, "user")
    if p in ("/auth/resend-otp", "/rides/resend-otp"):
        return RateLimitRule("otp_resend", _env_int("RATE_LIMIT_OTP_RESEND", 3), 600, "user")

    # Location (high-frequency GPS tracking)
    if p == "/driver/location":
        return RateLimitRule("location_gps", _env_int("RATE_LIMIT_LOCATION", 120), 60, "driver")

    # Ride management
    if p == "/rides/create":
        return RateLimitRule("ride_book", _env_int("RATE_LIMIT_RIDE_BOOK", 10), 60, "user")
    if p == "/rides/accept":
        return RateLimitRule("ride_accept", _env_int("RATE_LIMIT_RIDE_ACCEPT", 10), 60, "driver")
    if p == "/rides/cancel":
        return RateLimitRule("ride_cancel", _env_int("RATE_LIMIT_RIDE_CANCEL", 5), 60, "user")
    if p.startswith("/rides/") or p.startswith("/api/rides/"):
        return RateLimitRule("ride_status", _env_int("RATE_LIMIT_RIDE_STATUS", 30), 60, "user")

    # Admin & document verification
    if p.startswith("/api/admin/"):
        if "verify" in p or "approve" in p or "reject" in p:
            return RateLimitRule("admin_verify", _env_int("RATE_LIMIT_ADMIN_VERIFY", 20), 60, "admin")
        return RateLimitRule("admin_dashboard", _env_int("RATE_LIMIT_ADMIN", 60), 60, "admin")

    # Profile
    if p == "/auth/profile" or p.startswith("/api/documents/profile-image"):
        return RateLimitRule("profile_write", _env_int("RATE_LIMIT_PROFILE_WRITE", 10), 60, "user")
    if p == "/auth/me":
        return RateLimitRule("profile_read", _env_int("RATE_LIMIT_PROFILE_READ", 60), 60, "user")

    # General fallback
    return RateLimitRule("general", _env_int("RATE_LIMIT_DEFAULT", 120), 60, "user")


class DistributedRateLimiter:
    """
    Shared Redis-backed fixed-window rate limiter with atomic INCR/EXPIRE/TTL
    and isolated fallback store for unit tests when Redis is intentionally disabled.
    """

    def __init__(self, token_resolver: Optional[Callable[[str], Optional[dict]]] = None):
        self.token_resolver = token_resolver
        self._local_counters: dict[str, Tuple[int, float]] = {}

    def reset_local(self) -> None:
        self._local_counters.clear()

    async def check_and_consume(
        self,
        bucket_key: str,
        limit: int,
        window_seconds: int,
    ) -> Tuple[bool, int, int, int]:
        """
        Returns (allowed, count, remaining, reset_seconds).
        Uses Upstash Redis when configured; respects RATE_LIMIT_FAIL_MODE on Redis error.
        """
        fail_mode = os.getenv("RATE_LIMIT_FAIL_MODE", "open").strip().lower()

        if redis_client.is_configured:
            rl_key = f"rl:{bucket_key}"
            results = await redis_client.pipeline([["INCR", rl_key], ["TTL", rl_key]])
            if not results or not isinstance(results[0], int):
                if fail_mode == "closed":
                    return False, limit + 1, 0, window_seconds
                return True, 0, limit, window_seconds

            count = int(results[0])
            ttl = int(results[1]) if len(results) > 1 and isinstance(results[1], int) else -1
            if count == 1 or ttl < 0:
                await redis_client.exec_cmd("EXPIRE", rl_key, window_seconds)
                ttl = window_seconds

            remaining = max(0, limit - count)
            reset_after = max(1, ttl)
            return count <= limit, count, remaining, reset_after

        # Unconfigured Redis (local dev / unit test fallback)
        now = time.monotonic()
        entry = self._local_counters.get(bucket_key)
        if entry is None or now >= entry[1]:
            expires_at = now + window_seconds
            count = 1
        else:
            count = entry[0] + 1
            expires_at = entry[1]
        self._local_counters[bucket_key] = (count, expires_at)
        remaining = max(0, limit - count)
        reset_after = max(1, int(round(expires_at - now)))
        return count <= limit, count, remaining, reset_after


class RateLimitMiddleware(BaseHTTPMiddleware):
    def __init__(self, app, limiter: DistributedRateLimiter):
        super().__init__(app)
        self.limiter = limiter

    def _extract_auth_identity(self, request: Request) -> Tuple[Optional[str], str]:
        auth_header = request.headers.get("authorization", "")
        if not auth_header.lower().startswith("bearer "):
            return None, "anonymous"
        token = auth_header.split(" ", 1)[1].strip()
        if not token or not self.limiter.token_resolver:
            return None, "anonymous"
        try:
            payload = self.limiter.token_resolver(token)
            if payload and payload.get("uid"):
                return str(payload["uid"]), str(payload.get("role", "rider"))
        except Exception:
            pass
        return None, "anonymous"

    async def dispatch(self, request: Request, call_next):
        if not _env_bool("RATE_LIMIT_ENABLED", True):
            return await call_next(request)

        rule = resolve_rule_for_request(request.url.path, request.method)
        if rule is None:
            return await call_next(request)

        client_ip = get_trusted_client_ip(request)
        uid, role = self._extract_auth_identity(request)

        # Authenticated users are keyed by verified UID + role; unauthenticated by trusted IP
        if uid and rule.scope != "ip":
            subject = f"uid:{role}:{uid}"
        else:
            subject = f"ip:{client_ip}"

        bucket_key = f"{rule.category}:{subject}"
        allowed, _, remaining, reset_after = await self.limiter.check_and_consume(
            bucket_key=bucket_key,
            limit=rule.limit,
            window_seconds=rule.window_seconds,
        )

        headers = {
            "X-RateLimit-Limit": str(rule.limit),
            "X-RateLimit-Remaining": str(remaining),
            "X-RateLimit-Reset": str(reset_after),
        }

        if not allowed:
            log_event = {
                "event": "rate_limit_triggered",
                "category": rule.category,
                "endpoint": request.url.path,
                "method": request.method,
                "uid": uid,
                "role": role,
                "ip": client_ip,
                "limit": rule.limit,
                "retry_after": reset_after,
                "timestamp": datetime.now(timezone.utc).isoformat(),
            }
            logger.warning(json.dumps(log_event))
            headers["Retry-After"] = str(reset_after)
            return JSONResponse(
                status_code=429,
                content={
                    "success": False,
                    "error": "RATE_LIMIT_EXCEEDED",
                    "message": "Too many requests. Please try again later.",
                    "retry_after": reset_after,
                },
                headers=headers,
            )

        response = await call_next(request)
        for k, v in headers.items():
            response.headers[k] = v
        return response
