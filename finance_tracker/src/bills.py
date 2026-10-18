"""Bills found in SMS statement / due-date reminders.

A reminder such as

    E-statement of SBI Credit Card ending XX19 dated 05/10/2026 has been mailed.
    Total Amt Due Rs 430; Min Amt Due Rs 200; Payable by 25/10/2026.

is *not* a transaction (no money moved), so the transaction classifier rejects it. It is exactly what
the Bills page is for, though, and for an SMS-only user it is the only source there is: statement
emails (Gmail sync) create bills for the mailbox owner and nobody else.

The parser is deliberately strict: it needs an amount that is labelled as *due* and a due date. A
message with neither is left alone rather than guessed at.
"""

from __future__ import annotations

import hashlib
import re
from dataclasses import dataclass
from datetime import date, datetime, timedelta
from typing import Optional

from sqlalchemy import select
from sqlalchemy.orm import Session

from src.db import Bill

# Reminders whose due date passed long ago are history, not something to act on
STALE_AFTER_DAYS = 45

_I = re.IGNORECASE
_CUR = r"(?:rs\.?|inr|₹)\s*"
_NUM = r"([\d,]+(?:\.\d{1,2})?)"
_MONTHS = {m: i for i, m in enumerate(
    ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"], start=1)}

_DATE = (
    r"(\d{1,2})\s*[/\-.\s]\s*(\d{1,2}|[A-Za-z]{3,9})\s*[/\-.,\s]\s*(\d{2,4})"
)

_TOTAL_DUE_RE = re.compile(
    r"(?:total\s+(?:amt|amount)\s+due|total\s+due|amount\s+due|amt\s+due|due\s+amount|bill\s+amount|"
    r"bill\s+of|outstanding)\s*(?:is|of)?\s*[:\-]?\s*" + _CUR + _NUM,
    _I,
)
_MIN_DUE_RE = re.compile(r"min(?:imum)?\s+(?:amt|amount)?\s*due\s*(?:is|of)?\s*[:\-]?\s*" + _CUR + _NUM, _I)
_DUE_DATE_RE = re.compile(
    r"(?:payable\s+by|pay\s+by|due\s+(?:date|on|by)|due\s+date\s+is|before|by)\s*[:\-]?\s*" + _DATE, _I
)
_LAST4_RE = re.compile(r"(?:ending|ends\s+with|a\/c|acct|card)\s*(?:no\.?\s*)?(?:x+|\*+)?\s*(\d{2,4})\b", _I)
_CARD_NAME_RE = re.compile(r"\b([A-Z][A-Za-z&]{1,15}(?:\s+[A-Z][A-Za-z&]{1,15}){0,2}\s+(?:Credit\s+)?Card)\b")
_BILL_NAME_RE = re.compile(r"\byour\s+([A-Za-z][A-Za-z ]{2,28}?)\s+bill\b", _I)
_SENDER_PREFIX_RE = re.compile(r"^[A-Za-z]{2}-")


@dataclass(frozen=True)
class ParsedBill:
    biller: str
    amount_due: float
    minimum_due: Optional[float]
    due_date: str  # YYYY-MM-DD
    account_last4: Optional[str]


def _to_float(text: str) -> float:
    return float(text.replace(",", ""))


def _parse_day(day: str, month: str, year: str) -> Optional[date]:
    try:
        d = int(day)
        y = int(year)
        if y < 100:
            y += 2000
        m = int(month) if month.isdigit() else _MONTHS.get(month[:3].lower())
        if m is None:
            return None
        return date(y, m, d)
    except ValueError:
        return None


def _biller(text: str, sender: str) -> str:
    card = _CARD_NAME_RE.search(text)
    if card:
        return re.sub(r"\s+", " ", card.group(1)).strip()
    named = _BILL_NAME_RE.search(text)
    if named:
        return named.group(1).strip().title() + " bill"
    cleaned = _SENDER_PREFIX_RE.sub("", sender.strip())
    return cleaned.title() if cleaned and not cleaned.isdigit() else "Bill reminder"


def parse_due_reminder(text: str, sender: str = "", today: Optional[date] = None) -> Optional[ParsedBill]:
    """The bill described by an SMS reminder, or None when it is not clearly one."""
    body = " ".join((text or "").split())
    if not body or not re.search(r"\bdue\b|payable|statement", body, _I):
        return None

    total = _TOTAL_DUE_RE.search(body)
    when = _DUE_DATE_RE.search(body)
    if not total or not when:
        return None

    due = _parse_day(*when.groups())
    amount = _to_float(total.group(1))
    if due is None or amount <= 0:
        return None
    if due < (today or date.today()) - timedelta(days=STALE_AFTER_DAYS):
        return None

    minimum = _MIN_DUE_RE.search(body)
    last4 = _LAST4_RE.search(body)
    return ParsedBill(
        biller=_biller(body, sender)[:100],
        amount_due=amount,
        minimum_due=_to_float(minimum.group(1)) if minimum else None,
        due_date=due.isoformat(),
        account_last4=last4.group(1) if last4 else None,
    )


def bill_key(user_id: str, bill: ParsedBill) -> str:
    """Stable identity of a bill, so the same reminder (or a re-sent one) never creates a second row."""
    raw = f"{user_id}|{bill.biller.lower()}|{bill.account_last4 or ''}|{bill.due_date}"
    return "sms-bill:" + hashlib.sha256(raw.encode("utf-8")).hexdigest()[:40]


def upsert_sms_bill(session: Session, user_id: str, bill: ParsedBill) -> bool:
    """Save the bill. Returns True when it is new; an existing one just has its amounts refreshed."""
    key = bill_key(user_id, bill)
    existing = session.scalar(select(Bill).where(Bill.source_email_id == key))
    if existing:
        if existing.status == "pending":
            existing.amount_due = bill.amount_due
            existing.minimum_due = bill.minimum_due
        return False
    session.add(Bill(
        user_id=user_id,
        biller_name=bill.biller,
        amount_due=bill.amount_due,
        minimum_due=bill.minimum_due,
        due_date=bill.due_date,
        status="pending",
        account_last4=bill.account_last4,
        source_email_id=key,
    ))
    return True
