"""
Authentication dependencies for FastAPI backend.

Contains the `get_current_user` dependency used to extract
the authenticated user from JWT tokens in request headers.
"""

import jwt
from datetime import datetime, timezone
from typing import Optional, Dict
from fastapi.security import HTTPBearer, HTTPAuthorizationCredentials
from fastapi import HTTPException, status, Depends
import os

# Load JWT secret from environment
JWT_SECRET = os.getenv('JWT_SECRET', 'payano_jwt_secret_key_2026')


def create_token(payload: dict, expire_days: int = 30) -> str:
    """Create a JWT token."""
    data = payload.copy()
    data['exp'] = datetime.now(timezone.utc) + timedelta(days=expire_days)
    return jwt.encode(data, JWT_SECRET, algorithm='HS256')


def decode_token(token: str) -> dict:
    """Decode and validate a JWT token."""
    try:
        return jwt.decode(token, JWT_SECRET, algorithms=['HS256'])
    except jwt.ExpiredSignatureError:
        raise HTTPException(status_code=403, detail="Token expired")
    except jwt.InvalidTokenError:
        raise HTTPException(status_code=403, detail="Invalid token")


# Security scheme
security = HTTPBearer(auto_error=False)


def get_current_user(credentials: HTTPAuthorizationCredentials = Depends(security)) -> dict:
    """Dependency to get the current authenticated user from JWT token.
    
    Returns user dict from token payload, or raises 401 if token missing/invalid.
    """
    if not credentials:
        raise HTTPException(status_code=401, detail="Access token missing")
    return decode_token(credentials.credentials)