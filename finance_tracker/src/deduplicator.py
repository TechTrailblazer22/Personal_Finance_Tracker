"""Cross-source financial transaction deduplication engine.

Handles matching and merging transactions arriving across multiple sources:
- Android UPI Push Notifications (Google Pay, PhonePe, Paytm)
- Bank SMS-style push notifications (HDFC, SBI, ICICI, Axis)
- Email alerts from Gmail API

Matching rule:
  Amount (exact) + Type (exact) + Time Window (+/- 10 minutes) +
  (Merchant similarity OR Account Last 4 OR UPI Reference Number)

When matched:
  Keeps one transaction row, merges extra fields (prefers reference numbers and
  higher confidence records), and updates the 'sources' column (e.g. 'notification, email').
"""

from __future__ import annotations

from datetime import datetime, timezone
import difflib
import logging
import re
from typing import Any, Optional

from sqlalchemy import select
from sqlalchemy.orm import Session

from src.db import Transaction
from src.models import TransactionRecord

logger = logging.getLogger("finance_tracker.deduplicator")

GENERIC_MERCHANT_NAMES = {
    "bank",
    "hdfc bank",
    "state bank of india",
    "sbi",
    "icici bank",
    "axis bank",
    "kotak mahindra bank",
    "idfc first bank",
    "google pay payee",
    "google pay sender",
    "phonepe payee",
    "phonepe sender",
    "paytm payee",
    "paytm sender",
    "unknown merchant",
}


def normalize_merchant(name: str) -> str:
    """Normalize merchant string for fuzzy similarity comparison."""
    if not name:
        return ""
    s = name.lower().strip()
    # Remove corporate/payment boilerplate words
    boilerplates = [
        r"\bpvt\b", r"\bltd\b", r"\blimited\b", r"\bprivate\b",
        r"\bindia\b", r"\bpayment\b", r"\bupi\b", r"\bpay\b",
        r"\btechnologies\b", r"\bservices\b", r"\bstore\b",
    ]
    for b in boilerplates:
        s = re.sub(b, "", s)
    s = re.sub(r"[^a-z0-9\s]", " ", s)
    return " ".join(s.split())


def calculate_merchant_similarity(m1: str, m2: str) -> float:
    """Calculate similarity ratio between two merchant names (0.0 to 1.0)."""
    norm1 = normalize_merchant(m1)
    norm2 = normalize_merchant(m2)
    if not norm1 or not norm2:
        return 0.0
    if norm1 == norm2:
        return 1.0

    # Substring matching (e.g. "Swiggy" in "Swiggy Bangalore" or "Zomato" in "Zomato Media")
    if len(norm1) >= 3 and len(norm2) >= 3:
        if norm1 in norm2 or norm2 in norm1:
            return max(0.85, min(len(norm1), len(norm2)) / max(len(norm1), len(norm2)))

    # Token overlap (e.g. "Book My Show" vs "BookMyShow")
    tokens1 = set(norm1.split())
    tokens2 = set(norm2.split())
    if tokens1 and tokens2:
        overlap = tokens1.intersection(tokens2)
        if overlap:
            token_ratio = len(overlap) / max(len(tokens1), len(tokens2))
            if token_ratio >= 0.5:
                return max(0.75, token_ratio)

    # Sequence matcher with and without whitespace
    ratio = difflib.SequenceMatcher(None, norm1, norm2).ratio()
    ratio_no_spaces = difflib.SequenceMatcher(
        None, norm1.replace(" ", ""), norm2.replace(" ", "")
    ).ratio()
    return max(ratio, ratio_no_spaces)


def parse_datetime_flexible(val: Any) -> Optional[datetime]:
    """Parse timestamp into timezone-aware UTC datetime."""
    if val is None:
        return None
    if isinstance(val, datetime):
        return val if val.tzinfo else val.replace(tzinfo=timezone.utc)
    if isinstance(val, (int, float)):
        # Epoch ms or epoch seconds
        if val > 1e11:
            return datetime.fromtimestamp(val / 1000.0, tz=timezone.utc)
        return datetime.fromtimestamp(val, tz=timezone.utc)
    if isinstance(val, str):
        v = val.strip()
        clean_v = v.replace("Z", "").split("+")[0]
        for fmt in ("%Y-%m-%dT%H:%M:%S", "%Y-%m-%d %H:%M:%S"):
            try:
                dt = datetime.strptime(clean_v, fmt)
                return dt.replace(tzinfo=timezone.utc)
            except ValueError:
                pass
        # Date-only fallback
        for fmt in ("%Y-%m-%d", "%d-%m-%Y", "%d/%m/%Y"):
            try:
                dt = datetime.strptime(v[:10] if len(v) >= 10 else v, fmt)
                return dt.replace(tzinfo=timezone.utc)
            except ValueError:
                pass
    return None


def is_within_time_window(
    dt1: Optional[datetime],
    dt2: Optional[datetime],
    window_minutes: int = 10,
) -> bool:
    """Check if two timestamps are within +/- window_minutes.

    If one timestamp lacks a time component (midnight 00:00:00), verifies same calendar day.
    """
    if not dt1 or not dt2:
        return False

    has_time_1 = not (dt1.hour == 0 and dt1.minute == 0 and dt1.second == 0)
    has_time_2 = not (dt2.hour == 0 and dt2.minute == 0 and dt2.second == 0)

    if has_time_1 and has_time_2:
        diff_seconds = abs((dt1 - dt2).total_seconds())
        return diff_seconds <= window_minutes * 60

    # Date-only fallback: must be the exact same calendar date
    return dt1.date() == dt2.date()


def get_record_ref(record: TransactionRecord) -> Optional[str]:
    """Extract UPI reference or UTR from record."""
    if record.upi_ref:
        return str(record.upi_ref).strip()
    extra = record.extra_details or {}
    for key in ("upi_ref", "utr", "reference_number", "txn_id"):
        val = extra.get(key)
        if val:
            return str(val).strip()
    return None


def is_secondary_match(
    txn: Transaction,
    record: TransactionRecord,
    merchant_sim_threshold: float = 0.6,
) -> bool:
    """Check if secondary criteria match: UPI Ref OR account_last4 OR merchant similarity."""
    ref_txn = (txn.upi_ref or "").strip().lower()
    ref_rec = (get_record_ref(record) or "").strip().lower()

    # 1. UPI Reference Number / UTR match (unambiguous payment link)
    if ref_txn and ref_rec and ref_txn == ref_rec:
        return True

    # Calculate merchant similarity
    sim = calculate_merchant_similarity(txn.merchant, record.merchant)

    # 2. Merchant similarity match
    if sim >= merchant_sim_threshold:
        # If both explicitly specify different account last4, they are on different cards
        if txn.account_last4 and record.account_last4 and txn.account_last4 != record.account_last4:
            return False
        return True

    # 3. Account Last 4 match
    # When account matches, ensure merchants are not completely distinct non-generic entities
    if txn.account_last4 and record.account_last4 and txn.account_last4 == record.account_last4:
        # If one entity is a generic bank or app payee, account links them
        m1_lower = txn.merchant.lower()
        m2_lower = record.merchant.lower()
        if m1_lower in GENERIC_MERCHANT_NAMES or m2_lower in GENERIC_MERCHANT_NAMES:
            return True
        # If neither is generic, require at least moderate similarity (e.g. brand name variations)
        if sim >= 0.4:
            return True

    return False


def find_matching_transaction(
    session: Session,
    record: TransactionRecord,
    window_minutes: int = 10,
    merchant_sim_threshold: float = 0.6,
    user_id: Optional[str] = None,
) -> Optional[Transaction]:
    """Search for an existing transaction that matches the incoming record.

    Matches on:
    1. Amount (exact within 1 paisa)
    2. Type (exact: debit, credit, etc.)
    3. Time window (+/- window_minutes)
    4. (UPI reference number OR Account last 4 OR Merchant similarity)

    When user_id is given, only that user's rows are candidates, so two accounts that
    happen to pay the same amount at the same time are never merged.
    """
    # 1. Match candidates by exact type and amount
    stmt = (
        select(Transaction)
        .where(Transaction.type == record.type)
        .order_by(Transaction.id.desc())
    )
    if user_id is not None:
        stmt = stmt.where(Transaction.user_id == user_id)
    candidates = session.scalars(stmt).all()

    # Resolve timestamp for incoming record
    extra = record.extra_details or {}
    record_time = (
        parse_datetime_flexible(extra.get("posted_at_ms"))
        or parse_datetime_flexible(record.date)
    )

    for cand in candidates:
        # Exact amount match
        if abs(cand.amount - record.amount) >= 0.01:
            continue

        # Check notification hash equality first (exact repeated notification payload)
        if record.notification_hash and cand.notification_hash == record.notification_hash:
            return cand

        # Check time window (+/- 10 minutes)
        cand_time = parse_datetime_flexible(cand.date) or parse_datetime_flexible(cand.created_at)
        if not is_within_time_window(cand_time, record_time, window_minutes):
            continue

        # Check secondary match (UPI Ref OR Account Last 4 OR Merchant similarity)
        if is_secondary_match(cand, record, merchant_sim_threshold):
            return cand

    return None


def merge_transaction(
    existing: Transaction,
    incoming: TransactionRecord,
) -> Transaction:
    """Merge incoming TransactionRecord into existing Transaction.

    - Records all sources in 'sources' column (e.g. 'notification, email').
    - Sets 'source' to 'both' if both notification and email are present.
    - Prefers records with reference numbers or higher confidence.
    """
    # 1. Update sources
    existing_sources_set = set(
        s.strip() for s in (getattr(existing, "sources", None) or existing.source or "email").split(",") if s.strip()
    )
    incoming_src = (incoming.source or "email").strip()
    existing_sources_set.add(incoming_src)

    merged_sources_str = ", ".join(sorted(existing_sources_set))
    existing.sources = merged_sources_str
    if "email" in existing_sources_set and "notification" in existing_sources_set:
        existing.source = "both"
    else:
        existing.source = incoming_src

    # 2. Merge UPI reference number
    inc_ref = get_record_ref(incoming)
    if inc_ref and not getattr(existing, "upi_ref", None):
        existing.upi_ref = inc_ref

    # 3. Merge Confidence & Merchant specificity
    conf_rank = {"high": 3, "medium": 2, "low": 1}
    inc_rank = conf_rank.get(incoming.confidence, 2)
    ex_rank = conf_rank.get(existing.confidence, 2)

    ex_m_lower = existing.merchant.lower()
    inc_m_lower = incoming.merchant.lower()

    if inc_rank > ex_rank:
        existing.confidence = incoming.confidence
        if inc_m_lower not in GENERIC_MERCHANT_NAMES:
            existing.merchant = incoming.merchant
            existing.category = incoming.category
    elif ex_m_lower in GENERIC_MERCHANT_NAMES and inc_m_lower not in GENERIC_MERCHANT_NAMES:
        existing.merchant = incoming.merchant
        existing.category = incoming.category

    # 4. Merge Account Last 4
    if incoming.account_last4 and not existing.account_last4:
        existing.account_last4 = incoming.account_last4

    # A card flag from either source stands (one alert may say "credit card", the other only "card")
    if getattr(incoming, "is_card", False):
        existing.is_card = True

    # 5. Merge Source IDs
    if incoming.source_email_id and (not existing.source_email_id or existing.source_email_id.startswith("notif_")):
        existing.source_email_id = incoming.source_email_id
    if incoming.notification_hash and not existing.notification_hash:
        existing.notification_hash = incoming.notification_hash

    logger.info(
        "Merged transaction id=%d: %s ₹%.2f from '%s' [sources: %s]",
        existing.id,
        existing.type.upper(),
        existing.amount,
        existing.merchant,
        existing.sources,
    )
    return existing


def deduplicate_and_save(
    session: Session,
    record: TransactionRecord,
    window_minutes: int = 10,
    user_id: str = "default_user",
) -> tuple[Transaction, bool]:
    """Persist or merge transaction using cross-source deduplication.

    Args:
        session: Active SQLAlchemy session.
        record: Parsed incoming TransactionRecord.
        window_minutes: Time window in minutes for matching (default 10).
        user_id: User identifier for multi-user isolation.

    Returns:
        Tuple of (Transaction, is_merged: bool).
        If matching transaction exists, it is merged and is_merged=True.
        Otherwise, a new row is created and is_merged=False.
    """
    # 1. Search for duplicate candidate
    match = find_matching_transaction(
        session=session,
        record=record,
        window_minutes=window_minutes,
        user_id=user_id,
    )

    if match:
        merged_txn = merge_transaction(match, record)
        return merged_txn, True

    # 2. No duplicate found -> Create new transaction row
    source_email = record.source_email_id or (
        f"notif_{record.notification_hash[:20]}" if record.notification_hash else "unknown"
    )
    initial_sources = record.sources or record.source or "email"
    upi_ref = get_record_ref(record)
    extra = record.extra_details or {}
    notif_key = extra.get("notification_key")

    new_txn = Transaction(
        user_id=user_id,
        date=record.date,
        amount=record.amount,
        currency=record.currency,
        type=record.type,
        merchant=record.merchant,
        account_last4=record.account_last4,
        category=record.category,
        source_email_id=source_email,
        source=record.source or "email",
        sources=initial_sources,
        notification_hash=record.notification_hash,
        notification_key=notif_key,
        upi_ref=upi_ref,
        confidence=record.confidence,
        dedup_hash=record.dedup_key,
        is_card=bool(getattr(record, "is_card", False)),
    )
    session.add(new_txn)
    logger.info(
        "Created new transaction: %s ₹%.2f from '%s' [source: %s, user: %s]",
        new_txn.type.upper(),
        new_txn.amount,
        new_txn.merchant,
        new_txn.source,
        user_id,
    )
    return new_txn, False
