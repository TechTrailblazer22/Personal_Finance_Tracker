"""FastAPI REST API for Personal Finance Tracker Android Notification Integration.

Endpoints:
- GET /health: Health check and service status.
- POST /notifications: Ingests Android payment notifications, validates bearer token,
  enforces privacy guarantees (no raw text stored), filters OTPs and non-transactions,
  parses financial transactions, categorizes, and persists to SQLite.
"""

from __future__ import annotations

from collections import Counter
from contextlib import asynccontextmanager
from datetime import datetime, timedelta, timezone
import hashlib
import json
import logging
import os
import re
import secrets
import sqlite3
import threading
import time
import urllib.parse
from typing import Any, AsyncGenerator, Optional, Union

from dotenv import load_dotenv
from fastapi import Depends, FastAPI, File, Form, Header, HTTPException, Query, Request, Response, UploadFile, status
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel, Field
from sqlalchemy import String, case, cast, delete, func, or_, select, update
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from src.categorizer import Categorizer, VALID_CATEGORIES
from src.auth import (
    create_access_token,
    decode_verified_token,
    get_current_user,
    get_optional_user,
    hash_password,
    is_auth0_configured,
    is_owner,
    resolve_ingest_user_id,
    verify_password,
    visible_user_ids,
)
from src.parsers.statement_parser import BankStatementParser, get_sample_csv_template
from src.deduplicator import deduplicate_and_save
from src.db import (
    Bill,
    Investment,
    ProcessedEmail,
    ProcessedNotification,
    SqlVerdictStore,
    Subscription,
    Transaction,
    User,
    get_db_path,
    get_engine,
    get_instance_id,
    get_session_factory,
    get_user_by_auth0_id,
    init_db,
    is_notification_processed,
    record_processed_notification,
    save_bill_from_record,
    save_investment_from_record,
    save_transaction,
)
from src.bills import parse_due_reminder, upsert_sms_bill
from src.cashflow import flow_kind, user_own_names
from src.dashboard import compute_dashboard
from src.insights import InsightsEngine
from src.llm_fallback import OllamaFallbackParser
from src.models import TransactionRecord
from src.notifier import Notifier
from src.parsers.notifications.registry import NotificationParserRegistry
from src.parsers.sms_rules import IST
from src.parsers.sms_verifier import SmsVerifier

load_dotenv()
logger = logging.getLogger("finance_tracker.api")
logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
)

# ------------------------------------------------------------------------------
# Dependencies & Shared Components
# ------------------------------------------------------------------------------

engine = get_engine()
SessionLocal = get_session_factory(engine)
registry = NotificationParserRegistry()
categorizer = Categorizer()
notifier = Notifier()
sms_verifier = SmsVerifier()



def get_db_session() -> Any:
    """Yield database session with cleanup."""
    session = SessionLocal()
    try:
        yield session
    finally:
        session.close()


@asynccontextmanager
async def lifespan(app: FastAPI) -> AsyncGenerator[None, None]:
    """Lifespan event handler initializing database and migrations."""
    logger.info("Starting up Finance Tracker API...")
    init_db(engine)
    yield
    logger.info("Shutting down Finance Tracker API...")


app = FastAPI(
    title="Finance Tracker Notification Ingestion API",
    description="Secure, privacy-first ingestion of Android payment notifications.",
    version="1.0.0",
    lifespan=lifespan,
)

app.add_middleware(
    CORSMiddleware,
    allow_origins=[
        "https://aditya-finance-frontend.onrender.com",
        "http://localhost:5173",
        "http://localhost:3000",
        "http://localhost:8501",
        "http://127.0.0.1:5173",
    ],
    allow_origin_regex=r"https://.*\.onrender\.com",
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)


@app.middleware("http")
async def never_cache_api_responses(request: Request, call_next: Any) -> Response:
    """Finance data changes whenever a phone imports; browsers and proxies must always refetch it."""
    response = await call_next(request)
    if request.url.path.startswith("/api/"):
        response.headers.setdefault("Cache-Control", "no-store")
    return response


# ------------------------------------------------------------------------------
# Request Schemas
# ------------------------------------------------------------------------------

class NotificationPayload(BaseModel):
    """Pydantic model validating incoming Android notification data."""

    package_name: str = Field(
        ...,
        description="Android application package name (e.g. com.google.android.apps.nbu.paisa.user)",
    )
    title: Optional[str] = Field(
        default="",
        description="Notification title text",
    )
    text: Optional[str] = Field(
        default="",
        description="Notification body message text",
    )
    big_text: Optional[str] = Field(
        default=None,
        description="Optional expanded big text payload",
    )
    posted_at: int = Field(
        ...,
        description="Notification post time in epoch milliseconds",
    )
    notification_key: Optional[str] = Field(
        default="",
        description="Android system Notification key or ID",
    )
    device_id: Optional[str] = Field(
        default="",
        description="Device identifier",
    )
    user_id: Optional[str] = Field(
        default="default_user",
        description="User email or identifier linking this notification to their dashboard account",
    )


# ------------------------------------------------------------------------------
# Authentication Dependency
# ------------------------------------------------------------------------------

def verify_ingest_auth(authorization: Optional[str] = Header(None)) -> Optional[str]:
    """Authenticate a phone upload. Returns the signed-in user's id, or None for the legacy shared token.

    Two credentials are accepted:
      * a user session token (what the app sends once signed in): the account comes from the token itself,
        so a client can never write into someone else's account by naming their email;
      * the shared API_TOKEN (older installs): the account then comes from the payload's free-text user_id.
    """
    try:
        verify_api_token(authorization)
        return None
    except HTTPException as shared_token_error:
        parts = (authorization or "").split(" ", 1)
        if len(parts) == 2 and parts[0].lower() == "bearer" and parts[1].count(".") == 2:
            return decode_verified_token(parts[1])["sub"]
        raise shared_token_error


def verify_api_token(authorization: Optional[str] = Header(None)) -> bool:
    """Validate Bearer token in constant time using secrets.compare_digest.

    Rejects unauthorized or missing tokens with HTTP 401.
    """
    if not authorization:
        logger.warning("Rejected notification request: missing Authorization header")
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Missing Authorization header",
            headers={"WWW-Authenticate": "Bearer"},
        )

    parts = authorization.split(" ", 1)
    if len(parts) != 2 or parts[0].lower() != "bearer":
        logger.warning("Rejected notification request: malformed Authorization header")
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid Authorization header format. Expected 'Bearer <token>'",
            headers={"WWW-Authenticate": "Bearer"},
        )

    provided_token = parts[1].strip()
    expected_token = os.getenv("API_TOKEN", "")

    if not expected_token or not secrets.compare_digest(provided_token, expected_token):
        logger.warning("Rejected notification request: invalid API token")
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid or unauthorized API token",
            headers={"WWW-Authenticate": "Bearer"},
        )

    return True


# ------------------------------------------------------------------------------
# Endpoints
# ------------------------------------------------------------------------------

@app.get("/health", tags=["System"])
def health_check(session: Session = Depends(get_db_session)) -> dict[str, Any]:
    """Health check endpoint to test backend connectivity."""
    db_status = "connected"
    try:
        from sqlalchemy import text
        session.execute(text("SELECT 1"))
    except Exception as e:
        logger.error("Health check DB probe failed: %s", e)
        db_status = "error"

    return {
        "status": "ok",
        "version": "1.0.0",
        "timestamp": datetime.now(timezone.utc).isoformat(),
        "database": db_status,
        "allowlisted_apps_count": len(registry.allowlisted_packages),
    }


@app.post("/notifications", tags=["Notifications"])
@app.post("/api/notifications", tags=["Notifications"])
def receive_notification(
    payload: NotificationPayload,
    token_user_id: Optional[str] = Depends(verify_ingest_auth),
    session: Session = Depends(get_db_session),
) -> dict[str, Any]:
    """Ingest and process payment notifications from Android listener service.

    PRIVACY GUARANTEE:
    Raw notification message text is NEVER stored in database tables or logs.
    Only extracted financial fields + SHA-256 hash are recorded.
    """
    pkg = payload.package_name.strip()
    title = (payload.title or "").strip()
    raw_text = (payload.big_text or payload.text or "").strip()
    posted_ms = payload.posted_at
    notif_key = (payload.notification_key or "").strip()
    device_id = (payload.device_id or "").strip()

    # Resolve the phone's free-text user id (an email) to the registered account id
    ingest_user_id = token_user_id or resolve_ingest_user_id(session, payload.user_id)

    # 1. Compute SHA-256 idempotency hash: (package_name + notification_key + text)
    # Non-legacy users are salted so identical alerts from two accounts never collide.
    idempotency_raw = f"{pkg}|{notif_key}|{raw_text or title}"
    if ingest_user_id != "default_user":
        idempotency_raw += f"|{ingest_user_id}"
    notif_hash = hashlib.sha256(idempotency_raw.encode("utf-8")).hexdigest()

    # 2. Idempotency Check: Drop repeated identical notifications
    if is_notification_processed(session, notif_hash):
        logger.info("Ignored duplicate notification: hash=%s (pkg=%s)", notif_hash[:10], pkg)
        return {
            "status": "duplicate",
            "message": "Notification already processed",
            "hash": notif_hash,
        }

    # 3. Allowlist Check: Ignore apps not explicitly configured
    if not registry.is_allowlisted(pkg):
        logger.info("Ignored non-allowlisted package: %s", pkg)
        record_processed_notification(
            session=session,
            notification_hash=notif_hash,
            package_name=pkg,
            posted_at_ms=posted_ms,
            status="ignored_not_allowlisted",
            notification_key=notif_key,
            device_id=device_id,
        )
        session.commit()
        return {
            "status": "ignored",
            "reason": "package_not_allowlisted",
        }

    # 4. OTP Detection: NEVER STORE OTPs. Discard immediately before parsing
    if registry.is_otp(title, raw_text):
        logger.info("Detected OTP notification from %s. Discarding immediately for privacy.", pkg)
        record_processed_notification(
            session=session,
            notification_hash=notif_hash,
            package_name=pkg,
            posted_at_ms=posted_ms,
            status="ignored_otp",
            notification_key=notif_key,
            device_id=device_id,
        )
        session.commit()
        return {
            "status": "ignored",
            "reason": "otp_detected",
        }

    # 5. Non-transaction filter: ignore promotional scratch cards, cashback offers, reminders
    if registry.is_ignored_non_transaction(title, raw_text):
        logger.info("Ignored non-transaction promotional notification from %s", pkg)
        record_processed_notification(
            session=session,
            notification_hash=notif_hash,
            package_name=pkg,
            posted_at_ms=posted_ms,
            status="ignored_non_transaction",
            notification_key=notif_key,
            device_id=device_id,
        )
        session.commit()
        return {
            "status": "ignored",
            "reason": "non_transaction",
        }

    # 6. Parse Transaction using modular app parser (or Ollama fallback)
    record, parser_used = registry.parse(
        package_name=pkg,
        title=title,
        text=raw_text,
        posted_at_ms=posted_ms,
        notification_hash=notif_hash,
    )

    if not record:
        logger.info("Notification from %s could not be parsed as a financial transaction", pkg)
        record_processed_notification(
            session=session,
            notification_hash=notif_hash,
            package_name=pkg,
            posted_at_ms=posted_ms,
            status="ignored_not_financial",
            notification_key=notif_key,
            device_id=device_id,
            parser_used=parser_used,
        )
        session.commit()
        return {
            "status": "ignored",
            "reason": "not_financial",
        }

    # 7. Apply Rule-based Categorization
    record.category = categorizer.categorize(
        merchant=record.merchant,
        text_context=f"{record.merchant} {record.extra_details or ''}",
        type_hint=record.type,
    )

    # 8. Persist to Database with Cross-Source Deduplication
    try:
        record.user_id = ingest_user_id
        if not record.extra_details:
            record.extra_details = {}
        record.extra_details["notification_key"] = notif_key
        record.extra_details["posted_at_ms"] = posted_ms

        txn, is_merged = deduplicate_and_save(session, record, user_id=record.user_id)
        if record.type == "bill":
            save_bill_from_record(session, record, user_id=record.user_id)
        elif record.type == "investment":
            save_investment_from_record(session, record, user_id=record.user_id)

        record_processed_notification(
            session=session,
            notification_hash=notif_hash,
            package_name=pkg,
            posted_at_ms=posted_ms,
            status="parsed",
            notification_key=notif_key,
            device_id=device_id,
            parser_used=parser_used,
        )
        session.commit()

        # 9. Multi-Channel Phone Alert (ntfy.sh / Telegram / Desktop)
        try:
            notifier.notify_transaction(
                record=record,
                is_merged=is_merged,
                source_name=pkg.split(".")[-1].capitalize(),
            )
        except Exception as alert_err:
            logger.warning("Failed to dispatch phone alert: %s", alert_err)

        logger.info(
            "Successfully %s transaction: %s ₹%.2f (%s) sources=%s",
            "merged" if is_merged else "saved",
            txn.type.upper(),
            txn.amount,
            txn.merchant,
            txn.sources,
        )

        return {
            "status": "processed",
            "merged": is_merged,
            "transaction": {
                "date": txn.date,
                "amount": txn.amount,
                "currency": txn.currency,
                "type": txn.type,
                "merchant": txn.merchant,
                "account_last4": txn.account_last4,
                "category": txn.category,
                "source": txn.source,
                "sources": txn.sources,
                "confidence": txn.confidence,
                "upi_ref": txn.upi_ref,
                "notification_hash": txn.notification_hash,
            },
        }

    except Exception as e:
        session.rollback()
        logger.error("Failed to commit notification transaction: %s", e)
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Failed to save notification transaction",
        )


@app.post("/alerts/test")
async def trigger_test_alert(
    token_user_id: Optional[str] = Depends(verify_ingest_auth),
) -> dict[str, Any]:
    """Trigger a test push notification to verify phone connectivity."""
    results = notifier.send_test_alert()
    return {
        "status": "ok",
        "topic": notifier.ntfy_topic,
        "results": results,
    }


# ------------------------------------------------------------------------------
# REST API for React Frontend
# ------------------------------------------------------------------------------

class CategoryUpdateRequest(BaseModel):
    category: str


class ChatQueryRequest(BaseModel):
    query: str


def _format_date_info(date_str: str) -> dict[str, str]:
    """Extract standard date, month, and week keys for analytics."""
    clean = (date_str or "").replace("Z", "").split("+")[0]
    dt = None
    for fmt in ("%Y-%m-%dT%H:%M:%S", "%Y-%m-%d %H:%M:%S", "%Y-%m-%d"):
        try:
            target = clean[:19] if ("T" in clean or " " in clean) else clean[:10]
            dt = datetime.strptime(target, fmt)
            break
        except Exception:
            pass
    if dt:
        return {
            "date": dt.strftime("%Y-%m-%d"),
            "datetime": dt.strftime("%Y-%m-%d %H:%M"),
            "month_key": dt.strftime("%Y-%m"),
            "month_label": dt.strftime("%B %Y"),
            "week_key": dt.strftime("%Y-W%W"),
            "week_label": f"Week {dt.strftime('%W')}, {dt.strftime('%Y')}",
        }
    return {
        "date": date_str,
        "datetime": date_str,
        "month_key": "Unknown",
        "month_label": "Unknown",
        "week_key": "Unknown",
        "week_label": "Unknown",
    }


def _display_when(r: Transaction) -> tuple[str, Optional[str]]:
    """(display date, 'HH:MM' or None) in Indian time.

    SMS rows carry an explicit txn_time. Notification rows store a UTC timestamp in `date`, which is
    converted so date and time agree. Email, statement and manual rows are date-only: no time.
    """
    dt_info = _format_date_info(r.date)
    if r.txn_time:
        return dt_info["date"], r.txn_time[:5]
    raw = (r.date or "").replace("Z", "").split("+")[0]
    if "T" in raw or " " in raw:
        try:
            parsed = datetime.strptime(raw[:19].replace("T", " "), "%Y-%m-%d %H:%M:%S").replace(tzinfo=timezone.utc)
            local = parsed.astimezone(IST)
            return local.strftime("%Y-%m-%d"), local.strftime("%H:%M")
        except ValueError:
            pass
    return dt_info["date"], None


class PeriodTotals:
    """Credit / debit / net totals using the same definitions as the Overview page.

    Spend is debit + bill, income is credit. Investments (IPO, SIP) are tracked separately so
    they do not distort net: net = credit - debit.
    """

    def __init__(self) -> None:
        self.credit = 0.0
        self.debit = 0.0
        self.invested = 0.0
        self.credit_count = 0
        self.debit_count = 0
        self.invested_count = 0

    def add(self, txn_type: Optional[str], amount: float, count: int = 1) -> None:
        if txn_type == "credit":
            self.credit += amount
            self.credit_count += count
        elif txn_type in ("debit", "bill"):
            self.debit += amount
            self.debit_count += count
        elif txn_type == "investment":
            self.invested += amount
            self.invested_count += count

    def as_dict(self) -> dict[str, Any]:
        return {
            "total_credit": round(self.credit, 2),
            "total_debit": round(self.debit, 2),
            "net": round(self.credit - self.debit, 2),
            "total_invested": round(self.invested, 2),
            "credit_count": self.credit_count,
            "debit_count": self.debit_count,
            "invested_count": self.invested_count,
            "count": self.credit_count + self.debit_count + self.invested_count,
        }


def _txn_to_item(r: Transaction) -> dict[str, Any]:
    """Serialize a Transaction row into the dict shape the web app consumes."""
    dt_info = _format_date_info(r.date)
    display_date, display_time = _display_when(r)
    return {
        "id": r.id,
        "date": r.date,
        "display_date": display_date,
        "time": display_time,
        "datetime": f"{display_date} {display_time}" if display_time else dt_info["datetime"],
        "month_key": dt_info["month_key"],
        "month_label": dt_info["month_label"],
        "week_key": dt_info["week_key"],
        "week_label": dt_info["week_label"],
        "amount": float(r.amount),
        "currency": r.currency or "INR",
        "type": r.type,
        "merchant": r.merchant,
        "category": r.category or "Other",
        "account_last4": r.account_last4 or "----",
        "source": r.source or "email",
        "sources": r.sources or r.source or "email",
        "source_badge": _format_source_badge(r.sources or r.source),
        "upi_ref": r.upi_ref or "----",
        "confidence": r.confidence or "high",
    }


def _merchant_key() -> Any:
    """Payees are compared ignoring case and surrounding spaces ('SWIGGY ' == 'Swiggy')."""
    return func.lower(func.trim(Transaction.merchant))


def _parse_day(value: Optional[str], name: str) -> Optional[Any]:
    if not value or not value.strip():
        return None
    try:
        return datetime.strptime(value.strip()[:10], "%Y-%m-%d").date()
    except ValueError:
        raise HTTPException(status_code=400, detail=f"{name} must look like YYYY-MM-DD")


def _get_owned_row(session: Session, model: Any, row_id: int, current_user: dict) -> Any:
    """Load a row by id, hiding it (404) unless it belongs to the caller."""
    row = session.get(model, row_id)
    if not row or row.user_id not in visible_user_ids(current_user):
        raise HTTPException(status_code=404, detail="Record not found")
    return row


def _format_source_badge(sources_val: Optional[str]) -> str:
    s = str(sources_val or "").lower()
    if "statement" in s:
        return "📄 Statement"
    elif "both" in s or ("email" in s and ("notification" in s or "sms" in s or "mobile" in s)):
        return "⚡ Unified"
    elif "notification" in s or "sms" in s or "mobile" in s:
        return "📱 Mobile"
    elif "manual" in s:
        return "✍️ Manual"
    elif "email" in s or "gmail" in s:
        return "✉️ Gmail"
    else:
        return "📱 Mobile"


def _get_listener_health_dict(session: Session) -> dict[str, Any]:
    total_notifs = session.scalar(select(func.count(ProcessedNotification.id))) or 0
    latest_notif = session.scalars(
        select(ProcessedNotification).order_by(ProcessedNotification.posted_at_ms.desc()).limit(1)
    ).first()

    if not latest_notif or latest_notif.posted_at_ms <= 0:
        return {
            "status": "pending",
            "title": "Ready • Waiting for Alerts",
            "message": "No notifications captured yet",
            "last_seen_str": "Never",
            "total_count": total_notifs,
            "hint": "Waiting for your first transaction alert.",
            "latest_package": None,
        }

    last_epoch_ms = latest_notif.posted_at_ms
    last_dt = datetime.fromtimestamp(last_epoch_ms / 1000.0, tz=timezone.utc)
    now_utc = datetime.now(timezone.utc)
    time_diff = now_utc - last_dt

    total_seconds = max(0, int(time_diff.total_seconds()))
    if total_seconds < 60:
        time_ago = "Just now"
    elif total_seconds < 3600:
        time_ago = f"{total_seconds // 60}m ago"
    elif total_seconds < 86400:
        time_ago = f"{total_seconds // 3600}h ago"
    else:
        time_ago = f"{time_diff.days}d ago"

    if time_diff <= timedelta(hours=24):
        status = "active"
        title = "Active • Receiving Alerts"
        hint = "Listener is actively capturing payment notifications."
    elif time_diff <= timedelta(days=7):
        status = "idle"
        title = "Idle • Waiting for Transactions"
        hint = "No payment alerts received today. Updates automatically on next transaction."
    else:
        status = "warning"
        title = "Inactive • No Alerts (>7d)"
        hint = "Check notification access in Android companion settings."

    return {
        "status": status,
        "title": title,
        "message": title,
        "last_seen_str": f"{last_dt.strftime('%b %d, %H:%M')} ({time_ago})",
        "total_count": total_notifs,
        "hint": hint,
        "latest_package": latest_notif.package_name,
    }


@app.get("/api/health", tags=["Frontend API"])
def api_health(
    session: Session = Depends(get_db_session),
    current_user: Optional[dict] = Depends(get_optional_user),
) -> dict[str, Any]:
    """Extended health endpoint with system statistics (scoped to the caller when signed in)."""
    tx_stmt = select(func.count(Transaction.id))
    if current_user:
        tx_stmt = tx_stmt.where(Transaction.user_id.in_(visible_user_ids(current_user)))
    tx_count = session.scalar(tx_stmt) or 0
    em_count = session.scalar(select(func.count(ProcessedEmail.id))) or 0
    pn_count = session.scalar(select(func.count(ProcessedNotification.id))) or 0
    listener = _get_listener_health_dict(session)

    return {
        "status": "ok",
        "database": "connected",
        "timestamp": datetime.now(timezone.utc).isoformat(),
        # Changes if the database was recreated (a host that loses its disk): clients use it to upload again
        "instance_id": get_instance_id(session),
        "stats": {
            "transactions": tx_count,
            "processed_emails": em_count,
            "processed_notifications": pn_count,
        },
        "listener": listener,
    }


@app.get("/api/listener/health", tags=["Frontend API"])
def api_listener_health(session: Session = Depends(get_db_session)) -> dict[str, Any]:
    """Retrieve detailed Android Companion listener service health."""
    return _get_listener_health_dict(session)


@app.post("/api/demo/seed", tags=["Frontend API"])
def api_seed_sample_data(
    current_user: dict = Depends(get_current_user),
    session: Session = Depends(get_db_session),
) -> dict[str, Any]:
    """Seed realistic initial transactions and subscriptions for onboarding preview."""
    user_id = current_user.get("sub", "default_user")
    now = datetime.now(timezone.utc)
    today_str = now.strftime("%Y-%m-%d")

    sample_txns = [
        {
            "amount": 420.0,
            "merchant": "Swiggy",
            "category": "Food",
            "type": "debit",
            "source": "notification",
            "sources": "notification",
            "account_last4": "4321",
            "upi_ref": "UPI49182039481",
        },
        {
            "amount": 1299.0,
            "merchant": "Amazon India",
            "category": "Shopping",
            "type": "debit",
            "source": "email",
            "sources": "email",
            "account_last4": "1234",
            "upi_ref": "AXIS9381029384",
        },
        {
            "amount": 250.0,
            "merchant": "Chai Point",
            "category": "Food",
            "type": "debit",
            "source": "notification",
            "sources": "notification",
            "account_last4": "4321",
            "upi_ref": "UPI58291029384",
        },
        {
            "amount": 340.0,
            "merchant": "Uber",
            "category": "Travel",
            "type": "debit",
            "source": "notification",
            "sources": "notification",
            "account_last4": "1234",
            "upi_ref": "UPI29183746592",
        },
        {
            "amount": 45000.0,
            "merchant": "Tech Corp Salary",
            "category": "Other",
            "type": "credit",
            "source": "email",
            "sources": "email",
            "account_last4": "1234",
            "upi_ref": "NEFT8391029384",
        },
    ]

    added = 0
    for s in sample_txns:
        dedup_raw = f"{user_id}|{today_str}|{s['amount']}|{s['merchant']}|{s['type']}"
        dedup_h = hashlib.sha256(dedup_raw.encode("utf-8")).hexdigest()

        exists = session.scalar(select(Transaction.id).where(Transaction.dedup_hash == dedup_h))
        if not exists:
            txn = Transaction(
                user_id=user_id,
                date=today_str,
                amount=s["amount"],
                currency="INR",
                type=s["type"],
                merchant=s["merchant"],
                account_last4=s["account_last4"],
                category=s["category"],
                source=s["source"],
                sources=s["sources"],
                upi_ref=s["upi_ref"],
                confidence="high",
                dedup_hash=dedup_h,
            )
            session.add(txn)
            added += 1

    session.commit()
    return {
        "status": "ok",
        "message": f"Added {added} sample transactions to your account",
        "added_count": added,
    }


# ------------------------------------------------------------------------------
# Authentication & Identity Endpoints
# ------------------------------------------------------------------------------
# Authentication & Identity Endpoints
# ------------------------------------------------------------------------------

class RegisterRequest(BaseModel):
    name: Optional[str] = Field(default="", description="Full Name of the user")
    email: str = Field(..., description="User email address")
    password: str = Field(..., description="Password (at least 6 characters)")


class LoginRequest(BaseModel):
    email: str = Field(..., description="User email address")
    password: str = Field(..., description="User password")


@app.post("/api/auth/register", tags=["Authentication"])
def api_auth_register(
    req: RegisterRequest,
    session: Session = Depends(get_db_session),
) -> dict[str, Any]:
    """Register a new personal finance account."""
    clean_email = req.email.strip().lower()
    if not clean_email or "@" not in clean_email:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Please provide a valid email address.",
        )
    if len(req.password) < 6:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Password must be at least 6 characters long.",
        )

    # Check if an account already exists with this email
    existing_user = session.scalar(select(User).where(func.lower(User.email) == clean_email))
    if existing_user:
        logger.info("Registration rejected: User %s already has an account", clean_email)
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="You already have an account with this email. Please log in.",
        )

    # Securely hash password using PBKDF2-HMAC-SHA256 with 16-byte cryptographic salt
    pwd_hash = hash_password(req.password)
    display_name = req.name.strip() if req.name and req.name.strip() else clean_email.split("@")[0].capitalize()
    auth0_id = f"local|{clean_email}"
    avatar_url = f"https://api.dicebear.com/7.x/bottts/svg?seed={urllib.parse.quote(clean_email)}"
    now = datetime.now(timezone.utc)

    new_user = User(
        auth0_id=auth0_id,
        email=clean_email,
        name=display_name,
        picture=avatar_url,
        provider="local",
        password_hash=pwd_hash,
        created_at=now,
        last_login_at=now,
    )
    session.add(new_user)
    session.commit()
    logger.info("Successfully registered new user: %s (id=%s)", clean_email, new_user.id)

    token_payload = {
        "sub": auth0_id,
        "email": clean_email,
        "name": display_name,
        "picture": avatar_url,
        "provider": "local",
    }
    access_token = create_access_token(token_payload)

    return {
        "status": "registered",
        "message": "Account created successfully",
        "token": access_token,
        "user": token_payload,
        "is_new_user": True,
    }


@app.post("/api/auth/login", tags=["Authentication"])
def api_auth_login(
    req: LoginRequest,
    session: Session = Depends(get_db_session),
) -> dict[str, Any]:
    """Authenticate existing user with email and password."""
    clean_email = req.email.strip().lower()
    if not clean_email:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Please enter your email address.",
        )

    # Lookup account
    user = session.scalar(select(User).where(func.lower(User.email) == clean_email))
    if not user:
        logger.info("Login failed: email %s not found", clean_email)
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="No account found with this email. Please sign up.",
        )

    # Verify password hash
    if not verify_password(user.password_hash, req.password):
        logger.warning("Login failed: incorrect password for %s", clean_email)
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Incorrect password. Please try again.",
        )

    user.last_login_at = datetime.now(timezone.utc)
    session.commit()

    display_name = user.name or clean_email.split("@")[0].capitalize()
    avatar_url = user.picture or f"https://api.dicebear.com/7.x/bottts/svg?seed={urllib.parse.quote(clean_email)}"
    auth0_id = user.auth0_id or f"local|{clean_email}"

    token_payload = {
        "sub": auth0_id,
        "email": user.email,
        "name": display_name,
        "picture": avatar_url,
        "provider": user.provider or "local",
    }
    access_token = create_access_token(token_payload)
    logger.info("User authenticated successfully: %s", clean_email)

    return {
        "status": "authenticated",
        "message": "Logged in successfully",
        "token": access_token,
        "user": token_payload,
        "is_new_user": False,
    }


class SetPasswordRequest(BaseModel):
    new_password: str = Field(..., description="New password (at least 6 characters)")
    current_password: Optional[str] = Field(default=None, description="Required if a password is already set")


@app.put("/api/auth/password", tags=["Authentication"])
def api_set_password(
    req: SetPasswordRequest,
    current_user: dict = Depends(get_current_user),
    session: Session = Depends(get_db_session),
) -> dict[str, Any]:
    """Set or change the password used to sign in to the mobile app.

    Google/Microsoft accounts have no password, so this is how they get one. Being signed in (proving
    ownership of the account) is required, and an existing password must be confirmed to change it.
    """
    if len(req.new_password) < 6:
        raise HTTPException(status_code=400, detail="Password must be at least 6 characters long.")

    user = get_user_by_auth0_id(session, current_user.get("sub", ""))
    if user is None or not user.email:
        raise HTTPException(status_code=404, detail="Account not found. Sign in again and retry.")

    if user.password_hash and not verify_password(user.password_hash, req.current_password or ""):
        raise HTTPException(status_code=401, detail="Current password is incorrect.")

    user.password_hash = hash_password(req.new_password)
    session.commit()
    logger.info("Password set for user id=%s", user.id)
    return {"status": "success", "email": user.email, "message": "App password saved. Sign in to the app with this email and password."}


@app.get("/api/auth/config", tags=["Authentication"])
def api_auth_config() -> dict[str, Any]:
    """Return public Auth0 domain/client_id configuration for frontend setup."""
    domain = os.getenv("AUTH0_DOMAIN", "").strip().rstrip("/")
    client_id = os.getenv("AUTH0_CLIENT_ID", "").strip()
    audience = os.getenv("AUTH0_AUDIENCE", "").strip()
    is_live = bool(domain and client_id and "your-tenant" not in domain and "placeholder" not in domain)
    return {
        "configured": is_live,
        "domain": domain if is_live else "",
        "clientId": client_id if is_live else "",
        "audience": audience,
        "demoModeAvailable": True,
    }


@app.get("/api/auth/me", tags=["Authentication"])
def api_auth_me(
    current_user: dict = Depends(get_current_user),
    session: Session = Depends(get_db_session),
) -> dict[str, Any]:
    """Return authenticated profile information for current session."""
    auth0_id = current_user.get("sub", "")
    user_record = get_user_by_auth0_id(session, auth0_id)
    is_new = False
    if user_record and user_record.created_at:
        now_utc = datetime.now(timezone.utc)
        created_utc = user_record.created_at if user_record.created_at.tzinfo else user_record.created_at.replace(tzinfo=timezone.utc)
        is_new = (now_utc - created_utc).total_seconds() < 60

    return {
        "status": "authenticated",
        "user": current_user,
        "is_new_user": is_new,
    }


# ------------------------------------------------------------------------------
# Financial Core Endpoints
# ------------------------------------------------------------------------------

def _excluded_from_home(session: Session, filters: list[Any], current_user: dict) -> dict[str, Any]:
    """How much of the matching debits and credits the Home dashboard does not count as spending or income:
    payments to yourself and credit-card bill payments. Shown beside the totals so the two screens reconcile.
    """
    names = user_own_names(session, current_user)
    out = {"debit": 0.0, "credit": 0.0, "count": 0}
    grouped = session.execute(
        select(Transaction.merchant, Transaction.category, Transaction.type,
               func.coalesce(func.sum(Transaction.amount), 0.0), func.count(Transaction.id))
        .where(*filters, Transaction.type.in_(("debit", "credit")))
        .group_by(Transaction.merchant, Transaction.category, Transaction.type)
    )
    for merchant, category, txn_type, amount_sum, n in grouped:
        if flow_kind(merchant, category, names):
            out["debit" if txn_type == "debit" else "credit"] += float(amount_sum)
            out["count"] += int(n)
    out["debit"] = round(out["debit"], 2)
    out["credit"] = round(out["credit"], 2)
    return out


@app.get("/api/transactions", tags=["Frontend API"])
def api_get_transactions(
    q: Optional[str] = Query(None, description="Search term for merchant, category, or UPI ref"),
    category: Optional[str] = Query(None, description="Filter by category"),
    type: Optional[str] = Query(None, description="Filter by transaction type"),
    source: Optional[str] = Query(None, description="Filter by source (email, notification, both, statement, all)"),
    month: Optional[str] = Query(None, description="Filter by month key YYYY-MM"),
    week: Optional[str] = Query(None, description="Filter by week key YYYY-Wxx"),
    payee: Optional[str] = Query(None, description="Exact payee / merchant name (case-insensitive)"),
    merchant: Optional[str] = Query(None, description="Part of a merchant name (case-insensitive)"),
    min_amount: Optional[float] = Query(None, ge=0, description="Smallest amount to include"),
    max_amount: Optional[float] = Query(None, ge=0, description="Largest amount to include"),
    account: Optional[str] = Query(None, description="Account / card last 4 digits"),
    start_date: Optional[str] = Query(None, description="First day to include, YYYY-MM-DD"),
    end_date: Optional[str] = Query(None, description="Last day to include, YYYY-MM-DD"),
    limit: int = Query(100, ge=1, le=1000),
    offset: int = Query(0, ge=0),
    current_user: dict = Depends(get_current_user),
    session: Session = Depends(get_db_session),
) -> dict[str, Any]:
    """Query transactions with comprehensive filtering, sorting, and user data isolation."""
    filters: list[Any] = [Transaction.user_id.in_(visible_user_ids(current_user))]

    if payee and payee.strip():
        filters.append(_merchant_key() == payee.strip().lower())

    if merchant and merchant.strip():
        filters.append(Transaction.merchant.icontains(merchant.strip(), autoescape=True))

    if min_amount is not None and max_amount is not None and max_amount < min_amount:
        raise HTTPException(status_code=400, detail="max_amount must not be less than min_amount")
    if min_amount is not None:
        filters.append(Transaction.amount >= min_amount)
    if max_amount is not None:
        filters.append(Transaction.amount <= max_amount)

    if account and account.strip():
        filters.append(Transaction.account_last4 == account.strip()[-4:])

    first_day = _parse_day(start_date, "start_date")
    last_day = _parse_day(end_date, "end_date")
    if first_day and last_day and last_day < first_day:
        raise HTTPException(status_code=400, detail="end_date must not be before start_date")
    if first_day:
        # Stored dates are 'YYYY-MM-DD' or 'YYYY-MM-DDTHH:MM:SS', which sort correctly as text
        filters.append(Transaction.date >= first_day.isoformat())
    if last_day:
        filters.append(Transaction.date < (last_day + timedelta(days=1)).isoformat())

    if q:
        filters.append(or_(
            Transaction.merchant.icontains(q, autoescape=True),
            Transaction.category.icontains(q, autoescape=True),
            cast(Transaction.amount, String).icontains(q, autoescape=True),
            Transaction.upi_ref.icontains(q, autoescape=True),
            Transaction.account_last4.icontains(q, autoescape=True),
        ))

    if category and category.lower() != "all":
        filters.append(func.lower(Transaction.category) == category.lower())

    if type and type.lower() != "all":
        filters.append(func.lower(Transaction.type) == type.lower())

    if source and source.lower() != "all":
        src_l = source.lower()
        sources_col = func.lower(func.coalesce(func.nullif(Transaction.sources, ""), Transaction.source, "email"))
        if src_l == "both":
            filters.append(or_(
                sources_col.contains("both"),
                (sources_col.contains("email") & sources_col.contains("notification")),
            ))
        else:
            filters.append(sources_col.contains(src_l, autoescape=True))

    if month and month.lower() != "all":
        filters.append(Transaction.date.startswith(month, autoescape=True))

    ordered = select(Transaction).where(*filters).order_by(Transaction.date.desc(), Transaction.id.desc())

    totals = PeriodTotals()
    if week and week.lower() != "all":
        # Week keys are derived (%W) rather than stored, so this one filter runs in Python
        rows = [r for r in session.scalars(ordered).all() if _format_date_info(r.date)["week_key"] == week]
        total = len(rows)
        page = rows[offset : offset + limit]
        for r in rows:
            totals.add(r.type, float(r.amount))
    else:
        total = session.scalar(select(func.count(Transaction.id)).where(*filters)) or 0
        page = list(session.scalars(ordered.limit(limit).offset(offset)).all())
        for txn_type, amount_sum, n in session.execute(
            select(Transaction.type, func.coalesce(func.sum(Transaction.amount), 0.0), func.count(Transaction.id))
            .where(*filters)
            .group_by(Transaction.type)
        ):
            totals.add(txn_type, float(amount_sum), int(n))

    summary = totals.as_dict()
    summary["excluded_from_home"] = _excluded_from_home(session, filters, current_user)

    return {
        "total": total,
        "offset": offset,
        "limit": limit,
        "items": [_txn_to_item(r) for r in page],
        "categories": VALID_CATEGORIES,
        "period_summary": summary,
    }


@app.get("/api/payees", tags=["Frontend API"])
def api_search_payees(
    q: Optional[str] = Query(None, description="Part of a payee name; omit for the most frequent payees"),
    limit: int = Query(15, ge=1, le=100),
    current_user: dict = Depends(get_current_user),
    session: Session = Depends(get_db_session),
) -> dict[str, Any]:
    """Distinct payees for the search dropdown, with how many transactions and how much each has.

    Names that differ only by case or spacing are one payee. Shown name = its most common spelling.
    """
    stmt = (
        select(
            Transaction.merchant,
            func.count(Transaction.id),
            func.coalesce(func.sum(case((Transaction.type.in_(["debit", "bill"]), Transaction.amount), else_=0.0)), 0.0),
            func.coalesce(func.sum(case((Transaction.type == "credit", Transaction.amount), else_=0.0)), 0.0),
            func.max(Transaction.date),
        )
        .where(Transaction.user_id.in_(visible_user_ids(current_user)), func.trim(Transaction.merchant) != "")
        .group_by(Transaction.merchant)
    )
    needle = (q or "").strip().lower()
    if needle:
        stmt = stmt.where(Transaction.merchant.icontains(needle, autoescape=True))

    groups: dict[str, dict[str, Any]] = {}
    for merchant, n, debit, credit, last in session.execute(stmt):
        key = merchant.strip().lower()
        g = groups.setdefault(key, {"spellings": {}, "count": 0, "debit": 0.0, "credit": 0.0, "last": ""})
        g["spellings"][merchant.strip()] = g["spellings"].get(merchant.strip(), 0) + int(n)
        g["count"] += int(n)
        g["debit"] += float(debit)
        g["credit"] += float(credit)
        g["last"] = max(g["last"], (last or "")[:10])

    def sort_key(item: tuple[str, dict[str, Any]]) -> tuple[int, int, str]:
        key, g = item
        # Names that START with what was typed come first, then the busiest payees
        return (0 if needle and key.startswith(needle) else 1, -g["count"], key)

    ranked = sorted(groups.items(), key=sort_key)
    items = [
        {
            "name": max(g["spellings"].items(), key=lambda kv: (kv[1], kv[0]))[0],
            "count": g["count"],
            "total_debit": round(g["debit"], 2),
            "total_credit": round(g["credit"], 2),
            "last_date": g["last"],
        }
        for _, g in ranked[:limit]
    ]
    return {"total": len(ranked), "items": items}


@app.put("/api/transactions/{txn_id}/category", tags=["Frontend API"])
def api_update_transaction_category(
    txn_id: int,
    payload: CategoryUpdateRequest,
    current_user: dict = Depends(get_current_user),
    session: Session = Depends(get_db_session),
) -> dict[str, Any]:
    """Update category for a specific transaction."""
    new_cat = payload.category.strip()
    if new_cat not in VALID_CATEGORIES and new_cat != "Other":
        raise HTTPException(status_code=400, detail=f"Invalid category: {new_cat}")

    txn = _get_owned_row(session, Transaction, txn_id, current_user)

    txn.category = new_cat
    session.commit()

    return {
        "status": "success",
        "id": txn.id,
        "category": txn.category,
        "merchant": txn.merchant,
    }


@app.post("/api/transactions/{txn_id}/not-a-transaction", tags=["Frontend API"])
def api_mark_not_a_transaction(
    txn_id: int,
    current_user: dict = Depends(get_current_user),
    session: Session = Depends(get_db_session),
) -> dict[str, Any]:
    """Delete a wrongly imported row and remember its SMS shape so look-alikes are never imported again."""
    txn = _get_owned_row(session, Transaction, txn_id, current_user)
    blocked = False
    if txn.template_hash:
        SqlVerdictStore(session, current_user.get("sub", "default_user")).block(
            txn.template_hash, "user", "marked not a transaction"
        )
        blocked = True
    session.delete(txn)
    session.commit()
    return {"status": "success", "id": txn_id, "template_blocked": blocked}


@app.delete("/api/transactions/imported/sms", tags=["Frontend API"])
def api_clear_sms_imports(
    current_user: dict = Depends(get_current_user),
    session: Session = Depends(get_db_session),
) -> dict[str, Any]:
    """Remove every SMS-imported transaction of the caller so a fresh import can run with the current rules.

    Raw SMS text is never stored, so existing rows cannot be re-evaluated in place.
    """
    result = session.execute(
        delete(Transaction).where(
            Transaction.user_id == current_user.get("sub", "default_user"),
            Transaction.source == "sms",
        )
    )
    session.commit()
    return {"status": "success", "removed": result.rowcount or 0}


# ------------------------------------------------------------------------------
# Bank Statement Ingestion Endpoints (Phase 4)
# ------------------------------------------------------------------------------

@app.post("/api/statements/upload", tags=["Bank Statements"])
async def api_upload_statement(
    file: UploadFile = File(..., description="CSV or PDF bank statement file"),
    bank_preset: str = Form("auto", description="Bank format preset: auto, hdfc, sbi, icici, axis, generic"),
    current_user: dict = Depends(get_current_user),
    session: Session = Depends(get_db_session),
) -> dict[str, Any]:
    """Upload and ingest a bank statement (CSV or PDF).
    
    Parses transactions, normalizes merchants, categorizes records,
    and deduplicates against existing records under the authenticated user.
    """
    user_id = current_user.get("sub", "default_user")
    filename = file.filename or "statement"
    lower_name = filename.lower()

    if not (lower_name.endswith(".csv") or lower_name.endswith(".txt") or lower_name.endswith(".pdf")):
        raise HTTPException(
            status_code=400,
            detail="Unsupported file format. Please upload a CSV (.csv), Text (.txt), or PDF (.pdf) bank statement.",
        )

    file_bytes = await file.read()
    if not file_bytes:
        raise HTTPException(status_code=400, detail="Uploaded file is empty.")

    # 20MB limit
    if len(file_bytes) > 20 * 1024 * 1024:
        raise HTTPException(status_code=400, detail="File size exceeds maximum allowed limit of 20MB.")

    parser = BankStatementParser()
    if lower_name.endswith(".pdf"):
        records = parser.parse_pdf(file_bytes, bank_preset=bank_preset, user_id=user_id)
    else:
        records = parser.parse_csv(file_bytes, bank_preset=bank_preset, user_id=user_id)

    if not records:
        return {
            "status": "warning",
            "message": "No valid transaction rows found in the uploaded statement. Please check the format or use the sample template.",
            "filename": filename,
            "total_parsed": 0,
            "imported_count": 0,
            "duplicate_count": 0,
            "items": [],
        }

    imported_items = []
    duplicate_count = 0

    for rec in records:
        try:
            saved_txn = save_transaction(session=session, record=rec, user_id=user_id)
            if saved_txn:
                dt_info = _format_date_info(saved_txn.date)
                badge = _format_source_badge(saved_txn.sources or saved_txn.source)
                imported_items.append({
                    "id": saved_txn.id,
                    "date": saved_txn.date,
                    "display_date": dt_info["date"],
                    "datetime": dt_info["datetime"],
                    "merchant": saved_txn.merchant,
                    "amount": saved_txn.amount,
                    "currency": saved_txn.currency,
                    "type": saved_txn.type,
                    "category": saved_txn.category,
                    "source": saved_txn.source,
                    "sources": saved_txn.sources,
                    "source_badge": badge,
                    "upi_ref": saved_txn.upi_ref,
                })
            else:
                duplicate_count += 1
        except Exception as e:
            logger.warning("Error saving statement transaction %s: %s", rec, e)
            duplicate_count += 1

    session.commit()

    return {
        "status": "success",
        "message": f"Successfully parsed {len(records)} transactions ({len(imported_items)} new, {duplicate_count} skipped duplicates)",
        "filename": filename,
        "total_parsed": len(records),
        "imported_count": len(imported_items),
        "duplicate_count": duplicate_count,
        "items": imported_items,
    }


@app.get("/api/statements/template", tags=["Bank Statements"])
def api_download_statement_template() -> Response:
    """Download standardized sample CSV template for bank statement import."""
    template_content = get_sample_csv_template()
    return Response(
        content=template_content,
        media_type="text/csv",
        headers={
            "Content-Disposition": "attachment; filename=nexus_statement_sample_template.csv"
        },
    )


@app.get("/api/analytics/overview", tags=["Frontend API"])
def api_analytics_overview(
    current_user: dict = Depends(get_current_user),
    session: Session = Depends(get_db_session),
) -> dict[str, Any]:
    """Compute dashboard overview statistics, trends, and category distribution."""
    user_id = current_user.get("sub", "default_user")
    stmt = select(Transaction).where(Transaction.user_id.in_(visible_user_ids(current_user))).order_by(Transaction.date.desc())
    records = list(session.scalars(stmt).all())

    now_utc = datetime.now(timezone.utc)
    current_month_str = now_utc.strftime("%Y-%m")
    current_week_str = now_utc.strftime("%Y-W%W")
    current_year_str = now_utc.strftime("%Y")

    total_debits = 0.0
    total_credits = 0.0
    curr_month_debits = 0.0
    curr_month_credits = 0.0
    curr_week_debits = 0.0
    curr_week_credits = 0.0
    curr_year_debits = 0.0
    curr_year_credits = 0.0
    expense_count = 0

    notif_count = 0
    email_count = 0
    unified_count = 0

    cat_spend_map: dict[str, float] = {}
    cat_count_map: dict[str, int] = {}
    monthly_map: dict[str, dict[str, Any]] = {}

    recent_items = []

    for r in records:
        dt_info = _format_date_info(r.date)
        amt = float(r.amount)
        m_key = dt_info["month_key"]
        m_lbl = dt_info["month_label"]

        badge = _format_source_badge(r.sources or r.source)
        if badge == "⚡ Unified":
            unified_count += 1
        elif badge == "📱 Mobile":
            notif_count += 1
        else:
            email_count += 1

        if m_key not in monthly_map:
            monthly_map[m_key] = {
                "month_key": m_key,
                "month_label": m_lbl,
                "spend": 0.0,
                "income": 0.0,
                "net": 0.0,
                "count": 0,
            }

        w_key = dt_info["week_key"]
        r_year = dt_info["date"][:4] if dt_info["date"] else "Unknown"

        if r.type in ("debit", "bill"):
            total_debits += amt
            monthly_map[m_key]["spend"] += amt
            monthly_map[m_key]["count"] += 1

            cat_spend_map[r.category] = cat_spend_map.get(r.category, 0.0) + amt
            cat_count_map[r.category] = cat_count_map.get(r.category, 0) + 1

            if m_key == current_month_str:
                curr_month_debits += amt
                expense_count += 1

            if w_key == current_week_str:
                curr_week_debits += amt

            if r_year == current_year_str:
                curr_year_debits += amt

        elif r.type == "credit":
            total_credits += amt
            monthly_map[m_key]["income"] += amt
            if m_key == current_month_str:
                curr_month_credits += amt
            if w_key == current_week_str:
                curr_week_credits += amt
            if r_year == current_year_str:
                curr_year_credits += amt

        monthly_map[m_key]["net"] = round(monthly_map[m_key]["income"] - monthly_map[m_key]["spend"], 2)

        if len(recent_items) < 8:
            recent_items.append({
                "id": r.id,
                "date": dt_info["date"],
                "time": _display_when(r)[1],
                "amount": amt,
                "type": r.type,
                "merchant": r.merchant,
                "category": r.category,
                "source_badge": badge,
                "account_last4": r.account_last4 or "----",
            })

    # If current month has 0 transactions, fallback current month stats to latest active month
    display_month_spend = curr_month_debits
    display_month_inflow = curr_month_credits
    if display_month_spend == 0 and monthly_map:
        latest_key = sorted(monthly_map.keys(), reverse=True)[0]
        if latest_key != "Unknown":
            display_month_spend = monthly_map[latest_key]["spend"]
            display_month_inflow = monthly_map[latest_key]["income"]

    pending_bills_count = session.scalar(
        select(func.count(Bill.id)).where(
            Bill.status == "pending",
            Bill.user_id.in_(visible_user_ids(current_user)),
        )
    ) or 0

    # Format category breakdown
    total_spend_for_cats = sum(cat_spend_map.values()) or 1.0
    category_breakdown = [
        {
            "category": cat,
            "amount": round(val, 2),
            "percentage": round((val / total_spend_for_cats) * 100, 1),
            "count": cat_count_map.get(cat, 0),
        }
        for cat, val in sorted(cat_spend_map.items(), key=lambda x: x[1], reverse=True)
    ]

    # Format monthly trend
    monthly_trend = [
        val for k, val in sorted(monthly_map.items(), key=lambda x: x[0]) if k != "Unknown"
    ]

    return {
        "kpis": {
            "month_spend": round(display_month_spend, 2),
            "month_inflow": round(display_month_inflow, 2),
            "net_balance": round(display_month_inflow - display_month_spend, 2),
            "total_spend": round(total_debits, 2),
            "total_credits": round(total_credits, 2),
            "pending_bills": pending_bills_count,
            "expense_count": expense_count or len(records),
            # New time-period KPIs
            "week_spend": round(curr_week_debits, 2),
            "week_inflow": round(curr_week_credits, 2),
            "year_spend": round(curr_year_debits, 2),
            "year_inflow": round(curr_year_credits, 2),
        },
        "channels": {
            "notification_count": notif_count,
            "email_count": email_count,
            "unified_count": unified_count,
            "total_records": len(records),
        },
        "category_breakdown": category_breakdown,
        "monthly_trend": monthly_trend,
        "recent_transactions": recent_items,
    }


@app.get("/api/dashboard", tags=["Frontend API"])
def api_dashboard(
    current_user: dict = Depends(get_current_user),
    session: Session = Depends(get_db_session),
) -> dict[str, Any]:
    """Everything the home dashboard shows, computed in one place so every client agrees."""
    return compute_dashboard(session, current_user, visible_user_ids(current_user))


@app.get("/api/analytics/spending", tags=["Frontend API"])
def api_analytics_spending(
    current_user: dict = Depends(get_current_user),
    session: Session = Depends(get_db_session),
) -> dict[str, Any]:
    """Return spending aggregated by week, month, and year for the SpendingTimeline dashboard."""
    user_id = current_user.get("sub", "default_user")
    stmt = (
        select(Transaction)
        .where(Transaction.user_id.in_(visible_user_ids(current_user)))
        .order_by(Transaction.date.asc())
    )
    records = list(session.scalars(stmt).all())

    weekly: dict[str, dict[str, Any]] = {}
    monthly: dict[str, dict[str, Any]] = {}
    yearly: dict[str, dict[str, Any]] = {}

    for r in records:
        dt_info = _format_date_info(r.date)
        amt = float(r.amount)
        is_debit = r.type in ("debit", "bill")
        is_credit = r.type == "credit"

        # Weekly bucket
        wk = dt_info["week_key"]
        if wk not in weekly:
            weekly[wk] = {"week_key": wk, "week_label": dt_info["week_label"],
                          "spend": 0.0, "income": 0.0, "count": 0}
        if is_debit:
            weekly[wk]["spend"] += amt
            weekly[wk]["count"] += 1
        if is_credit:
            weekly[wk]["income"] += amt

        # Monthly bucket
        mk = dt_info["month_key"]
        if mk not in monthly:
            monthly[mk] = {"month_key": mk, "month_label": dt_info["month_label"],
                           "spend": 0.0, "income": 0.0, "count": 0}
        if is_debit:
            monthly[mk]["spend"] += amt
            monthly[mk]["count"] += 1
        if is_credit:
            monthly[mk]["income"] += amt

        # Yearly bucket
        yr = dt_info["date"][:4] if dt_info.get("date") else "Unknown"
        if yr not in yearly:
            yearly[yr] = {"year": yr, "spend": 0.0, "income": 0.0, "count": 0}
        if is_debit:
            yearly[yr]["spend"] += amt
            yearly[yr]["count"] += 1
        if is_credit:
            yearly[yr]["income"] += amt

    # Round and compute net
    for d in list(weekly.values()) + list(monthly.values()) + list(yearly.values()):
        d["spend"] = round(d["spend"], 2)
        d["income"] = round(d.get("income", 0.0), 2)
        d["net"] = round(d["income"] - d["spend"], 2)

    all_time_spend = round(sum(v["spend"] for v in yearly.values()), 2)
    all_time_income = round(sum(v["income"] for v in yearly.values()), 2)

    return {
        "weekly":  [v for k, v in sorted(weekly.items()) if k != "Unknown"],
        "monthly": [v for k, v in sorted(monthly.items()) if k != "Unknown"],
        "yearly":  [v for k, v in sorted(yearly.items()) if k != "Unknown"],
        "summary": {
            "total_weeks": len(weekly),
            "total_months": len(monthly),
            "total_years": len(yearly),
            "all_time_spend": all_time_spend,
            "all_time_income": all_time_income,
            "all_time_net": round(all_time_income - all_time_spend, 2),
        }
    }


class ManualTransactionRequest(BaseModel):
    date: str = Field(..., description="Date in YYYY-MM-DD format")
    amount: float = Field(..., gt=0)
    merchant: str = Field(..., min_length=1)
    type: str = Field(..., description="debit or credit")
    category: Optional[str] = Field(default="Other")
    account_last4: Optional[str] = Field(default="----")
    note: Optional[str] = Field(default=None)


@app.post("/api/transactions/manual", tags=["Frontend API"])
def api_add_manual_transaction(
    req: ManualTransactionRequest,
    current_user: dict = Depends(get_current_user),
    session: Session = Depends(get_db_session),
) -> dict[str, Any]:
    """Add a single manually entered transaction (cash, ATM, untracked expense)."""
    user_id = current_user.get("sub", "default_user")
    txn_type = req.type.lower().strip()
    if txn_type not in ("debit", "credit", "bill", "investment"):
        raise HTTPException(status_code=400, detail="type must be 'debit' or 'credit'")

    category = req.category or "Other"
    if category not in VALID_CATEGORIES:
        # Auto-categorize using existing categorizer
        category = categorizer.categorize(merchant=req.merchant, text_context=req.merchant, type_hint=txn_type)

    dedup_raw = f"{user_id}|{req.date}|{req.amount}|{req.merchant}|{txn_type}"
    dedup_h = hashlib.sha256(dedup_raw.encode("utf-8")).hexdigest()

    exists = session.scalar(select(Transaction.id).where(Transaction.dedup_hash == dedup_h))
    if exists:
        raise HTTPException(status_code=409, detail="This transaction already exists (duplicate detected).")

    txn = Transaction(
        user_id=user_id,
        date=req.date,
        amount=req.amount,
        currency="INR",
        type=txn_type,
        merchant=req.merchant,
        account_last4=req.account_last4 or "----",
        category=category,
        source="manual",
        sources="manual",
        upi_ref=req.note or "Manual Entry",
        confidence="high",
        dedup_hash=dedup_h,
    )
    session.add(txn)
    session.commit()
    session.refresh(txn)

    return {
        "status": "created",
        "message": f"Transaction '{req.merchant}' ₹{req.amount} added successfully.",
        "transaction": {
            "id": txn.id,
            "date": txn.date,
            "amount": txn.amount,
            "merchant": txn.merchant,
            "category": txn.category,
            "type": txn.type,
            "source": "manual",
        },
    }


class SmsMessageItem(BaseModel):
    sender: Optional[str] = Field(default="")
    body: Optional[str] = Field(default="")
    received_at: Optional[Union[int, float, str]] = Field(default=0)


class SmsBulkPayload(BaseModel):
    messages: list[SmsMessageItem]
    user_id: Optional[str] = Field(default="default_user")


_SMS_CURRENCY_RE = re.compile(
    r'(?:\u20b9|rs\.?|inr)\s*[\d,]+|[\d,]+\s*(?:\u20b9|rs\.?|inr)|'
    r'(?:paid|debited|spent|transferred|credited|received)\s+(?:for\s+)?(?:\u20b9|rs\.?|inr)?\s*[\d,]+',
    re.IGNORECASE,
)
_SMS_AMOUNT_RE = re.compile(r'(?:\u20b9|rs\.?|inr)?\s*([\d,]+(?:\.\d{1,2})?)', re.IGNORECASE)
_SMS_MERCHANT_RE = re.compile(
    r'(?:to|at|from|via|for)\s+([A-Za-z0-9 &\'\-\.]+?)(?:\s*\.?\s*(?:on|for|upi|ref|avl|bal|a\/c|ac|$))',
    re.IGNORECASE,
)


MAX_LLM_JUDGE_CALLS_PER_IMPORT = 10


@app.post("/sms/bulk", tags=["Mobile Import"])
@app.post("/api/sms/bulk", tags=["Mobile Import"])
def api_sms_bulk_import(
    payload: SmsBulkPayload,
    token_user_id: Optional[str] = Depends(verify_ingest_auth),
    session: Session = Depends(get_db_session),
) -> dict[str, Any]:
    """Bulk import of historical bank SMS messages from Android device.

    Parses SMS body for financial amounts and merchants, categorizes, deduplicates,
    and persists parsed transactions. Raw SMS text is NEVER stored.
    """
    user_id = token_user_id or resolve_ingest_user_id(session, payload.user_id)
    total = len(payload.messages)
    imported = 0
    duplicates = 0
    ignored = 0

    seen_hashes: set[str] = set()
    pending_txns: list[Transaction] = []
    reasons: Counter[str] = Counter()
    bills_found = 0
    bills_new = 0
    llm_calls = 0
    # Totals of every distinct payment found in this request (already-stored ones included), so the
    # app can show credit / debit / net for the window it scanned without a separate read endpoint
    window_totals = PeriodTotals()

    # Templates the user (or the LLM judge) already rejected are skipped without re-evaluation
    verdicts = SqlVerdictStore(session, user_id)

    for msg in payload.messages:
        try:
            body = (msg.body or "").strip()
            sender = (msg.sender or "").strip()

            # Evidence-based classification: only confirmed money movement is accepted. The LLM judge is
            # consulted for a few unrecognised shapes per request so a slow provider cannot stall the import.
            classification = sms_verifier.classify_sms(
                text=body,
                sender=sender,
                use_llm=llm_calls < MAX_LLM_JUDGE_CALLS_PER_IMPORT,
                received_at=msg.received_at,
                verdicts=verdicts,
            )
            if classification.used_llm:
                llm_calls += 1
            if not classification.accepted or not classification.amount or classification.amount <= 0:
                ignored += 1
                reasons[(classification.rejection_reason or "rejected").split(":")[0]] += 1
                # A statement / due-date reminder is no transaction, but it is a bill the user needs to see
                reminder = parse_due_reminder(body, sender, today=datetime.now(IST).date())
                if reminder:
                    bills_found += 1
                    try:
                        with session.begin_nested():
                            if upsert_sms_bill(session, user_id, reminder):
                                bills_new += 1
                    except Exception as bill_err:  # a bad reminder must not stop the import
                        logger.warning("Could not save a bill reminder: %s", type(bill_err).__name__)
                continue

            amount = classification.amount
            txn_type = classification.txn_type or "debit"
            merchant = (classification.merchant or sender or "Bank")[:90]
            account_last4 = classification.account_last4 or "----"
            upi_ref = classification.upi_ref or (sender[:60] if sender else "SMS")
            confidence = classification.confidence

            # Parse transaction date: prioritize actual date embedded in SMS body text
            # falling back to device received_at timestamp or current time
            date_str = classification.date or sms_verifier.extract_date_from_body(body, fallback_ts=msg.received_at)

            # Categorize
            try:
                category = categorizer.categorize(merchant=merchant, text_context=body[:100], type_hint=txn_type)
            except Exception:
                category = "Other"

            # Deduplication hash
            dedup_raw = f"{user_id}|{date_str}|{amount}|{merchant}|{txn_type}|sms"
            dedup_h = hashlib.sha256(dedup_raw.encode("utf-8")).hexdigest()

            # 1. In-batch duplicate check
            if dedup_h in seen_hashes:
                duplicates += 1
                continue
            seen_hashes.add(dedup_h)
            window_totals.add(txn_type, amount)

            # 2. Database duplicate check
            exists = session.scalar(select(Transaction.id).where(Transaction.dedup_hash == dedup_h))
            if exists:
                duplicates += 1
                continue

            txn = Transaction(
                user_id=user_id,
                date=date_str,
                amount=amount,
                currency="INR",
                type=txn_type,
                merchant=merchant,
                account_last4=account_last4,
                category=category,
                source="sms",
                sources="sms",
                upi_ref=upi_ref,
                confidence=confidence,
                dedup_hash=dedup_h,
                txn_time=classification.time,
                template_hash=classification.template_hash,
            )
            pending_txns.append(txn)

        except Exception as msg_err:
            logger.warning("Skipping malformed SMS item: %s", msg_err)
            ignored += 1


    # Safe insert with savepoint nesting: prevents any duplicate/constraint from breaking the whole batch
    imported_items: list[dict[str, Any]] = []
    for txn in pending_txns:
        try:
            with session.begin_nested():
                session.add(txn)
                session.flush()
            imported += 1
            imported_items.append({
                "id": txn.id,
                "date": txn.date,
                "time": txn.txn_time[:5] if txn.txn_time else None,
                "amount": txn.amount,
                "type": txn.type,
                "merchant": txn.merchant,
                "category": txn.category,
            })
        except IntegrityError:
            duplicates += 1
        except Exception as insert_err:
            logger.warning("Failed to insert transaction for %s: %s", txn.merchant, insert_err)
            ignored += 1

    try:
        session.commit()
    except Exception as commit_err:
        session.rollback()
        logger.error("Final commit failed during SMS import: %s", commit_err)

    logger.info(
        "SMS bulk import complete: user=%s total=%d imported=%d dupes=%d ignored=%d",
        user_id, total, imported, duplicates, ignored,
    )

    return {
        "status": "ok",
        "total": total,
        "imported": imported,
        "duplicates": duplicates,
        "ignored": ignored,
        "reasons": dict(reasons.most_common()),
        "summary": window_totals.as_dict(),
        "items": imported_items,
        "bills": {"found": bills_found, "new": bills_new},
        "message": f"Successfully imported {imported} transactions ({duplicates} duplicates skipped, {ignored} non-payment messages skipped).",
    }


@app.get("/api/analytics/channels", tags=["Frontend API"])
def api_analytics_channels(
    current_user: dict = Depends(get_current_user),
    session: Session = Depends(get_db_session),
) -> dict[str, Any]:
    """Provide detailed Monthly & Weekly records of Gmail vs Mobile Notifications individually.

    Fulfills the explicit user requirement:
    "see monthly and weekly records of gmails and notifications individually."
    """
    user_id = current_user.get("sub", "default_user")
    stmt = select(Transaction).where(Transaction.user_id.in_(visible_user_ids(current_user))).order_by(Transaction.date.desc())
    records = list(session.scalars(stmt).all())

    months_dict: dict[str, dict[str, Any]] = {}
    weeks_dict: dict[str, dict[str, Any]] = {}

    total_email_spend = 0.0
    total_notif_spend = 0.0
    total_unified_spend = 0.0
    total_email_count = 0
    total_notif_count = 0
    total_unified_count = 0

    for r in records:
        dt_info = _format_date_info(r.date)
        amt = float(r.amount) if r.type in ("debit", "bill") else 0.0
        m_key = dt_info["month_key"]
        m_lbl = dt_info["month_label"]
        w_key = dt_info["week_key"]
        w_lbl = dt_info["week_label"]

        sources_val = str(r.sources or r.source or "").lower()
        is_email = "email" in sources_val or "gmail" in sources_val
        is_notif = "notification" in sources_val or "sms" in sources_val or "mobile" in sources_val
        is_unified = is_email and is_notif

        if is_unified:
            total_unified_spend += amt
            total_unified_count += 1
        elif is_notif:
            total_notif_spend += amt
            total_notif_count += 1
        elif is_email:
            total_email_spend += amt
            total_email_count += 1

        # Month aggregation
        if m_key != "Unknown":
            if m_key not in months_dict:
                months_dict[m_key] = {
                    "period": m_key,
                    "period_label": m_lbl,
                    "email_spend": 0.0,
                    "notif_spend": 0.0,
                    "unified_spend": 0.0,
                    "email_count": 0,
                    "notif_count": 0,
                    "unified_count": 0,
                    "total_spend": 0.0,
                    "total_count": 0,
                }
            cur_m = months_dict[m_key]
            cur_m["total_spend"] += amt
            cur_m["total_count"] += 1
            if is_email:
                cur_m["email_spend"] += amt
                cur_m["email_count"] += 1
            if is_notif:
                cur_m["notif_spend"] += amt
                cur_m["notif_count"] += 1
            if is_unified:
                cur_m["unified_spend"] += amt
                cur_m["unified_count"] += 1

        # Week aggregation
        if w_key != "Unknown":
            if w_key not in weeks_dict:
                weeks_dict[w_key] = {
                    "period": w_key,
                    "period_label": w_lbl,
                    "email_spend": 0.0,
                    "notif_spend": 0.0,
                    "unified_spend": 0.0,
                    "email_count": 0,
                    "notif_count": 0,
                    "unified_count": 0,
                    "total_spend": 0.0,
                    "total_count": 0,
                }
            cur_w = weeks_dict[w_key]
            cur_w["total_spend"] += amt
            cur_w["total_count"] += 1
            if is_email:
                cur_w["email_spend"] += amt
                cur_w["email_count"] += 1
            if is_notif:
                cur_w["notif_spend"] += amt
                cur_w["notif_count"] += 1
            if is_unified:
                cur_w["unified_spend"] += amt
                cur_w["unified_count"] += 1

    # Round values
    monthly_records = []
    for m in sorted(months_dict.values(), key=lambda x: x["period"], reverse=True):
        m["email_spend"] = round(m["email_spend"], 2)
        m["notif_spend"] = round(m["notif_spend"], 2)
        m["unified_spend"] = round(m["unified_spend"], 2)
        m["total_spend"] = round(m["total_spend"], 2)
        m["primary_channel"] = "📱 Mobile" if m["notif_spend"] > m["email_spend"] else "✉️ Gmail"
        monthly_records.append(m)

    weekly_records = []
    for w in sorted(weeks_dict.values(), key=lambda x: x["period"], reverse=True):
        w["email_spend"] = round(w["email_spend"], 2)
        w["notif_spend"] = round(w["notif_spend"], 2)
        w["unified_spend"] = round(w["unified_spend"], 2)
        w["total_spend"] = round(w["total_spend"], 2)
        w["primary_channel"] = "📱 Mobile" if w["notif_spend"] > w["email_spend"] else "✉️ Gmail"
        weekly_records.append(w)

    return {
        "summary": {
            "email_spend": round(total_email_spend, 2),
            "notif_spend": round(total_notif_spend, 2),
            "unified_spend": round(total_unified_spend, 2),
            "email_count": total_email_count,
            "notif_count": total_notif_count,
            "unified_count": total_unified_count,
            "total_records": len(records),
            "primary_channel": "📱 Mobile" if total_notif_spend > total_email_spend else "✉️ Gmail",
        },
        "available_months": [m["period"] for m in monthly_records],
        "available_weeks": [w["period"] for w in weekly_records],
        "monthly_records": monthly_records,
        "weekly_records": weekly_records,
    }


def refresh_subscriptions(session: Session, user_ids: list[str]) -> None:
    """Detect recurring charges from the user's transactions and save them.

    The subscriptions table is derived data. It used to be filled only as a side effect of opening the AI
    Insights page, so anyone who never opened it saw an empty list however many monthly charges they had.
    A detection failure must never take the page down: the last saved result is shown instead.
    """
    try:
        InsightsEngine(session, user_ids=user_ids).detect_subscriptions()
        session.commit()
    except Exception as exc:
        session.rollback()
        logger.warning("Subscription detection failed: %s", type(exc).__name__)


@app.get("/api/subscriptions", tags=["Frontend API"])
def api_get_subscriptions(
    current_user: dict = Depends(get_current_user),
    session: Session = Depends(get_db_session),
) -> dict[str, Any]:
    """Retrieve recurring subscriptions with price hike detection."""
    refresh_subscriptions(session, visible_user_ids(current_user))
    stmt = (
        select(Subscription)
        .where(Subscription.user_id.in_(visible_user_ids(current_user)))
        .order_by(Subscription.amount.desc())
    )
    records = list(session.scalars(stmt).all())

    items = [
        {
            "id": s.id,
            "merchant": s.merchant,
            "amount": float(s.amount),
            "frequency": s.frequency,
            "last_charge_date": s.last_charge_date,
            "next_expected_date": s.next_expected_date or "----",
            "price_hike_detected": s.price_hike_detected,
            "previous_amount": float(s.previous_amount) if s.previous_amount else None,
            "is_active": s.is_active,
        }
        for s in records
    ]

    # A yearly plan costs a twelfth of its price each month
    total_monthly = sum(
        item["amount"] / 12 if (item["frequency"] or "").lower() == "yearly" else item["amount"]
        for item in items if item["is_active"]
    )

    return {
        "total": len(items),
        "total_monthly": round(total_monthly, 2),
        "items": items,
    }


@app.get("/api/bills", tags=["Frontend API"])
def api_get_bills(
    current_user: dict = Depends(get_current_user),
    session: Session = Depends(get_db_session),
) -> dict[str, Any]:
    """Retrieve upcoming and overdue utility/credit card bills."""
    stmt = (
        select(Bill)
        .where(Bill.user_id.in_(visible_user_ids(current_user)))
        .order_by(Bill.due_date.asc())
    )
    records = list(session.scalars(stmt).all())

    items = [
        {
            "id": b.id,
            "biller_name": b.biller_name,
            "amount_due": float(b.amount_due),
            "minimum_due": float(b.minimum_due) if b.minimum_due else None,
            "due_date": b.due_date,
            "status": b.status,
            "account_last4": b.account_last4 or "----",
            "paid_date": b.paid_date,
        }
        for b in records
    ]

    pending = [b for b in items if b["status"] == "pending"]

    return {
        "total": len(items),
        "pending_count": len(pending),
        "pending_amount": round(sum(b["amount_due"] for b in pending), 2),
        "items": items,
    }


@app.put("/api/bills/{bill_id}/pay", tags=["Frontend API"])
def api_mark_bill_paid(
    bill_id: int,
    current_user: dict = Depends(get_current_user),
    session: Session = Depends(get_db_session),
) -> dict[str, Any]:
    """Mark a pending bill as paid."""
    bill = _get_owned_row(session, Bill, bill_id, current_user)

    bill.status = "paid"
    bill.paid_date = datetime.now(timezone.utc).strftime("%Y-%m-%d")
    session.commit()

    return {"status": "success", "id": bill.id, "biller_name": bill.biller_name, "status_value": "paid"}


@app.get("/api/investments", tags=["Frontend API"])
def api_get_investments(
    current_user: dict = Depends(get_current_user),
    session: Session = Depends(get_db_session),
) -> dict[str, Any]:
    """Retrieve portfolio investments and SIP transactions."""
    user_id = current_user.get("sub", "default_user")
    stmt = (
        select(Investment)
        .where(Investment.user_id.in_(visible_user_ids(current_user)))
        .order_by(Investment.date.desc())
    )
    records = list(session.scalars(stmt).all())

    items = [
        {
            "id": inv.id,
            "date": inv.date,
            "institution": inv.institution,
            "investment_type": inv.investment_type,
            "amount": float(inv.amount) if inv.amount else 0.0,
            "units": float(inv.units) if inv.units else None,
            "nav": float(inv.nav) if inv.nav else None,
            "status": inv.status,
        }
        for inv in records
    ]

    total_invested = sum(i["amount"] for i in items if i["status"] == "success")

    return {
        "total": len(items),
        "total_invested": round(total_invested, 2),
        "items": items,
    }


@app.get("/api/insights", tags=["Frontend API"])
def api_get_insights(
    current_user: dict = Depends(get_current_user),
    session: Session = Depends(get_db_session),
) -> dict[str, Any]:
    """Generate financial insights and detect category spend anomalies."""
    engine_inst = InsightsEngine(session, user_ids=visible_user_ids(current_user))
    category_spends = engine_inst.get_monthly_spend_by_category()

    anomalies = []
    for cs in category_spends:
        anomalies.append({
            "category": cs.category,
            "current_spend": round(cs.current_spend, 2),
            "avg_3m_spend": round(cs.avg_3m_spend, 2),
            "pct_change": round(cs.pct_change, 1),
            "is_anomaly": cs.is_anomaly,
            "status_flag": cs.status_flag,
        })

    # AI narrative brief
    narrative = engine_inst.generate_weekly_summary()

    return {
        "anomalies": anomalies,
        "narrative": narrative,
    }


@app.post("/api/sync/gmail", tags=["Frontend API"])
def api_sync_gmail(
    current_user: dict = Depends(get_current_user),
) -> dict[str, Any]:
    """Trigger one-click Gmail fetch, parse, and ingest pipeline.

    The server holds a single Gmail OAuth token, so only the owner account may run it.
    """
    if not is_owner(current_user):
        raise HTTPException(
            status_code=403,
            detail="Gmail sync is only available to the account that owns the connected mailbox.",
        )
    try:
        from src.sync import run_sync
        new_records = run_sync(max_emails=50, user_id=current_user.get("sub", "default_user"))
        return {
            "status": "success",
            "new_records_count": len(new_records),
            "message": f"Sync completed! Extracted {len(new_records)} financial records from Gmail.",
        }
    except Exception as e:
        logger.error("Gmail sync failed: %s", e)
        raise HTTPException(status_code=500, detail=f"Sync error: {str(e)}")


# ---- search-triggered sync ---------------------------------------------------------------------------
# "Search Transactions" asks the server to pull anything new from the connected source before it lists
# results. The server holds one Gmail connection (the mailbox owner's); everyone else's transactions
# arrive from their phone, so for them there is simply nothing to pull. A lock and a short minimum interval
# keep repeated or concurrent searches from running the same sync over and over.
SYNC_MIN_INTERVAL_SECONDS = 90
_sync_lock = threading.Lock()
_last_sync_at: dict[str, float] = {}


@app.post("/api/sync/transactions", tags=["Frontend API"])
def api_sync_transactions(
    current_user: dict = Depends(get_current_user),
) -> dict[str, Any]:
    """Pull new transactions from the connected source, if there is one.

    Always answers 200 with a `status` the page can show:
    `synced` (with `new_records_count`), `skipped` (ran moments ago or is running), or `unavailable`
    (no source connected for this account). A real failure is a 502 with a generic message.
    """
    from src.gmail_client import GmailClient, GmailConnectionError

    if not is_owner(current_user):
        return {"status": "unavailable", "reason": "no_source",
                "message": "Transactions from your phone arrive automatically; there is no mailbox to check for this account."}

    try:
        connected = GmailClient(interactive=False).is_connected()
    except Exception:
        connected = False
    if not connected:
        return {"status": "unavailable", "reason": "gmail_not_connected",
                "message": "Gmail is not connected, so only saved and phone-captured transactions are shown."}

    user_id = current_user.get("sub", "default_user")
    elapsed = time.monotonic() - _last_sync_at.get(user_id, float("-inf"))
    if elapsed < SYNC_MIN_INTERVAL_SECONDS:
        return {"status": "skipped", "reason": "recently_synced", "new_records_count": 0,
                "message": "Already checked a moment ago."}
    if not _sync_lock.acquire(blocking=False):
        return {"status": "skipped", "reason": "already_running", "new_records_count": 0,
                "message": "A sync is already in progress."}
    try:
        from src.sync import run_sync

        new_records = run_sync(max_emails=50, user_id=user_id, interactive=False)
        _last_sync_at[user_id] = time.monotonic()
        return {"status": "synced", "new_records_count": len(new_records),
                "message": f"Checked Gmail: {len(new_records)} new financial record{'s' if len(new_records) != 1 else ''}."}
    except GmailConnectionError:
        return {"status": "unavailable", "reason": "gmail_expired",
                "message": "The Gmail connection has expired. The mailbox owner needs to sign in to Gmail again."}
    except Exception as exc:
        # The exception text can carry account details: log the type only
        logger.error("Transaction sync failed: %s", type(exc).__name__)
        raise HTTPException(status_code=502, detail="Could not check for new transactions right now. Please try again.")
    finally:
        _sync_lock.release()


# Columns exposed to the AI chat. user_id and dedup/notification internals are deliberately omitted.
_CHAT_VIEW_COLUMNS = {
    "transactions": "id, date, amount, currency, type, merchant, account_last4, category, source, sources, upi_ref, confidence",
    "bills": "id, biller_name, amount_due, minimum_due, due_date, status, account_last4, paid_date",
    "subscriptions": "id, merchant, amount, currency, frequency, last_charge_date, next_expected_date, category, is_active, previous_amount, price_hike_detected",
    "investments": "id, date, institution, investment_type, amount, units, nav, folio_or_account, status",
}
_CHAT_MAX_ROWS = 500
_CHAT_MAX_VM_STEPS = 5_000_000


def _sql_literal(value: str) -> str:
    return "'" + value.replace("'", "''") + "'"


def run_sandboxed_query(sql_query: str, user_ids: list[str]) -> tuple[list[str], list[dict[str, Any]]]:
    """Execute model-written SQL safely.

    Defence in depth: a read-only connection, temp views that shadow the real tables with
    per-user filtered column subsets, an authorizer that only lets SQL read those views,
    and an instruction budget so a pathological query cannot hang the server.
    """
    db_uri = get_db_path().resolve().as_uri() + "?mode=ro"
    conn = sqlite3.connect(db_uri, uri=True)
    conn.row_factory = sqlite3.Row
    try:
        id_list = ", ".join(_sql_literal(u) for u in user_ids) or "''"
        for table, columns in _CHAT_VIEW_COLUMNS.items():
            conn.execute(
                f"CREATE TEMP VIEW {table} AS SELECT {columns} FROM main.{table} "
                f"WHERE user_id IN ({id_list})"
            )

        views = set(_CHAT_VIEW_COLUMNS)

        def authorizer(action: int, arg1: Any, arg2: Any, dbname: Any, source: Any) -> int:
            if action in (sqlite3.SQLITE_SELECT, sqlite3.SQLITE_RECURSIVE):
                return sqlite3.SQLITE_OK
            if action == sqlite3.SQLITE_FUNCTION:
                return sqlite3.SQLITE_DENY if str(arg2).lower() in ("load_extension",) else sqlite3.SQLITE_OK
            if action == sqlite3.SQLITE_READ:
                # Reads issued from inside our views are fine; direct SQL may only touch the views
                if source is not None:
                    return sqlite3.SQLITE_OK
                if dbname == "temp" and str(arg1) in views:
                    return sqlite3.SQLITE_OK
            return sqlite3.SQLITE_DENY

        conn.set_authorizer(authorizer)
        steps = {"n": 0}

        def budget() -> int:
            steps["n"] += 1000
            return 1 if steps["n"] > _CHAT_MAX_VM_STEPS else 0

        conn.set_progress_handler(budget, 1000)

        cur = conn.execute(sql_query)
        col_names = [d[0] for d in cur.description] if cur.description else []
        rows = [dict(r) for r in cur.fetchmany(_CHAT_MAX_ROWS)]
        return col_names, rows
    finally:
        conn.close()


@app.post("/api/chat", tags=["Frontend API"])
def api_financial_chat(
    payload: ChatQueryRequest,
    current_user: dict = Depends(get_current_user),
) -> dict[str, Any]:
    """Read-only AI Assistant over the caller's personal finance data."""
    user_query = payload.query.strip()
    if not user_query:
        raise HTTPException(status_code=400, detail="Query cannot be empty")

    llm = OllamaFallbackParser()
    sql_query: Optional[str] = None

    if llm.is_available():
        prompt = (
            "You are a SQLite expert assistant. Write a READ-ONLY SQLite SELECT query to answer the user request.\n"
            "Database schema:\n"
            "- transactions(id, date, amount, currency, type, merchant, account_last4, category, source, sources)\n"
            "- bills(id, biller_name, amount_due, minimum_due, due_date, status)\n"
            "- subscriptions(id, merchant, amount, frequency, last_charge_date)\n"
            "- investments(id, date, institution, investment_type, amount, status)\n\n"
            f"User question: '{user_query}'\n\n"
            "Output ONLY the raw SQL query. No explanations. No markdown backticks. STRICT SELECT only."
        )
        try:
            cand = (llm.generate(prompt, timeout=20) or "").strip()
            if cand:
                cand = re.sub(r"```(?:sql)?", "", cand).replace("```", "").strip()
                if cand.lower().startswith(("select", "with")):
                    sql_query = cand
        except Exception:
            sql_query = None

    if not sql_query:
        q_low = user_query.lower()
        if "entertainment" in q_low:
            sql_query = "SELECT date, amount, merchant, category, sources FROM transactions WHERE LOWER(category) = 'entertainment' ORDER BY date DESC"
        elif "food" in q_low or "swiggy" in q_low or "zomato" in q_low:
            sql_query = "SELECT date, amount, merchant, category, sources FROM transactions WHERE LOWER(category) = 'food' OR LOWER(merchant) LIKE '%swiggy%' ORDER BY date DESC"
        elif "bill" in q_low:
            sql_query = "SELECT biller_name, amount_due, due_date, status FROM bills ORDER BY due_date ASC"
        elif "subscription" in q_low:
            sql_query = "SELECT merchant, amount, frequency, last_charge_date FROM subscriptions ORDER BY amount DESC"
        elif "notification" in q_low or "mobile" in q_low:
            sql_query = "SELECT date, amount, merchant, category, sources FROM transactions WHERE LOWER(sources) LIKE '%notification%' ORDER BY date DESC"
        elif "gmail" in q_low or "email" in q_low:
            sql_query = "SELECT date, amount, merchant, category, sources FROM transactions WHERE LOWER(sources) LIKE '%email%' ORDER BY date DESC"
        elif "total" in q_low or "how much" in q_low:
            sql_query = "SELECT category, SUM(amount) as total_amount FROM transactions WHERE type IN ('debit', 'bill') GROUP BY category ORDER BY total_amount DESC"
        else:
            sql_query = "SELECT date, amount, merchant, category, type, sources FROM transactions ORDER BY date DESC LIMIT 10"

    # Structural pre-check; the sandbox below is what actually enforces read-only, user-scoped access
    stripped = sql_query.strip().rstrip(";").strip()
    if not stripped.lower().startswith(("select", "with")) or ";" in stripped:
        return {
            "answer": "For security and privacy reasons, only read-only SELECT queries are permitted.",
            "sql": None,
            "columns": [],
            "rows": [],
        }

    try:
        col_names, rows = run_sandboxed_query(stripped, visible_user_ids(current_user))
        count = len(rows)
        if count == 0:
            answer = "No matching financial records found for your query."
        else:
            answer = f"Found {count} matching record{'s' if count != 1 else ''}."

        return {
            "answer": answer,
            "sql": stripped,
            "columns": col_names,
            "rows": rows,
        }
    except Exception as err:
        logger.info("Rejected or failed chat SQL (%s): %s", err, stripped[:120])
        return {
            "answer": "That query could not be run. Only read-only questions about your own transactions, bills, subscriptions and investments are supported.",
            "sql": stripped,
            "columns": [],
            "rows": [],
        }
