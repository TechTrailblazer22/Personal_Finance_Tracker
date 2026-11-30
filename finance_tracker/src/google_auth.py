"""Sign in with Google: check the ID token Google gave the client, then find or create the account.

The browser (Google Identity Services) and the Android app (google_sign_in) both end up with an ID token,
a JWT signed by Google. This module is the only place that trusts it, and only after verifying:

  * the signature, against Google's published keys (cached);
  * the issuer is Google, the token has not expired;
  * the audience is one of OUR client ids (GOOGLE_CLIENT_ID, comma-separated for web + Android);
  * Google vouches that the email address is verified.

Account rules (what makes this safe to combine with password accounts):

  * A Google identity is looked up by its stable Google id first, then by verified email, so someone who
    already has an account (password, or the older Auth0 Google login) keeps their data.
  * Password sign-up does not verify email. So when Google proves a mailbox owner for an account that was
    never verified, any password already on it may belong to someone else (a pre-registration squat):
    the password is removed and old sessions are ended. The real owner sets a new one with "Forgot password".
"""

from __future__ import annotations

import logging
import os
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Any, Optional

import jwt
from fastapi import HTTPException, status
from jwt import PyJWKClient
from sqlalchemy import func, select
from sqlalchemy.orm import Session

from src.db import User

logger = logging.getLogger("finance_tracker.google_auth")

GOOGLE_JWKS_URL = "https://www.googleapis.com/oauth2/v3/certs"
GOOGLE_ISSUERS = ("https://accounts.google.com", "accounts.google.com")

_jwks: Optional[PyJWKClient] = None


def client_ids() -> list[str]:
    return [c.strip() for c in os.getenv("GOOGLE_CLIENT_ID", "").split(",") if c.strip()]


def is_configured() -> bool:
    return bool(client_ids())


def _jwks_client() -> PyJWKClient:
    global _jwks
    if _jwks is None:
        _jwks = PyJWKClient(GOOGLE_JWKS_URL, cache_keys=True, max_cached_keys=8, lifespan=3600)
    return _jwks


def _unauthorized(detail: str) -> HTTPException:
    return HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail=detail)


def verify_google_id_token(id_token: str) -> dict[str, Any]:
    """The verified claims of a Google ID token, or a 401 that does not reveal why it failed."""
    if not is_configured():
        raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail="Google sign-in is not set up on this server.")
    token = (id_token or "").strip()
    if token.count(".") != 2:
        raise _unauthorized("Google sign-in failed. Please try again.")
    try:
        key = _jwks_client().get_signing_key_from_jwt(token)
        claims = jwt.decode(
            token,
            key.key,
            algorithms=["RS256"],
            audience=client_ids(),
            options={"require": ["exp", "iat", "sub", "aud", "iss"]},
            leeway=30,
        )
    except Exception as e:  # signature, audience, expiry, network to Google: all the same answer to the caller
        logger.warning("Google ID token rejected: %s", type(e).__name__)
        raise _unauthorized("Google sign-in failed. Please try again.")

    if claims.get("iss") not in GOOGLE_ISSUERS:
        raise _unauthorized("Google sign-in failed. Please try again.")
    if not claims.get("email") or claims.get("email_verified") not in (True, "true"):
        raise _unauthorized("Your Google account's email address is not verified, so it cannot be used to sign in.")
    return claims


@dataclass
class GoogleLogin:
    user: User
    is_new: bool
    password_removed: bool


def find_or_create_google_user(session: Session, claims: dict[str, Any]) -> GoogleLogin:
    """Resolve verified Google claims to an account (see the module docstring for the rules)."""
    email = str(claims["email"]).strip().lower()
    google_id = f"google|{claims['sub']}"
    name = claims.get("name") or email.split("@")[0].capitalize()
    picture = claims.get("picture")
    now = datetime.now(timezone.utc)

    user = session.scalar(select(User).where(User.auth0_id == google_id))
    is_new = False
    password_removed = False

    if user is None:
        user = session.scalar(select(User).where(func.lower(User.email) == email))
        if user is not None:
            if not user.email_verified and user.password_hash:
                user.password_hash = None
                user.session_epoch = (user.session_epoch or 0) + 1
                password_removed = True
                logger.warning("Google sign-in took over an unverified password account (id=%s)", user.id)
        else:
            user = User(auth0_id=google_id, email=email, name=name, picture=picture, provider="google", created_at=now)
            session.add(user)
            is_new = True

    user.email_verified = True
    user.last_login_at = now
    if not user.name:
        user.name = name
    if picture and (not user.picture or "dicebear" in user.picture):
        user.picture = picture
    session.commit()
    return GoogleLogin(user=user, is_new=is_new, password_removed=password_removed)
