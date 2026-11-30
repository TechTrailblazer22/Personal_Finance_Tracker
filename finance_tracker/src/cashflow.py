"""What counts as income, spending and investing.

Raw transaction rows mix several things that must not be added together:

* real spending and income (cash flow);
* **own-account transfers** (money moved between the user's own accounts or wallets): not spending
  and not income;
* **credit-card bill payments**: the card purchases they settle are already recorded as spending,
  so counting the payment as well would count the same money twice. A user may choose the opposite
  (count cards when the bill is paid): then the card purchases are left out and the payment counts;
* **investments** (SIPs, IPO applications): money moved into assets, tracked separately;
* **bill statements** (type "bill", parsed from emails): a liability notice, not money leaving.

The rules here are deliberately conservative and transparent: anything excluded is reported back to
the user as "excluded", never silently dropped.
"""

from __future__ import annotations

import re
from typing import Iterable, Optional

TRANSFER_CATEGORY = "Transfers"

# Merchant text that means "paying a credit-card bill" (CRED is the app people use to do it)
_CARD_PAYMENT_RE = re.compile(
    r"\b(?:credit\s*card|cc\s*(?:bill|payment|dues)|card\s*(?:bill|payment|dues|outstanding)|cred(?:\s*club)?)\b",
    re.IGNORECASE,
)
# Topping up a wallet moves your own money from the bank to the wallet
_WALLET_TOPUP_RE = re.compile(
    r"\b(?:add(?:ed)?\s*(?:money\s*)?to\s*(?:\w+\s*)?wallet|wallet\s*(?:top[\s-]?up|load|recharge))\b",
    re.IGNORECASE,
)
_SELF_RE = re.compile(r"^(?:self|own\s*account|my\s*account)\b", re.IGNORECASE)

_SIP_RE = re.compile(
    r"\bsip\b|mutual\s*fund|\bfund\b|\bamc\b|\bscheme\b|\bfolio\b|\bnippon\b|\bmirae\b|\bparag\s*parikh\b|"
    r"\bppfas\b|\bkuvera\b|\bet\s*money\b|\bcoin\b|\bmf\b",
    re.IGNORECASE,
)

INVESTMENT_LABELS = {"sip": "SIPs & mutual funds", "ipo": "IPOs", "other": "Other investments"}


def normalize_name(name: Optional[str]) -> str:
    """'  ADITYA   Bansal ' -> 'aditya bansal'."""
    return " ".join(re.sub(r"[^a-z0-9 ]", " ", (name or "").lower()).split())


def own_names(*names: Optional[str]) -> set[str]:
    """Names that identify the user themself. Single words are ignored: 'Rahul' could be a friend."""
    result = {normalize_name(n) for n in names if n}
    return {n for n in result if len(n.split()) >= 2}


def user_own_names(session, user: dict) -> set[str]:
    """The names that identify this user themself (from the sign-in token and their saved profile)."""
    from sqlalchemy import select

    from src.db import User

    db_user = session.scalar(select(User).where(User.auth0_id == user.get("sub", "")))
    return own_names(user.get("name"), db_user.name if db_user else None)


def user_counts_cards_at_payment(session, user: dict) -> bool:
    """Whether this user counts credit-card spending when the bill is paid rather than when the card is used."""
    from sqlalchemy import select

    from src.db import User

    db_user = session.scalar(select(User).where(User.auth0_id == user.get("sub", "")))
    return bool(db_user and db_user.count_cards_at_payment)


def flow_kind(
    merchant: Optional[str],
    category: Optional[str],
    user_names: Iterable[str] = (),
    is_card: bool = False,
    cards_at_payment: bool = False,
) -> Optional[str]:
    """'transfer', 'card_payment', 'card_purchase', or None when the row is real spending / income.

    By default a card purchase counts when it happens and the bill payment is left out (it would count the same
    money twice). With [cards_at_payment] it is the other way round: card purchases are left out, and the bill
    payment, being an ordinary bank debit, counts in the month it is paid.
    """
    if (category or "").strip().lower() == TRANSFER_CATEGORY.lower():
        return "transfer"

    if cards_at_payment and is_card:
        return "card_purchase"

    text = (merchant or "").strip()
    if not text:
        return None
    if normalize_name(text) in set(user_names) or _SELF_RE.match(text):
        return "transfer"
    if _WALLET_TOPUP_RE.search(text):
        return "transfer"
    if _CARD_PAYMENT_RE.search(text) and not cards_at_payment:
        return "card_payment"
    return None


def investment_kind(merchant: Optional[str]) -> str:
    """'ipo', 'sip' (SIPs and mutual funds) or 'other', from the merchant text the parsers produce."""
    text = (merchant or "").strip()
    if re.match(r"^ipo\b", text, re.IGNORECASE):
        return "ipo"
    if _SIP_RE.search(text):
        return "sip"
    return "other"
