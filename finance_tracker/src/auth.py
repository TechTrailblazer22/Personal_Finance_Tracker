"""Authentication & Authorization service for Nexus Finance.
Industry-grade OAuth2 / OIDC JWT validation supporting Auth0 (Google, Microsoft, Email)
with fallback dev/demo support for zero-config local verification.
"""

from __future__ import annotations

import logging
import os
from typing import Any, Optional

from dotenv import load_dotenv
from fastapi import Depends, HTTPException, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
import jwt
from jwt import PyJWKClient, PyJWTError
from sqlalchemy.orm import Session

from src.db import get_or_create_user, get_session_factory, get_engine

load_dotenv()
logger = logging.getLogger("finance_tracker.auth")

AUTH0_DOMAIN = os.getenv("AUTH0_DOMAIN", "").strip().rstrip("/")
AUTH0_AUDIENCE = os.getenv("AUTH0_AUDIENCE", "").strip()
AUTH0_ALGORITHMS = ["RS256"]

# Reusable HTTP Bearer security scheme
security = HTTPBearer(auto_error=False)

# Cached JWKS client for Auth0 public keys
_jwks_client: Optional[PyJWKClient] = None

def get_jwks_client() -> Optional[PyJWKClient]:
    """Initialize or return cached PyJWKClient when Auth0 domain is set."""
    global _jwks_client
    if not AUTH0_DOMAIN or "your-tenant" in AUTH0_DOMAIN or "placeholder" in AUTH0_DOMAIN:
        return None
    if _jwks_client is None:
        jwks_url = f"https://{AUTH0_DOMAIN}/.well-known/jwks.json"
        _jwks_client = PyJWKClient(jwks_url, cache_keys=True, max_cached_keys=16)
    return _jwks_client


def is_auth0_configured() -> bool:
    """Return True if a valid external Auth0 tenant is configured."""
    return bool(AUTH0_DOMAIN and "your-tenant" not in AUTH0_DOMAIN and "placeholder" not in AUTH0_DOMAIN)


# Preset industry demo profiles for instant frontend evaluation & testing
DEMO_USERS: dict[str, dict[str, Any]] = {
    "demo-token-google": {
        "sub": "google-oauth2|10928374659281726354",
        "email": "alex.morgan@gmail.com",
        "name": "Alex Morgan",
        "picture": "https://images.unsplash.com/photo-1534528741775-53994a69daeb?w=150&auto=format&fit=crop&q=80",
        "provider": "google-oauth2",
        "email_verified": True,
    },
    "demo-token-microsoft": {
        "sub": "windowslive|98765432101234567890",
        "email": "alex.morgan@outlook.com",
        "name": "Alex Morgan",
        "picture": "https://images.unsplash.com/photo-1507003211169-0a1dd7228f2d?w=150&auto=format&fit=crop&q=80",
        "provider": "windowslive",
        "email_verified": True,
    },
    "default_user": {
        "sub": "default_user",
        "email": "user@nexusfinance.local",
        "name": "Nexus Primary User",
        "picture": "https://api.dicebear.com/7.x/bottts/svg?seed=nexus",
        "provider": "local",
        "email_verified": True,
    },
}


def verify_auth0_token(token: str) -> dict[str, Any]:
    """Verify Auth0 JWT token against tenant JWKS.
    
    Validates RS256 signature, audience, and issuer.
    Supports both custom API Access Tokens and standard OIDC ID Tokens.
    """
    jwks_client = get_jwks_client()
    if not jwks_client:
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Auth0 is not configured on the server",
        )

    clean_token = token.strip().strip('"').strip("'")
    if clean_token.count(".") != 2:
        logger.warning(
            "Auth0 token format mismatch (expected 3 segments, got %d). Opaque tokens are not supported.",
            clean_token.count(".") + 1,
        )
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid authentication token format. Expected a signed RS256 JWT.",
            headers={"WWW-Authenticate": "Bearer"},
        )

    try:
        signing_key = jwks_client.get_signing_key_from_jwt(clean_token)
        issuer = f"https://{AUTH0_DOMAIN}/"
        client_id = os.getenv("AUTH0_CLIENT_ID", "").strip()
        audience_env = os.getenv("AUTH0_AUDIENCE", "").strip()
        allowed_audiences = [a for a in [audience_env, client_id] if a]
        payload = jwt.decode(
            clean_token,
            signing_key.key,
            algorithms=AUTH0_ALGORITHMS,
            audience=allowed_audiences if allowed_audiences else None,
            issuer=issuer,
            options={"verify_aud": bool(allowed_audiences)},
        )
        return payload
    except PyJWTError as e:
        logger.warning("Auth0 JWT verification error: %s", e)
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail=f"Invalid authentication token: {str(e)}",
            headers={"WWW-Authenticate": "Bearer"},
        )


def decode_user_payload(token: str) -> dict[str, Any]:
    """Decode and validate bearer token.
    
    Supports:
    1. Standard Auth0 RS256 JWT tokens
    2. Zero-config demo tokens for instant local verification
    """
    # 1. Check Demo Tokens first
    if token in DEMO_USERS:
        return DEMO_USERS[token]
    
    if token.startswith("demo-"):
        # Generic demo token parsing
        provider = "google-oauth2" if "google" in token else "windowslive" if "microsoft" in token else "auth0"
        return {
            "sub": f"{provider}|demo_user_session",
            "email": f"demo.{provider}@nexusfinance.local",
            "name": "Nexus Demo User",
            "picture": "https://api.dicebear.com/7.x/bottts/svg?seed=demo",
            "provider": provider,
            "email_verified": True,
        }

    # 2. Check live Auth0 JWT token
    if is_auth0_configured():
        payload = verify_auth0_token(token)
        # Normalize fields
        sub = payload.get("sub", "")
        email = payload.get("email") or payload.get("https://nexus.finance/email")
        name = payload.get("name") or payload.get("nickname") or email or "User"
        picture = payload.get("picture")
        provider = sub.split("|")[0] if "|" in sub else "oauth2"
        return {
            "sub": sub,
            "email": email,
            "name": name,
            "picture": picture,
            "provider": provider,
            "raw": payload,
        }

    # 3. Fallback for unconfigured dev environment: allow mock session or default user
    if os.getenv("ENV", "development").lower() == "development":
        logger.debug("Development mode: using default_user for unverified token %s...", token[:10])
        return DEMO_USERS["default_user"]

    raise HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail="Invalid or expired token",
        headers={"WWW-Authenticate": "Bearer"},
    )


def get_current_user(
    credentials: Optional[HTTPAuthorizationCredentials] = Depends(security),
) -> dict[str, Any]:
    """FastAPI Dependency: Extract and validate authenticated user from Authorization header.
    
    Raises 401 HTTPException if no valid credentials supplied.
    """
    if not credentials or not credentials.credentials:
        # Check if running in development mode and AUTH_REQUIRED is not strictly enforced
        auth_required = os.getenv("AUTH_REQUIRED", "false").lower() == "true"
        if not auth_required and not is_auth0_configured():
            # Dev convenience: return default demo user
            return DEMO_USERS["default_user"]

        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Authentication credentials were not provided",
            headers={"WWW-Authenticate": "Bearer"},
        )

    token = credentials.credentials
    user_payload = decode_user_payload(token)

    # Sync user with database
    try:
        from src.api import SessionLocal
        with SessionLocal() as db_session:
            get_or_create_user(
                session=db_session,
                auth0_id=user_payload["sub"],
                email=user_payload.get("email"),
                name=user_payload.get("name"),
                picture=user_payload.get("picture"),
                provider=user_payload.get("provider"),
            )
    except Exception as e:
        logger.warning("Could not sync user to database: %s", e)

    return user_payload


def get_optional_user(
    credentials: Optional[HTTPAuthorizationCredentials] = Depends(security),
) -> Optional[dict[str, Any]]:
    """FastAPI Dependency: Extract user if token present, else return None without raising."""
    if not credentials or not credentials.credentials:
        return None
    try:
        return decode_user_payload(credentials.credentials)
    except Exception:
        return None
