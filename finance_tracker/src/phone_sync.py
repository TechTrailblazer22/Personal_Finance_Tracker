"""Website -> phone: ask the account's phone app to check its messages for a date window.

The website cannot reach into a phone, so it leaves a *request* here and the app, which polls while it runs,
picks it up, scans the matching SMS, uploads them as it always does, and reports back. The website watches the
request and reloads its results when the phone says it is done.

Lifecycle of a request::

    pending --(phone fetches it)--> claimed --(phone reports)--> done | failed
        \\______ older than EXPIRE_SECONDS, never finished ______> expired

A request the phone claimed but never finished (the app was closed half way) is offered again after
CLAIM_RETRY_SECONDS. "Online" means the phone asked for work in the last ONLINE_SECONDS, which is how the website
tells "your phone is checking" from "open the app".
"""

from __future__ import annotations

import hashlib
from datetime import date, datetime, timedelta, timezone
from typing import Any, Optional

from sqlalchemy import select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from src.db import AppMeta, PhoneSyncRequest

ONLINE_SECONDS = 45
CLAIM_RETRY_SECONDS = 180
EXPIRE_SECONDS = 30 * 60
DEDUPE_SECONDS = 10 * 60
ACTIVE = ("pending", "claimed")


def _now() -> datetime:
    return datetime.now(timezone.utc)


def _utc(value: datetime) -> datetime:
    return value if value.tzinfo else value.replace(tzinfo=timezone.utc)


def parse_day(value: Optional[str], name: str) -> Optional[date]:
    """'YYYY-MM-DD' (or empty) -> a date. Raises ValueError with a sentence the caller can show."""
    if not value or not str(value).strip():
        return None
    try:
        return datetime.strptime(str(value).strip()[:10], "%Y-%m-%d").date()
    except ValueError:
        raise ValueError(f"{name} must look like YYYY-MM-DD")


# ---- presence: when did this account's phone last ask for work? ----------------------------------------

def _presence_key(user_id: str) -> str:
    return "phone_poll:" + hashlib.sha1(user_id.encode("utf-8")).hexdigest()[:20]


def touch_presence(session: Session, user_id: str) -> None:
    """Record that the phone is up and asking for work right now."""
    key = _presence_key(user_id)
    stamp = _now().isoformat()
    row = session.get(AppMeta, key)
    if row is None:
        session.add(AppMeta(key=key, value=stamp))
        try:
            session.flush()
            return
        except IntegrityError:  # two polls created it at once
            session.rollback()
            row = session.get(AppMeta, key)
    if row is not None:
        row.value = stamp


def last_poll(session: Session, user_id: str) -> Optional[datetime]:
    row = session.get(AppMeta, _presence_key(user_id))
    if row is None:
        return None
    try:
        return _utc(datetime.fromisoformat(row.value))
    except ValueError:
        return None


def is_online(polled_at: Optional[datetime], now: Optional[datetime] = None) -> bool:
    return polled_at is not None and ((now or _now()) - polled_at).total_seconds() <= ONLINE_SECONDS


# ---- requests ------------------------------------------------------------------------------------------

def effective_status(req: PhoneSyncRequest, now: Optional[datetime] = None) -> str:
    """The stored status, with the two time-based rules applied (a stale claim is pending again; old = expired)."""
    now = now or _now()
    if req.status not in ACTIVE:
        return req.status
    if (now - _utc(req.created_at)).total_seconds() > EXPIRE_SECONDS:
        return "expired"
    if req.status == "claimed" and req.claimed_at is not None and (now - _utc(req.claimed_at)).total_seconds() > CLAIM_RETRY_SECONDS:
        return "pending"
    return req.status


def create_request(
    session: Session, user_id: str, start: Optional[date], end: Optional[date]
) -> tuple[PhoneSyncRequest, bool]:
    """Ask the phone to check [start, end] (inclusive, either end open). Returns (request, created).

    The same window asked again while it is still being worked on is the same request, so pressing Search
    twice does not make the phone scan twice.
    """
    if start and end and end < start:
        raise ValueError("end_date must not be before start_date")
    s = start.isoformat() if start else None
    e = end.isoformat() if end else None

    now = _now()
    recent = session.scalars(
        select(PhoneSyncRequest)
        .where(PhoneSyncRequest.user_id == user_id, PhoneSyncRequest.status.in_(ACTIVE))
        .order_by(PhoneSyncRequest.id.desc())
    ).all()
    for existing in recent:
        if (
            existing.start_date == s
            and existing.end_date == e
            and (now - _utc(existing.created_at)).total_seconds() <= DEDUPE_SECONDS
            and effective_status(existing, now) in ACTIVE
        ):
            return existing, False

    req = PhoneSyncRequest(user_id=user_id, start_date=s, end_date=e, status="pending")
    session.add(req)
    session.flush()
    return req, True


def claim_pending(session: Session, user_id: str) -> list[PhoneSyncRequest]:
    """Hand the phone the work it should do now, oldest first, and mark it claimed."""
    now = _now()
    claimed: list[PhoneSyncRequest] = []
    rows = session.scalars(
        select(PhoneSyncRequest)
        .where(PhoneSyncRequest.user_id == user_id, PhoneSyncRequest.status.in_(ACTIVE))
        .order_by(PhoneSyncRequest.id.asc())
    ).all()
    for req in rows:
        if effective_status(req, now) == "pending":
            req.status = "claimed"
            req.claimed_at = now
            claimed.append(req)
    return claimed


def complete(session: Session, req: PhoneSyncRequest, ok: bool, imported: int, message: Optional[str]) -> None:
    req.status = "done" if ok else "failed"
    req.completed_at = _now()
    req.imported = max(0, int(imported or 0))
    req.message = (message or "")[:200] or None


def serialize(req: PhoneSyncRequest, polled_at: Optional[datetime], now: Optional[datetime] = None) -> dict[str, Any]:
    now = now or _now()
    return {
        "id": req.id,
        "status": effective_status(req, now),
        "start_date": req.start_date,
        "end_date": req.end_date,
        "imported": req.imported or 0,
        "message": req.message,
        "phone_online": is_online(polled_at, now),
        "phone_last_seen": polled_at.isoformat() if polled_at else None,
        "age_seconds": max(0, int((now - _utc(req.created_at)).total_seconds())),
    }
