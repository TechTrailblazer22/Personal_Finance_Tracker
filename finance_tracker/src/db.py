"""Database models, connection management, and privacy-preserving storage for SQLite.

PRIVACY GUARANTEE:
This database stores ONLY structured extracted financial fields.
Raw email bodies (text or HTML) are NEVER stored in any table.
Only sender, email ID, and extracted transaction records are retained.
"""

from __future__ import annotations

from datetime import datetime, timezone
import logging
import os
from pathlib import Path
from typing import Any, Optional
import uuid

from dotenv import load_dotenv
from sqlalchemy import (
    BigInteger,
    Boolean,
    Column,
    DateTime,
    Float,
    ForeignKey,
    Index,
    Integer,
    String,
    Text,
    create_engine,
    func,
    select,
    text,
)
from sqlalchemy.engine import Engine
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import DeclarativeBase, Session, sessionmaker

from src.models import TransactionRecord

load_dotenv()
logger = logging.getLogger("finance_tracker.db")

# Minimum gap between last_login_at refreshes, so authenticated reads don't write on every call
LAST_LOGIN_REFRESH_SECONDS = 300


class Base(DeclarativeBase):
    """SQLAlchemy declarative base class."""
    pass


# ------------------------------------------------------------------------------
# Database Tables (Schema)
# ------------------------------------------------------------------------------

class User(Base):
    """Stores user identity registered via Auth0 / OAuth2 (Google, Microsoft, etc.)."""

    __tablename__ = "users"

    id = Column(Integer, primary_key=True, autoincrement=True)
    auth0_id = Column(String(128), unique=True, nullable=False, index=True)
    email = Column(String(255), nullable=True, index=True)
    name = Column(String(255), nullable=True)
    picture = Column(String(512), nullable=True)
    provider = Column(String(50), nullable=True)  # google-oauth2, local, etc.
    password_hash = Column(String(255), nullable=True)
    # True once we know the person controls this mailbox (Google says so, or they used an emailed link)
    email_verified = Column(Boolean, nullable=False, default=False)
    # Bumped when a password is reset: sessions signed before that moment stop working
    session_epoch = Column(Integer, nullable=False, default=0)
    # Count credit-card spending when the card's bill is paid from the bank, not when the card is swiped
    count_cards_at_payment = Column(Boolean, nullable=False, default=False)
    created_at = Column(
        DateTime,
        default=lambda: datetime.now(timezone.utc),
        nullable=False,
    )
    last_login_at = Column(
        DateTime,
        default=lambda: datetime.now(timezone.utc),
        nullable=False,
    )


class Transaction(Base):
    """Stores extracted financial transactions (debit, credit, investment, bill)."""

    __tablename__ = "transactions"

    id = Column(Integer, primary_key=True, autoincrement=True)
    user_id = Column(String(128), nullable=False, default="default_user", index=True)
    date = Column(String(30), nullable=False, index=True)
    amount = Column(Float, nullable=False)
    currency = Column(String(10), default="INR", nullable=False)
    type = Column(String(20), nullable=False, index=True)  # debit, credit, investment, bill
    merchant = Column(String(100), nullable=False, index=True)
    account_last4 = Column(String(10), nullable=True)
    category = Column(String(50), nullable=False, default="Other", index=True)
    source_email_id = Column(String(64), nullable=True, index=True)
    source = Column(String(20), nullable=False, default="email", index=True)  # email, notification, both
    sources = Column(String(50), nullable=False, default="email", index=True)  # email, notification, notification, email
    notification_hash = Column(String(64), nullable=True, index=True)
    notification_key = Column(String(120), nullable=True, index=True)
    # Time of day (HH:MM:SS, Indian time) the message was delivered; the date column stays date-only for SMS
    txn_time = Column(String(8), nullable=True)
    # Fingerprint of the SMS *shape* (digits/URLs collapsed); lets "not a transaction" block future look-alikes
    template_hash = Column(String(32), nullable=True, index=True)
    # The money moved on a credit card. When the user counts card spending at payment time, these rows are
    # left out of spend and income, and the later bank debit that pays the card's bill counts instead.
    is_card = Column(Boolean, nullable=False, default=False)
    upi_ref = Column(String(64), nullable=True, index=True)
    confidence = Column(String(10), nullable=False, default="high")  # high, medium, low
    dedup_hash = Column(String(64), nullable=False, unique=True, index=True)
    created_at = Column(
        DateTime,
        default=lambda: datetime.now(timezone.utc),
        nullable=False,
    )

    __table_args__ = (
        Index("idx_txn_date_category", "date", "category"),
        Index("idx_txn_source", "source"),
        Index("idx_txn_sources", "sources"),
        Index("idx_txn_notification_hash", "notification_hash"),
        Index("idx_txn_upi_ref", "upi_ref"),
        Index("idx_txn_user_id", "user_id"),
    )


class PasswordReset(Base):
    """A pending "forgot password" link. Only a hash of the secret is stored; each link works once."""

    __tablename__ = "password_resets"

    id = Column(Integer, primary_key=True, autoincrement=True)
    user_id = Column(String(128), nullable=False, index=True)  # users.auth0_id
    token_hash = Column(String(64), nullable=False, unique=True, index=True)
    expires_at = Column(DateTime, nullable=False)
    used_at = Column(DateTime, nullable=True)
    created_at = Column(DateTime, default=lambda: datetime.now(timezone.utc), nullable=False)


class AppMeta(Base):
    """Small key/value facts about this database itself (for example which copy of it this is)."""

    __tablename__ = "app_meta"

    key = Column(String(50), primary_key=True)
    value = Column(String(200), nullable=False)


class PhoneSyncRequest(Base):
    """The website asking this account's phone app to check its messages for a date window (see phone_sync)."""

    __tablename__ = "phone_sync_requests"

    id = Column(Integer, primary_key=True, autoincrement=True)
    user_id = Column(String(128), nullable=False, index=True)
    start_date = Column(String(10), nullable=True)  # YYYY-MM-DD, inclusive; None = from the beginning
    end_date = Column(String(10), nullable=True)  # YYYY-MM-DD, inclusive; None = up to now
    status = Column(String(12), nullable=False, default="pending")  # pending | claimed | done | failed
    imported = Column(Integer, nullable=False, default=0)
    message = Column(String(200), nullable=True)
    created_at = Column(DateTime, default=lambda: datetime.now(timezone.utc), nullable=False)
    claimed_at = Column(DateTime, nullable=True)
    completed_at = Column(DateTime, nullable=True)

    __table_args__ = (Index("idx_phone_sync_user_status", "user_id", "status"),)


class SmsBlockedTemplate(Base):
    """SMS shapes that must never be imported again.

    user_id is a real account for "this is not a transaction" clicks, or '*' for shapes the LLM judge
    rejected (ads repeat verbatim, so that verdict is shared). Only a hash is kept, never the message.
    """

    __tablename__ = "sms_blocked_templates"

    id = Column(Integer, primary_key=True, autoincrement=True)
    user_id = Column(String(128), nullable=False, index=True)
    template_hash = Column(String(32), nullable=False, index=True)
    source = Column(String(10), nullable=False)  # user | llm
    reason = Column(String(120), nullable=True)
    created_at = Column(
        DateTime,
        default=lambda: datetime.now(timezone.utc),
        nullable=False,
    )

    __table_args__ = (Index("uq_blocked_user_template", "user_id", "template_hash", unique=True),)


class Subscription(Base):
    """Stores recurring services, subscriptions, and monitors price hikes."""

    __tablename__ = "subscriptions"

    id = Column(Integer, primary_key=True, autoincrement=True)
    user_id = Column(String(128), nullable=False, default="default_user", index=True)
    merchant = Column(String(100), nullable=False, index=True)
    amount = Column(Float, nullable=False)
    currency = Column(String(10), default="INR", nullable=False)
    frequency = Column(String(20), default="monthly", nullable=False)  # monthly, yearly
    last_charge_date = Column(String(30), nullable=False)
    next_expected_date = Column(String(30), nullable=True)
    category = Column(String(50), default="Subscriptions", nullable=False)
    is_active = Column(Boolean, default=True, nullable=False)
    previous_amount = Column(Float, nullable=True)
    price_hike_detected = Column(Boolean, default=False, nullable=False)
    source_email_id = Column(String(64), nullable=True)
    created_at = Column(
        DateTime,
        default=lambda: datetime.now(timezone.utc),
        nullable=False,
    )
    updated_at = Column(
        DateTime,
        default=lambda: datetime.now(timezone.utc),
        onupdate=lambda: datetime.now(timezone.utc),
        nullable=False,
    )


class Bill(Base):
    """Stores upcoming bills, due dates, and payment statuses."""

    __tablename__ = "bills"

    id = Column(Integer, primary_key=True, autoincrement=True)
    user_id = Column(String(128), nullable=False, default="default_user", index=True)
    biller_name = Column(String(100), nullable=False, index=True)
    amount_due = Column(Float, nullable=False)
    minimum_due = Column(Float, nullable=True)
    due_date = Column(String(30), nullable=False, index=True)
    status = Column(String(20), default="pending", nullable=False)  # pending, paid, overdue
    account_last4 = Column(String(10), nullable=True)
    source_email_id = Column(String(64), nullable=False, unique=True, index=True)
    paid_date = Column(String(30), nullable=True)
    created_at = Column(
        DateTime,
        default=lambda: datetime.now(timezone.utc),
        nullable=False,
    )


class Investment(Base):
    """Stores investment activity: SIPs, buy/sell, FD maturities, statements."""

    __tablename__ = "investments"

    id = Column(Integer, primary_key=True, autoincrement=True)
    user_id = Column(String(128), nullable=False, default="default_user", index=True)
    date = Column(String(30), nullable=False, index=True)
    institution = Column(String(100), nullable=False, index=True)  # Zerodha, Groww, CAMS, etc.
    investment_type = Column(String(30), nullable=False)  # SIP, buy, sell, FD, statement
    amount = Column(Float, nullable=True)
    units = Column(Float, nullable=True)
    nav = Column(Float, nullable=True)
    folio_or_account = Column(String(50), nullable=True)
    status = Column(String(20), default="success", nullable=False)  # success, failed, matured
    source_email_id = Column(String(64), nullable=True, index=True)
    created_at = Column(
        DateTime,
        default=lambda: datetime.now(timezone.utc),
        nullable=False,
    )


class ProcessedEmail(Base):
    """Tracks email processing history to prevent re-processing without storing raw body."""

    __tablename__ = "processed_emails"

    id = Column(Integer, primary_key=True, autoincrement=True)
    email_id = Column(String(64), nullable=False, unique=True, index=True)
    thread_id = Column(String(64), nullable=True)
    internal_date_ms = Column(BigInteger, nullable=False, index=True)
    received_date = Column(String(30), nullable=False)
    sender_email = Column(String(120), nullable=False)
    subject = Column(String(255), nullable=False)
    status = Column(String(30), nullable=False)  # parsed, skipped_non_financial, failed
    parser_used = Column(String(50), nullable=True)
    processed_at = Column(
        DateTime,
        default=lambda: datetime.now(timezone.utc),
        nullable=False,
    )


class ProcessedNotification(Base):
    """Tracks notification processing history to guarantee idempotency without storing raw body.

    PRIVACY GUARANTEE:
    This table stores ONLY package name, metadata, and the SHA-256 idempotency hash.
    Raw notification title, message body, or OTPs are NEVER stored.
    """

    __tablename__ = "processed_notifications"

    id = Column(Integer, primary_key=True, autoincrement=True)
    notification_hash = Column(String(64), nullable=False, unique=True, index=True)
    package_name = Column(String(120), nullable=False, index=True)
    notification_key = Column(String(120), nullable=True)
    device_id = Column(String(64), nullable=True)
    posted_at_ms = Column(BigInteger, nullable=False, index=True)
    status = Column(String(40), nullable=False)  # parsed, ignored_not_allowlisted, ignored_otp, ignored_non_transaction, ignored_not_financial, duplicate
    parser_used = Column(String(50), nullable=True)
    created_at = Column(
        DateTime,
        default=lambda: datetime.now(timezone.utc),
        nullable=False,
    )


# ------------------------------------------------------------------------------
# Database Connection & Engine
# ------------------------------------------------------------------------------

def get_db_path(custom_path: Optional[str | Path] = None) -> Path:
    """Resolve database file path."""
    if custom_path:
        return Path(custom_path)
    env_db = os.getenv("DATABASE_PATH")
    if env_db:
        return Path(env_db)
    project_root = Path(__file__).resolve().parent.parent
    return project_root / "data" / "finance.db"


def get_engine(db_path: Optional[str | Path] = None) -> Engine:
    """Create SQLAlchemy SQLite engine with thread safety."""
    path = get_db_path(db_path)
    path.parent.mkdir(parents=True, exist_ok=True)
    db_url = f"sqlite:///{path.as_posix()}"
    return create_engine(db_url, connect_args={"check_same_thread": False})


def get_session_factory(engine: Optional[Engine] = None) -> sessionmaker[Session]:
    """Create sessionmaker for the database engine."""
    eng = engine or get_engine()
    return sessionmaker(autocommit=False, autoflush=False, bind=eng)


def _migrate_db(engine: Engine) -> None:
    """Apply lightweight backward-compatible migrations without breaking existing data."""
    try:
        with engine.connect() as conn:
            result = conn.execute(text("PRAGMA table_info(transactions)"))
            columns = [row[1] for row in result.fetchall()]

            if columns and "source" not in columns:
                logger.info("Migrating transactions table: adding 'source' column...")
                conn.execute(text("ALTER TABLE transactions ADD COLUMN source VARCHAR(20) NOT NULL DEFAULT 'email'"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_txn_source ON transactions (source)"))

            if columns and "notification_hash" not in columns:
                logger.info("Migrating transactions table: adding 'notification_hash' column...")
                conn.execute(text("ALTER TABLE transactions ADD COLUMN notification_hash VARCHAR(64)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_txn_notification_hash ON transactions (notification_hash)"))

            if columns and "sources" not in columns:
                logger.info("Migrating transactions table: adding 'sources' column...")
                conn.execute(text("ALTER TABLE transactions ADD COLUMN sources VARCHAR(50) NOT NULL DEFAULT 'email'"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_txn_sources ON transactions (sources)"))

            if columns and "upi_ref" not in columns:
                logger.info("Migrating transactions table: adding 'upi_ref' column...")
                conn.execute(text("ALTER TABLE transactions ADD COLUMN upi_ref VARCHAR(64)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_txn_upi_ref ON transactions (upi_ref)"))

            if columns and "notification_key" not in columns:
                logger.info("Migrating transactions table: adding 'notification_key' column...")
                conn.execute(text("ALTER TABLE transactions ADD COLUMN notification_key VARCHAR(120)"))

            # Migration: user_id for transactions
            if columns and "user_id" not in columns:
                logger.info("Migrating transactions table: adding 'user_id' column...")
                conn.execute(text("ALTER TABLE transactions ADD COLUMN user_id VARCHAR(128) NOT NULL DEFAULT 'default_user'"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_txn_user_id ON transactions (user_id)"))
                conn.execute(text("UPDATE transactions SET user_id = 'default_user' WHERE user_id IS NULL OR user_id = ''"))

            # Migration: delivery time and SMS template fingerprint
            if columns and "txn_time" not in columns:
                logger.info("Migrating transactions table: adding 'txn_time' column...")
                conn.execute(text("ALTER TABLE transactions ADD COLUMN txn_time VARCHAR(8)"))
            if columns and "template_hash" not in columns:
                logger.info("Migrating transactions table: adding 'template_hash' column...")
                conn.execute(text("ALTER TABLE transactions ADD COLUMN template_hash VARCHAR(32)"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS ix_transactions_template_hash ON transactions (template_hash)"))

            if columns and "is_card" not in columns:
                logger.info("Migrating transactions table: adding 'is_card' column...")
                conn.execute(text("ALTER TABLE transactions ADD COLUMN is_card BOOLEAN NOT NULL DEFAULT 0"))

            # Migration: user_id for subscriptions
            sub_res = conn.execute(text("PRAGMA table_info(subscriptions)"))
            sub_cols = [row[1] for row in sub_res.fetchall()]
            if sub_cols and "user_id" not in sub_cols:
                logger.info("Migrating subscriptions table: adding 'user_id' column...")
                conn.execute(text("ALTER TABLE subscriptions ADD COLUMN user_id VARCHAR(128) NOT NULL DEFAULT 'default_user'"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_sub_user_id ON subscriptions (user_id)"))
                conn.execute(text("UPDATE subscriptions SET user_id = 'default_user' WHERE user_id IS NULL OR user_id = ''"))

            # Migration: user_id for bills
            bill_res = conn.execute(text("PRAGMA table_info(bills)"))
            bill_cols = [row[1] for row in bill_res.fetchall()]
            if bill_cols and "user_id" not in bill_cols:
                logger.info("Migrating bills table: adding 'user_id' column...")
                conn.execute(text("ALTER TABLE bills ADD COLUMN user_id VARCHAR(128) NOT NULL DEFAULT 'default_user'"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_bill_user_id ON bills (user_id)"))
                conn.execute(text("UPDATE bills SET user_id = 'default_user' WHERE user_id IS NULL OR user_id = ''"))

            # Migration: user_id for investments
            inv_res = conn.execute(text("PRAGMA table_info(investments)"))
            inv_cols = [row[1] for row in inv_res.fetchall()]
            if inv_cols and "user_id" not in inv_cols:
                logger.info("Migrating investments table: adding 'user_id' column...")
                conn.execute(text("ALTER TABLE investments ADD COLUMN user_id VARCHAR(128) NOT NULL DEFAULT 'default_user'"))
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_inv_user_id ON investments (user_id)"))
                conn.execute(text("UPDATE investments SET user_id = 'default_user' WHERE user_id IS NULL OR user_id = ''"))

            # Migration: password_hash for users
            usr_res = conn.execute(text("PRAGMA table_info(users)"))
            usr_cols = [row[1] for row in usr_res.fetchall()]
            if usr_cols and "password_hash" not in usr_cols:
                logger.info("Migrating users table: adding 'password_hash' column...")
                conn.execute(text("ALTER TABLE users ADD COLUMN password_hash VARCHAR(255)"))
            if usr_cols and "email_verified" not in usr_cols:
                logger.info("Migrating users table: adding 'email_verified' column...")
                conn.execute(text("ALTER TABLE users ADD COLUMN email_verified BOOLEAN NOT NULL DEFAULT 0"))
                # Accounts that came from Google / Microsoft had their email verified by that provider
                conn.execute(text("UPDATE users SET email_verified = 1 WHERE provider IS NOT NULL AND provider != 'local'"))
            if usr_cols and "session_epoch" not in usr_cols:
                logger.info("Migrating users table: adding 'session_epoch' column...")
                conn.execute(text("ALTER TABLE users ADD COLUMN session_epoch INTEGER NOT NULL DEFAULT 0"))
            if usr_cols and "count_cards_at_payment" not in usr_cols:
                logger.info("Migrating users table: adding 'count_cards_at_payment' column...")
                conn.execute(text("ALTER TABLE users ADD COLUMN count_cards_at_payment BOOLEAN NOT NULL DEFAULT 0"))

            # Migration: the phone app used to store the account email as user_id, while web
            # accounts are keyed by their auth id. Re-attribute those rows to the real account.
            existing_tables = {row[0] for row in conn.execute(text("SELECT name FROM sqlite_master WHERE type='table'"))}
            if "users" in existing_tables:
                for table in ("transactions", "subscriptions", "bills", "investments"):
                    if table not in existing_tables:
                        continue
                    owner = f"SELECT u.auth0_id FROM users u WHERE lower(u.email) = lower({table}.user_id)"
                    conn.execute(text(
                        f"UPDATE {table} SET user_id = ({owner}) "
                        f"WHERE user_id LIKE '%@%' AND EXISTS ({owner})"
                    ))

            # The ledger is always read for one user, newest first, often within a date range
            if existing_tables and "transactions" in existing_tables:
                conn.execute(text("CREATE INDEX IF NOT EXISTS idx_txn_user_date_id ON transactions (user_id, date, id)"))

            conn.commit()
    except Exception as e:
        logger.warning("Database migration encountered warning: %s", e)


def migrate_dates_to_ist(engine: Engine) -> int:
    """One-time: rows with a time of day ('...T18:30:43') were stored in UTC; store them in Indian time.

    Every date filter, month total and the dashboard read the stored text, so a payment made shortly after
    midnight in India sat in the previous day (or month) of the UTC text. Runs once per database (a flag in
    app_meta) and returns how many rows it changed.
    """
    from datetime import timedelta

    ist = timezone(timedelta(hours=5, minutes=30))
    changed = 0
    with Session(engine) as session:
        if session.get(AppMeta, "dates_in_ist") is not None:
            return 0
        rows = session.execute(
            select(Transaction.id, Transaction.date).where(Transaction.date.like("____-__-__T%") | Transaction.date.like("____-__-__ %"))
        ).all()
        for row_id, raw in rows:
            clean = (raw or "").replace("Z", "").split("+")[0]
            try:
                parsed = datetime.strptime(clean[:19].replace("T", " "), "%Y-%m-%d %H:%M:%S").replace(tzinfo=timezone.utc)
            except ValueError:
                continue
            session.execute(
                text("UPDATE transactions SET date = :d WHERE id = :i"),
                {"d": parsed.astimezone(ist).strftime("%Y-%m-%dT%H:%M:%S"), "i": row_id},
            )
            changed += 1
        session.add(AppMeta(key="dates_in_ist", value=datetime.now(timezone.utc).isoformat()))
        session.commit()
    if changed:
        logger.info("Converted %d stored timestamps from UTC to Indian time", changed)
    return changed


def get_instance_id(session: Session) -> str:
    """An id that belongs to this database file. A brand-new (or wiped and recreated) database gets a new
    one, which is how a client learns that everything it uploaded earlier is gone and must be sent again.
    """
    row = session.get(AppMeta, "instance_id")
    if row is None:
        row = AppMeta(key="instance_id", value=uuid.uuid4().hex)
        session.add(row)
        try:
            session.commit()
        except IntegrityError:  # two requests created it at once: use the winner
            session.rollback()
            row = session.get(AppMeta, "instance_id")
    return row.value


def init_db(engine: Optional[Engine] = None) -> None:
    """Initialize database tables if they do not exist and apply migrations."""
    eng = engine or get_engine()
    Base.metadata.create_all(bind=eng)
    _migrate_db(eng)
    try:
        migrate_dates_to_ist(eng)
    except Exception as e:  # never stop the server from starting; the flag is not set, so it retries next time
        logger.error("Could not convert stored timestamps to Indian time: %s", type(e).__name__)
    logger.info("Database initialized successfully at %s", eng.url)


# ------------------------------------------------------------------------------
# Repository Functions
# ------------------------------------------------------------------------------

def get_or_create_user(
    session: Session,
    auth0_id: str,
    email: Optional[str] = None,
    name: Optional[str] = None,
    picture: Optional[str] = None,
    provider: Optional[str] = None,
) -> User:
    """Find existing user by auth0_id or create new user profile."""
    stmt = select(User).where(User.auth0_id == auth0_id)
    user = session.scalar(stmt)
    now = datetime.now(timezone.utc)
    if user:
        # Called on every authenticated request: only write when something actually changes
        dirty = False
        last_login = user.last_login_at
        if last_login is not None and last_login.tzinfo is None:
            last_login = last_login.replace(tzinfo=timezone.utc)
        if last_login is None or (now - last_login).total_seconds() > LAST_LOGIN_REFRESH_SECONDS:
            user.last_login_at = now
            dirty = True
        if email and not user.email:
            user.email = email
            dirty = True
        if name and not user.name:
            user.name = name
            dirty = True
        if picture and not user.picture:
            user.picture = picture
            dirty = True
        if provider and not user.provider:
            user.provider = provider
            dirty = True
        if not dirty:
            return user
    else:
        user = User(
            auth0_id=auth0_id,
            email=email,
            name=name,
            picture=picture,
            provider=provider,
            created_at=now,
            last_login_at=now,
        )
        session.add(user)
    session.commit()
    return user


class SqlVerdictStore:
    """Blocked-SMS-template lookups for one user, backed by the database.

    Writes are also kept in memory because sessions here run with autoflush off, so a template
    blocked earlier in the same import batch would otherwise be invisible to later messages.
    """

    GLOBAL = "*"

    def __init__(self, session: Session, user_id: str) -> None:
        self.session = session
        self.user_id = user_id
        self._pending: dict[str, str] = {}

    def blocked_by(self, template_hash: str) -> Optional[str]:
        """'user' / 'llm' if this template is blocked for the user, else None."""
        if template_hash in self._pending:
            return self._pending[template_hash]
        row = self.session.scalar(
            select(SmsBlockedTemplate.source)
            .where(
                SmsBlockedTemplate.template_hash == template_hash,
                SmsBlockedTemplate.user_id.in_([self.user_id, self.GLOBAL]),
            )
            .order_by(SmsBlockedTemplate.source.desc())  # 'user' sorts after 'llm'
            .limit(1)
        )
        return row

    def block(self, template_hash: str, source: str, reason: Optional[str] = None) -> None:
        """Record a template as blocked (idempotent). 'llm' blocks are shared across users."""
        owner = self.GLOBAL if source == "llm" else self.user_id
        if self._pending.get(template_hash) == source:
            return
        if self.session.scalar(
            select(SmsBlockedTemplate.id).where(
                SmsBlockedTemplate.user_id == owner, SmsBlockedTemplate.template_hash == template_hash
            )
        ):
            self._pending[template_hash] = source
            return
        self.session.add(
            SmsBlockedTemplate(user_id=owner, template_hash=template_hash, source=source, reason=(reason or "")[:120])
        )
        self._pending[template_hash] = source


def get_user_by_auth0_id(session: Session, auth0_id: str) -> Optional[User]:
    """Retrieve user record by auth0_id."""
    stmt = select(User).where(User.auth0_id == auth0_id)
    return session.scalar(stmt)

def is_email_processed(session: Session, email_id: str) -> bool:
    """Check if a Gmail message has already been processed."""
    stmt = select(ProcessedEmail.id).where(ProcessedEmail.email_id == email_id)
    return session.scalar(stmt) is not None


def record_processed_email(
    session: Session,
    email_id: str,
    internal_date_ms: int,
    received_date: str,
    sender_email: str,
    subject: str,
    status: str,
    thread_id: Optional[str] = None,
    parser_used: Optional[str] = None,
) -> ProcessedEmail:
    """Log an email as processed in processed_emails table."""
    rec = ProcessedEmail(
        email_id=email_id,
        thread_id=thread_id,
        internal_date_ms=internal_date_ms,
        received_date=received_date,
        sender_email=sender_email[:120],
        subject=subject[:255],
        status=status,
        parser_used=parser_used,
    )
    session.add(rec)
    return rec


def is_notification_processed(session: Session, notification_hash: str) -> bool:
    """Check if an Android notification has already been processed or logged."""
    stmt = select(ProcessedNotification.id).where(
        ProcessedNotification.notification_hash == notification_hash
    )
    if session.scalar(stmt) is not None:
        return True
    # Also check transactions table
    stmt_txn = select(Transaction.id).where(
        Transaction.notification_hash == notification_hash
    )
    return session.scalar(stmt_txn) is not None


def record_processed_notification(
    session: Session,
    notification_hash: str,
    package_name: str,
    posted_at_ms: int,
    status: str,
    notification_key: Optional[str] = None,
    device_id: Optional[str] = None,
    parser_used: Optional[str] = None,
) -> ProcessedNotification:
    """Log notification processing status without storing raw body text.

    PRIVACY GUARANTEE: Never stores raw notification title, text, or OTPs.
    """
    rec = ProcessedNotification(
        notification_hash=notification_hash,
        package_name=package_name[:120],
        notification_key=notification_key[:120] if notification_key else None,
        device_id=device_id[:64] if device_id else None,
        posted_at_ms=posted_at_ms,
        status=status[:40],
        parser_used=parser_used[:50] if parser_used else None,
    )
    session.add(rec)
    return rec


def save_transaction(
    session: Session,
    record: TransactionRecord,
    user_id: str = "default_user",
) -> Optional[Transaction]:
    """Persist a parsed TransactionRecord or merge with cross-source duplicate.

    Returns:
        Created or merged Transaction object, or None if skipped as identical duplicate.
    """
    from src.deduplicator import deduplicate_and_save

    # Exact dedup_hash check for identical email/notification re-posts
    stmt = select(Transaction).where(Transaction.dedup_hash == record.dedup_key)
    existing = session.scalar(stmt)
    if existing:
        logger.debug(
            "Skipping duplicate transaction dedup_hash=%s (source=%s)",
            record.dedup_key[:10],
            record.source,
        )
        return None

    txn, is_merged = deduplicate_and_save(session, record, user_id=user_id)
    return txn


def save_bill_from_record(
    session: Session,
    record: TransactionRecord,
    user_id: str = "default_user",
) -> Optional[Bill]:
    """Save or update bill details if transaction is of type 'bill'."""
    if record.type != "bill":
        return None

    stmt = select(Bill).where(Bill.source_email_id == record.source_email_id)
    existing = session.scalar(stmt)
    if existing:
        return existing

    extra = record.extra_details or {}
    due_date = extra.get("due_date") or record.date
    min_due = extra.get("minimum_amount_due")

    bill = Bill(
        user_id=user_id,
        biller_name=record.merchant,
        amount_due=record.amount,
        minimum_due=min_due,
        due_date=due_date,
        status="pending",
        account_last4=record.account_last4,
        source_email_id=record.source_email_id,
    )
    session.add(bill)
    return bill


def save_investment_from_record(
    session: Session,
    record: TransactionRecord,
    user_id: str = "default_user",
) -> Optional[Investment]:
    """Save investment activity record."""
    if record.type != "investment":
        return None

    inv = Investment(
        user_id=user_id,
        date=record.date,
        institution=record.merchant,
        investment_type="SIP",
        amount=record.amount,
        folio_or_account=record.account_last4,
        source_email_id=record.source_email_id,
        status="success",
    )
    session.add(inv)
    return inv


def get_all_transactions(
    session: Session,
    limit: Optional[int] = None,
) -> list[Transaction]:
    """Fetch transactions ordered by date descending."""
    stmt = select(Transaction).order_by(Transaction.date.desc())
    if limit:
        stmt = stmt.limit(limit)
    return list(session.scalars(stmt).all())


def get_pending_bills(session: Session) -> list[Bill]:
    """Fetch pending upcoming bills ordered by due date."""
    stmt = select(Bill).where(Bill.status == "pending").order_by(Bill.due_date.asc())
    return list(session.scalars(stmt).all())


# ------------------------------------------------------------------------------
# Data Wipe Command
# ------------------------------------------------------------------------------

def wipe_all_data(db_path: Optional[str | Path] = None) -> None:
    """Wipe all financial data, drop all tables, and reset state.

    CRITICAL PRIVACY & RESET FEATURE:
    Deletes all transaction, subscription, bill, investment, and processed email records.
    Also clears the local sync_state.json to enable a fresh start.
    """
    path = get_db_path(db_path)
    engine = get_engine(path)

    # 1. Drop all tables
    Base.metadata.drop_all(bind=engine)
    logger.info("Dropped all tables from database: %s", path)

    # 2. Recreate clean empty schema
    Base.metadata.create_all(bind=engine)
    logger.info("Recreated clean database schema at: %s", path)
    engine.dispose()

    # 3. Clear sync_state.json
    project_root = Path(__file__).resolve().parent.parent
    state_file = project_root / "data" / "sync_state.json"
    if state_file.exists():
        state_file.unlink()
        logger.info("Cleared sync state at %s", state_file)

    logger.info("ALL DATA WIPED SUCCESSFULLY in one step.")


def main() -> None:
    """CLI handler for database management and wiping."""
    import argparse
    import sys

    parser = argparse.ArgumentParser(
        description="Personal Finance Tracker - Database Management",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument(
        "--init",
        action="store_true",
        help="Initialize database tables",
    )
    parser.add_argument(
        "--wipe",
        action="store_true",
        help="Wipe all tables, reset sync state, and delete all records",
    )
    parser.add_argument(
        "--confirm",
        "-y",
        action="store_true",
        help="Confirm wipe operation without prompting",
    )
    parser.add_argument(
        "--stats",
        action="store_true",
        help="Display current record counts across all tables",
    )
    parser.add_argument(
        "--view",
        type=str,
        nargs="?",
        const="transactions",
        choices=["transactions", "bills", "subscriptions", "investments", "processed_emails"],
        help="View records in a table (default: transactions)",
    )

    args = parser.parse_args()

    if args.view:
        if hasattr(sys.stdout, "reconfigure"):
            try:
                sys.stdout.reconfigure(encoding="utf-8", errors="replace")
            except Exception:
                pass

        engine = get_engine()
        init_db(engine)
        SessionLocal = get_session_factory(engine)
        table_name = args.view
        with SessionLocal() as session:
            if table_name == "transactions":
                records = get_all_transactions(session)
                print("\n" + "=" * 115)
                print(f"{'ID':<4} | {'DATE':<12} | {'TYPE':<7} | {'AMOUNT (INR)':<14} | {'CATEGORY':<14} | {'ACC':<6} | {'MERCHANT':<25} | {'CONF'}")
                print("-" * 115)
                for r in records:
                    acc = r.account_last4 or "----"
                    print(f"{r.id:<4} | {r.date:<12} | {r.type.upper():<7} | Rs.{r.amount:>9.2f}  | {r.category:<14} | {acc:<6} | {r.merchant[:25]:<25} | {r.confidence}")
                print("=" * 115 + f"\nTotal records: {len(records)}\n")
            elif table_name == "bills":
                records = get_pending_bills(session)
                print("\n" + "=" * 90)
                print(f"{'ID':<4} | {'DUE DATE':<12} | {'AMOUNT DUE':<14} | {'STATUS':<10} | {'BILLER'}")
                print("-" * 90)
                for b in records:
                    print(f"{b.id:<4} | {b.due_date:<12} | Rs.{b.amount_due:>9.2f}  | {b.status:<10} | {b.biller_name}")
                print("=" * 90 + f"\nTotal records: {len(records)}\n")
            else:
                import sqlite3
                conn = sqlite3.connect(get_db_path())
                cur = conn.cursor()
                cur.execute(f"SELECT * FROM {table_name} LIMIT 50")
                rows = cur.fetchall()
                col_names = [description[0] for description in cur.description]
                print(f"\n--- {table_name.upper()} ({len(rows)} records) ---")
                print(" | ".join(col_names))
                print("-" * 80)
                for row in rows:
                    print(row)
                conn.close()
        return

    if args.wipe:
        if not args.confirm:
            answer = input(
                "WARNING: This will permanently delete ALL transactions, bills, subscriptions, "
                "investments, and reset sync history. Are you sure? [y/N]: "
            )
            if answer.strip().lower() not in ("y", "yes"):
                print("Operation cancelled.")
                sys.exit(0)
        wipe_all_data()
        print("Done. All tables and sync state have been completely wiped.")
        return

    if args.init:
        init_db()
        print("Database initialized successfully.")
        return

    if args.stats:
        engine = get_engine()
        init_db(engine)
        SessionLocal = get_session_factory(engine)
        with SessionLocal() as session:
            txns = session.scalar(select(func.count(Transaction.id))) or 0
            bills = session.scalar(select(func.count(Bill.id))) or 0
            subs = session.scalar(select(func.count(Subscription.id))) or 0
            invs = session.scalar(select(func.count(Investment.id))) or 0
            emails = session.scalar(select(func.count(ProcessedEmail.id))) or 0

            print("\n" + "=" * 45)
            print("        DATABASE RECORDS SUMMARY")
            print("=" * 45)
            print(f"Transactions:      {txns}")
            print(f"Bills:             {bills}")
            print(f"Subscriptions:     {subs}")
            print(f"Investments:       {invs}")
            print(f"Processed Emails:  {emails}")
            print("=" * 45 + "\n")
        return

    parser.print_help()


if __name__ == "__main__":
    main()
