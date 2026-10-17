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

from src.db import (
    get_db_path,
    get_engine,
    get_or_create_user,
    get_session_factory,
)

load_dotenv()
logger = logging.getLogger("finance_tracker.auth")

AUTH0_DOMAIN = os.getenv("AUTH0_DOMAIN", "").strip().rstrip("/")
AUTH0_AUDIENCE = os.getenv("AUTH0_AUDIENCE", "").strip()
AUTH0_CLIENT_ID = os.getenv("AUTH0_CLIENT_ID", "").strip()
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


import hashlib
import secrets
from datetime import datetime, timedelta, timezone

JWT_ALGORITHM = "HS256"


def _load_jwt_secret() -> str:
    """Resolve the HS256 signing secret without ever falling back to a known constant.

    Order: JWT_SECRET env var, then a random secret persisted next to the database
    (so tokens survive restarts), then an ephemeral in-memory secret.
    """
    env_secret = os.getenv("JWT_SECRET", "").strip()
    if env_secret:
        return env_secret

    secret_file = get_db_path().parent / ".jwt_secret"
    try:
        if secret_file.exists():
            stored = secret_file.read_text(encoding="utf-8").strip()
            if stored:
                return stored
        secret_file.parent.mkdir(parents=True, exist_ok=True)
        generated = secrets.token_urlsafe(48)
        secret_file.write_text(generated, encoding="utf-8")
        logger.warning("JWT_SECRET is not set; generated a persistent secret at %s. Set JWT_SECRET explicitly.", secret_file)
        return generated
    except OSError as e:
        logger.warning("JWT_SECRET is not set and %s is not writable (%s); using an ephemeral secret. Sessions reset on restart.", secret_file, e)
        return secrets.token_urlsafe(48)


JWT_SECRET = _load_jwt_secret()


def is_production() -> bool:
    """True when running with ENV=production (credentials are then always required)."""
    return os.getenv("ENV", "development").strip().lower() == "production"

def hash_password(password: str) -> str:
    """Hash password using PBKDF2-HMAC-SHA256 with 16-byte random salt."""
    salt = os.urandom(16)
    kdf = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt, 100_000)
    return f"{salt.hex()}:{kdf.hex()}"

def verify_password(stored_password_hash: Optional[str], provided_password: str) -> bool:
    """Verify password against stored salt:hash string in constant time."""
    if not stored_password_hash or ":" not in stored_password_hash:
        return False
    try:
        salt_hex, key_hex = stored_password_hash.split(":", 1)
        salt = bytes.fromhex(salt_hex)
        kdf = hashlib.pbkdf2_hmac("sha256", provided_password.encode("utf-8"), salt, 100_000)
        return secrets.compare_digest(kdf.hex(), key_hex)
    except Exception:
        return False

def create_access_token(user_data: dict[str, Any], expires_delta: Optional[timedelta] = None) -> str:
    """Generate signed HS256 JWT access token."""
    to_encode = user_data.copy()
    expire = datetime.now(timezone.utc) + (expires_delta or timedelta(days=30))
    to_encode.update({"exp": expire, "iat": datetime.now(timezone.utc)})
    return jwt.encode(to_encode, JWT_SECRET, algorithm=JWT_ALGORITHM)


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
    
    Validates RS256 signature against Auth0 public keys.
    Supports both custom API Access Tokens and standard OIDC ID Tokens.
    """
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

    jwks_client = get_jwks_client()
    if not jwks_client:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid authentication token signature",
            headers={"WWW-Authenticate": "Bearer"},
        )

    # Access tokens carry the API audience; ID tokens carry the SPA client id.
    audiences = [a for a in (AUTH0_AUDIENCE, AUTH0_CLIENT_ID) if a]
    decode_kwargs: dict[str, Any] = {
        "algorithms": AUTH0_ALGORITHMS,
        "issuer": f"https://{AUTH0_DOMAIN}/",
        "options": {"verify_aud": bool(audiences)},
    }
    if audiences:
        decode_kwargs["audience"] = audiences

    try:
        signing_key = jwks_client.get_signing_key_from_jwt(clean_token)
        return jwt.decode(clean_token, signing_key.key, **decode_kwargs)
    except jwt.ExpiredSignatureError:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Token has expired. Please log in again.",
            headers={"WWW-Authenticate": "Bearer"},
        )
    except Exception as e:
        logger.warning("Auth0 token verification failed: %s", e)
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid authentication token signature",
            headers={"WWW-Authenticate": "Bearer"},
        )


def decode_user_payload(token: str) -> dict[str, Any]:
    """Decode and validate bearer token.
    
    Supports:
    1. Native signed HS256 JWT tokens (Nexus local email/password auth)
    2. Zero-config demo tokens for instant local verification
    3. Standard Auth0 RS256 JWT tokens
    """
    clean_token = token.strip().strip('"').strip("'")

    # 1. Check Native HS256 JWT token first
    try:
        local_payload = jwt.decode(
            clean_token,
            JWT_SECRET,
            algorithms=[JWT_ALGORITHM],
            options={"require": ["exp"]},
        )
        if "sub" in local_payload:
            email = local_payload.get("email")
            name = local_payload.get("name") or (email.split("@")[0].capitalize() if email else "User")
            return {
                "sub": local_payload["sub"],
                "email": email,
                "name": name,
                "picture": local_payload.get("picture"),
                "provider": local_payload.get("provider", "local"),
                "raw": local_payload,
            }
    except jwt.ExpiredSignatureError:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Token has expired. Please log in again.",
            headers={"WWW-Authenticate": "Bearer"},
        )
    except jwt.PyJWTError:
        pass
    except Exception as e:
        logger.debug("HS256 local token decode failed: %s", e)


    # 2. Check Demo Tokens
    # "default_user" is an internal identity, never a bearer credential
    if clean_token in DEMO_USERS and clean_token != "default_user":
        return DEMO_USERS[clean_token]
    
    if clean_token.startswith("demo-"):
        # Generic demo token parsing
        provider = "google-oauth2" if "google" in clean_token else "windowslive" if "microsoft" in clean_token else "auth0"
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
    if not is_production():
        logger.debug("Development mode: using default_user for unverified token %s...", token[:10])
        return DEMO_USERS["default_user"]

    raise HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail="Invalid or expired token",
        headers={"WWW-Authenticate": "Bearer"},
    )


_session_factory = None


def _get_session_factory():
    """Lazily build the session factory used for syncing user profiles."""
    global _session_factory
    if _session_factory is None:
        _session_factory = get_session_factory(get_engine())
    return _session_factory


def decode_verified_token(token: str) -> dict[str, Any]:
    """Validate a *real* signed session token and nothing else.

    Unlike decode_user_payload this has no demo-token or development fallbacks: an unknown or
    unsigned token is always a 401. Used where the token alone decides which account data is written to.
    """
    clean = token.strip().strip('"').strip("'")
    if clean.count(".") != 2:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid or unauthorized token",
            headers={"WWW-Authenticate": "Bearer"},
        )
    try:
        payload = jwt.decode(clean, JWT_SECRET, algorithms=[JWT_ALGORITHM], options={"require": ["exp"]})
        if payload.get("sub"):
            return payload
    except jwt.ExpiredSignatureError:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Token has expired. Please sign in again.",
            headers={"WWW-Authenticate": "Bearer"},
        )
    except jwt.PyJWTError:
        pass

    if is_auth0_configured():
        payload = verify_auth0_token(clean)  # raises 401 on any failure
        if payload.get("sub"):
            return payload

    raise HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail="Invalid or unauthorized token",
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
        auth_required = os.getenv("AUTH_REQUIRED", "false").lower() == "true" or is_production()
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
        with _get_session_factory()() as db_session:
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


# ------------------------------------------------------------------------------
# Data ownership helpers (multi-user isolation)
# ------------------------------------------------------------------------------

LEGACY_USER_ID = "default_user"


def owner_email() -> str:
    """Email of the account that owns un-attributed data (Gmail sync, legacy rows)."""
    return os.getenv("OWNER_EMAIL", "").strip().lower()


def is_owner(user: dict[str, Any]) -> bool:
    """True if this user may see legacy 'default_user' data and run the Gmail sync.

    With OWNER_EMAIL unset the legacy behaviour is kept (every account qualifies);
    set OWNER_EMAIL to lock this down in a multi-user deployment.
    """
    configured = owner_email()
    if not configured:
        return True
    return (user.get("email") or "").strip().lower() == configured


def visible_user_ids(user: dict[str, Any]) -> list[str]:
    """User ids whose rows the given account may read."""
    ids = [user.get("sub") or LEGACY_USER_ID]
    if LEGACY_USER_ID not in ids and is_owner(user):
        ids.append(LEGACY_USER_ID)
    return ids


def resolve_ingest_user_id(session: Session, raw_user_id: Optional[str]) -> str:
    """Map the free-text user id sent by the phone to a registered account id.

    The Android app sends an email address; web accounts are keyed by their auth id
    (e.g. 'local|a@b.com'). Resolving here keeps phone data attached to the right account.
    """
    from sqlalchemy import func, select

    from src.db import User

    raw = (raw_user_id or "").strip()
    if not raw or raw == LEGACY_USER_ID:
        return LEGACY_USER_ID
    user = session.scalar(select(User).where(User.auth0_id == raw))
    if user is None and "@" in raw:
        user = session.scalar(select(User).where(func.lower(User.email) == raw.lower()))
    return user.auth0_id if user else raw
