"""Small in-memory rate limiter for the sign-in endpoints.

Counts attempts per key in a sliding window. State lives in the process, so on a single web instance it
stops password guessing and email flooding; with several instances each enforces its own limit, which is
still a useful ceiling. It is intentionally not stored in the database (which may be recreated).
"""

from __future__ import annotations

import os
import threading
import time
from collections import defaultdict, deque

from fastapi import HTTPException, Request, status

_lock = threading.Lock()
_hits: dict[str, deque[float]] = defaultdict(deque)


def client_ip(request: Request) -> str:
    """The caller's address. Behind Render's proxy it is the first entry of X-Forwarded-For."""
    forwarded = request.headers.get("x-forwarded-for", "")
    if forwarded:
        return forwarded.split(",")[0].strip() or "unknown"
    return request.client.host if request.client else "unknown"


def reset() -> None:
    """Forget every count (tests)."""
    with _lock:
        _hits.clear()


def hit(bucket: str, key: str, limit: int, window_seconds: int, *, detail: str = "Too many attempts. Please wait a few minutes and try again.") -> None:
    """Record one attempt; raise 429 when [key] has made more than [limit] in the last [window_seconds]."""
    if os.getenv("RATE_LIMIT_DISABLED", "").lower() in ("1", "true", "yes"):
        return
    now = time.monotonic()
    name = f"{bucket}:{key.lower()}"
    with _lock:
        q = _hits[name]
        while q and now - q[0] > window_seconds:
            q.popleft()
        if len(q) >= limit:
            retry = max(1, int(window_seconds - (now - q[0])))
            raise HTTPException(
                status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                detail=detail,
                headers={"Retry-After": str(retry)},
            )
        q.append(now)
        if len(_hits) > 20_000:  # bound memory: drop keys that have gone quiet
            for k in [k for k, v in _hits.items() if not v or now - v[-1] > window_seconds]:
                _hits.pop(k, None)


def clear(bucket: str, key: str) -> None:
    """Forget one key (after a successful sign-in, so a legitimate user is not penalised for earlier typos)."""
    with _lock:
        _hits.pop(f"{bucket}:{key.lower()}", None)
