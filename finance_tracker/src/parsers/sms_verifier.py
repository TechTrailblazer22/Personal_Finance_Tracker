"""SMS and notification transaction verifier.

Orchestrates three layers to decide whether a message is a payment made with the user's money:

1. Blocked templates: shapes the user (or the LLM judge) already rejected are dropped instantly.
2. sms_rules: a deterministic, evidence-based engine that accepts only confirmed money movement
   and rejects offers, loan pitches, statements, plan-expiry notices, OTPs, etc. with a reason.
3. sms_judge: an optional LLM consulted only for messages the rules cannot place.

It also keeps the legacy promotional-text screen used by the notification pipeline.
"""

from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime, timezone
import logging
import re
from typing import Optional, Protocol, Union

from dotenv import load_dotenv

from src.parsers import sms_rules
from src.parsers.sms_judge import SmsJudge
from src.parsers.sms_rules import IST  # noqa: F401  (re-exported: delivery dates are IST)

load_dotenv()
logger = logging.getLogger("finance_tracker.parsers.sms_verifier")

# ------------------------------------------------------------------------------
# Indian Bank SMS Date Patterns & Month Lookup
# ------------------------------------------------------------------------------

MONTH_NAME_TO_NUM = {
    "jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
    "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12,
}

# ------------------------------------------------------------------------------
# Transaction vs Promotional Patterns
# ------------------------------------------------------------------------------

# Credit Limit / Card Offer / Loan Pitch Patterns (marketing, NOT transactions!)
CREDIT_LIMIT_OFFER_PATTERNS = [
    re.compile(r'\b(?:credit\s+limit|card\s+limit|pre[- ]?approved\s+limit)\s*(?:is|of|upto|up\s+to|increased|enhanced)?\b', re.IGNORECASE),
    re.compile(r'\bcard\s+(?:with|having)\s+(?:up\s+to|upto|limit)\b', re.IGNORECASE),
    re.compile(r'\b(?:tata\s+neu|flipkart\s+axis|amazon\s+pay\s+icici)\s+card.*?\b(?:available|limit|approved)\b', re.IGNORECASE),
    re.compile(r'\b(?:is|are)\s+(?:now\s+)?available\s+(?:for\s+you|to\s+you|on\s+your)?\b', re.IGNORECASE),
    re.compile(r'\b(?:pre[- ]?approved|pre[- ]?qualified)\s+(?:for|credit|card|loan)\b', re.IGNORECASE),
    re.compile(r'\b(?:eligible\s+for|qualified\s+for)\s+(?:a\s+)?(?:loan|card|credit)\b', re.IGNORECASE),
    re.compile(r'\bactivate\s+(?:your|this)\s+card\b', re.IGNORECASE),
    re.compile(r'\bcard\s+(?:is\s+)?(?:ready|dispatched|delivered|shipped|approved)\b', re.IGNORECASE),
    re.compile(r'\b(?:instant|personal|home|car|gold|business)\s+loan\s+(?:of|upto|up\s+to|available|approved|disbursed\s+in)\b', re.IGNORECASE),
    re.compile(r'\bavail\s+(?:up\s+to|upto)\s+(?:rs\.?|₹|inr)\b', re.IGNORECASE),
    re.compile(r'(?:rs\.?|₹|inr)\s*[\d,]+.*?\bis\s+(?:now\s+)?available\b', re.IGNORECASE),
    re.compile(r'\bavailable.*?(?:rs\.?|₹|inr)\s*[\d,]+', re.IGNORECASE),
    re.compile(r'\b(?:upgrade\s+your\s+card|get\s+free\s+card|lifetime\s+free\s+card)\b', re.IGNORECASE),
    re.compile(r'\b(?:statement\s+for\s+(?:your\s+)?(?:card|account)|statement\s+is\s+generated|min(?:imum)?\s+amount\s+due|payment\s+due\s+date)\b', re.IGNORECASE),
]

# Hard-kill promotional keywords (if message contains only these without verified debit/credit)
HARD_PROMO_PATTERNS = [
    re.compile(r'\b(?:scratch\s*card|scratch\s*reward|win\s*a\s*scratch)\b', re.IGNORECASE),
    re.compile(r'\b(?:refer\s*and\s*earn|referral\s*(?:code|bonus|reward))\b', re.IGNORECASE),
    re.compile(r'\b(?:spin\s*(?:and|to)\s*win|lucky\s*draw)\b', re.IGNORECASE),
    re.compile(r'\b(?:congratulations?|congrats|you(?:\'ve|\s+have)\s+won)\b', re.IGNORECASE),
    re.compile(r'\b(?:get\s+pre[- ]?approved|pre[- ]?approved\s+(?:loan|limit|card))\b', re.IGNORECASE),
    re.compile(r'\b(?:apply\s+for\s+(?:instant|personal)?\s*loan)\b', re.IGNORECASE),
    re.compile(r'\b(?:tap\s+to\s+claim|click\s+here\s+to\s+claim|claim\s+now)\b', re.IGNORECASE),
    re.compile(r'\b(?:use\s+code\s+[A-Za-z0-9]+\s+to\s+get)\b', re.IGNORECASE),
    re.compile(r'\b(?:flat\s+\d+%\s+off|save\s+up\s+to\s+\d+%)\b', re.IGNORECASE),
]

# Payment Request patterns (money NOT yet paid)
PAYMENT_REQUEST_PATTERNS = [
    re.compile(r'\b(?:has\s+requested|requested\s+money|requesting\s+payment|request\s+of\s+rs)\b', re.IGNORECASE),
    re.compile(r'\b(?:approve\s+(?:the\s+)?payment\s+request|decline\s+request)\b', re.IGNORECASE),
    re.compile(r'\b(?:collect\s+request\s+initiated)\b', re.IGNORECASE),
]

# Bill reminder patterns (bill due in future, not paid yet)
BILL_DUE_REMINDER_PATTERNS = [
    re.compile(r'\b(?:bill\s+(?:is\s+)?due\s+on|due\s+date\s+is|pay\s+before\s+due\s+date)\b', re.IGNORECASE),
    re.compile(r'\b(?:reminder\s*:\s*your\s+bill|avoid\s+late\s+fee)\b', re.IGNORECASE),
]

class VerdictStore(Protocol):
    """Where blocked SMS templates are remembered (see db.SqlVerdictStore)."""

    def blocked_by(self, template_hash: str) -> Optional[str]: ...

    def block(self, template_hash: str, source: str, reason: Optional[str] = None) -> None: ...


@dataclass
class SmsClassification:
    """Detailed classification output of an SMS message."""
    accepted: bool
    txn_type: Optional[str] = None  # "debit" | "credit" | "investment" | None
    amount: Optional[float] = None
    merchant: Optional[str] = None
    account_last4: Optional[str] = None
    upi_ref: Optional[str] = None
    date: Optional[str] = None  # ISO format YYYY-MM-DD
    confidence: str = "medium"  # "high" | "medium" | "low"
    rejection_reason: Optional[str] = None
    used_llm: bool = False
    raw_snippet: Optional[str] = None
    kind: Optional[str] = None  # movement | mandate | recharge | ipo | sip | cashback | receipt
    template_hash: Optional[str] = None
    time: Optional[str] = None  # HH:MM:SS (IST) the message was delivered


class SmsVerifier:
    """Two-layer smart classifier for SMS and push notifications."""

    def __init__(self, judge: Optional[SmsJudge] = None) -> None:
        self.judge = judge or SmsJudge()

    @staticmethod
    def extract_date_from_body(
        text: str, fallback_ts: Optional[Union[int, float, str]] = None
    ) -> str:
        """Extract transaction date from SMS body, falling back to delivery timestamp.

        Tries 8 Indian bank SMS date patterns. Validates sanity (day, month, year 2015-now+1).
        Returns ISO date string 'YYYY-MM-DD'.
        """
        now = datetime.now(timezone.utc)
        current_year = now.year

        # 1. Day - MonthName - Year (e.g. "on 14-Oct-26", "14-Oct-2026", "14 Oct 2026", "14/Oct/26")
        m1 = re.search(r'\b(?:on\s+)?(\d{1,2})[-/\s]([A-Za-z]{3,9})[-/\s](\d{2,4})\b', text, re.IGNORECASE)
        if m1:
            try:
                day = int(m1.group(1))
                mon_str = m1.group(2).lower()[:3]
                year = int(m1.group(3))
                if year < 100:
                    year += 2000
                mon = MONTH_NAME_TO_NUM.get(mon_str)
                if mon and 1 <= day <= 31 and 2015 <= year <= current_year + 1:
                    return f"{year:04d}-{mon:02d}-{day:02d}"
            except Exception:
                pass

        # 2. No delimiter DayMonthYear (e.g. "14OCT26", "14OCT2026", "on 14OCT26")
        m2 = re.search(r'\b(?:on\s+)?(\d{1,2})([A-Za-z]{3})(\d{2,4})\b', text, re.IGNORECASE)
        if m2:
            try:
                day = int(m2.group(1))
                mon_str = m2.group(2).lower()[:3]
                year = int(m2.group(3))
                if year < 100:
                    year += 2000
                mon = MONTH_NAME_TO_NUM.get(mon_str)
                if mon and 1 <= day <= 31 and 2015 <= year <= current_year + 1:
                    return f"{year:04d}-{mon:02d}-{day:02d}"
            except Exception:
                pass

        # 3. MonthName Day, Year (e.g. "Oct 14, 2026", "October 14, 2026")
        m3 = re.search(r'\b(?:on\s+)?([A-Za-z]{3,9})\s+(\d{1,2})(?:st|nd|rd|th)?,?\s*(\d{2,4})\b', text, re.IGNORECASE)
        if m3:
            try:
                mon_str = m3.group(1).lower()[:3]
                day = int(m3.group(2))
                year = int(m3.group(3))
                if year < 100:
                    year += 2000
                mon = MONTH_NAME_TO_NUM.get(mon_str)
                if mon and 1 <= day <= 31 and 2015 <= year <= current_year + 1:
                    return f"{year:04d}-{mon:02d}-{day:02d}"
            except Exception:
                pass

        # 4. Explicit 'on DD/MM/YY' or 'on DD-MM-YYYY'
        m4 = re.search(r'\bon\s+(\d{1,2})[/\-\.](\d{1,2})[/\-\.](\d{2,4})\b', text, re.IGNORECASE)
        if m4:
            try:
                day = int(m4.group(1))
                mon = int(m4.group(2))
                year = int(m4.group(3))
                if year < 100:
                    year += 2000
                if 1 <= mon <= 12 and 1 <= day <= 31 and 2015 <= year <= current_year + 1:
                    return f"{year:04d}-{mon:02d}-{day:02d}"
            except Exception:
                pass

        # 5. ISO format YYYY-MM-DD
        m5 = re.search(r'\b(20\d{2})[/\-](\d{1,2})[/\-](\d{1,2})\b', text)
        if m5:
            try:
                year = int(m5.group(1))
                mon = int(m5.group(2))
                day = int(m5.group(3))
                if 1 <= mon <= 12 and 1 <= day <= 31 and 2015 <= year <= current_year + 1:
                    return f"{year:04d}-{mon:02d}-{day:02d}"
            except Exception:
                pass

        # 6. Standalone DD/MM/YYYY or DD-MM-YYYY (4-digit year)
        m6 = re.search(r'\b(\d{1,2})[/\-\.](\d{1,2})[/\-\.](20\d{2})\b', text)
        if m6:
            try:
                day = int(m6.group(1))
                mon = int(m6.group(2))
                year = int(m6.group(3))
                if 1 <= mon <= 12 and 1 <= day <= 31 and 2015 <= year <= current_year + 1:
                    return f"{year:04d}-{mon:02d}-{day:02d}"
            except Exception:
                pass

        # 7. Standalone DD-MM-YY or DD/MM/YY (2-digit year)
        m7 = re.search(r'\b(\d{1,2})[/\-\.](\d{1,2})[/\-\.](\d{2})\b', text)
        if m7:
            try:
                day = int(m7.group(1))
                mon = int(m7.group(2))
                year = int(m7.group(3)) + 2000
                if 1 <= mon <= 12 and 1 <= day <= 31 and 2015 <= year <= current_year + 1:
                    return f"{year:04d}-{mon:02d}-{day:02d}"
            except Exception:
                pass

        # Fallback to delivery timestamp
        if fallback_ts is not None:
            try:
                raw_ts = float(fallback_ts)
                if raw_ts > 1e11:  # milliseconds
                    raw_ts /= 1000.0
                if 0 < raw_ts < 4e9:
                    dt = datetime.fromtimestamp(raw_ts, tz=IST)
                    return dt.strftime("%Y-%m-%d")
            except Exception:
                pass

        return now.strftime("%Y-%m-%d")

    @staticmethod
    def _has_clear_movement(t_lower: str) -> bool:
        """True when the text states real money movement on an account or card.

        Used to stop marketing patterns (e.g. 'available ... Rs') from rejecting genuine
        bank alerts that merely quote an available balance. Abbreviations like 'Acct' count.
        """
        account = r'(?:a\/c|acct|account|card)'
        return bool(
            re.search(rf'\b(?:debited|paid|transferred)\b.*?\b{account}\b', t_lower)
            or re.search(rf'\b{account}\b.*?\b(?:debited|credited)\b', t_lower)
        )

    def is_promotional_or_ad(self, text: str) -> tuple[bool, str]:
        """Check if message is a promotional ad, cashback offer, scratch card, or loan pitch."""
        t_lower = text.lower()

        # 1. Payment Requests (not completed payments!)
        for pat in PAYMENT_REQUEST_PATTERNS:
            if pat.search(t_lower):
                return True, "payment_request"

        # 2. Bill due reminder (not paid yet)
        # Exception: if it explicitly says "auto-debited" or "successfully paid", it's a real payment
        if not any(w in t_lower for w in ("auto-debited", "auto debited", "successfully paid", "has been debited")):
            for pat in BILL_DUE_REMINDER_PATTERNS:
                if pat.search(t_lower):
                    return True, "bill_due_reminder"

        # 3. Credit limit / card availability / loan pitch patterns (Tata Neu Card, credit limit increase, etc.)
        for pat in CREDIT_LIMIT_OFFER_PATTERNS:
            if pat.search(t_lower):
                # Verify if this message ALSO has a real debit sentence
                has_clear_debit = self._has_clear_movement(t_lower)
                if not has_clear_debit:
                    return True, "credit_limit_or_card_offer"

        # 4. Hard promotional patterns (scratch cards, referral, loan ads)
        for pat in HARD_PROMO_PATTERNS:
            if pat.search(t_lower):
                # Verify if this message ALSO has a real debit sentence
                has_clear_debit = self._has_clear_movement(t_lower)
                if not has_clear_debit:
                    return True, f"promo_pattern_{pat.pattern[:20]}"

        # 5. Pure cashback messages without bank debit/credit. Cashback that was actually credited is
        # a real credit, so only offers ("get cashback", "earn up to") are treated as ads.
        if "cashback" in t_lower and not sms_rules.cashback_credited(text):
            has_bank_debit = bool(re.search(r'\b(debited|a\/c|acct|avl bal)\b', t_lower))
            if not has_bank_debit:
                return True, "cashback_ad"

        # 6. Evidence-based check shared with SMS import: offer / loan / statement / expiry wording
        # with no confirmed money movement
        if not sms_rules.has_confirmed_event(text):
            reason = sms_rules.negative_reason(sms_rules.mask_urls_and_phones(sms_rules.normalize(text)))
            if reason in ("loan_or_card_offer", "market_tips", "plan_expiry_notice", "statement_or_due_reminder"):
                return True, reason

        return False, ""

    # --------------------------------------------------------------------------
    # Orchestrator: Classify Single SMS
    # --------------------------------------------------------------------------

    def classify_sms(
        self,
        text: str,
        sender: str = "",
        use_llm: bool = True,
        received_at: Optional[Union[int, float, str]] = None,
        verdicts: Optional[VerdictStore] = None,
    ) -> SmsClassification:
        """Decide whether an SMS is a real transaction and extract its fields.

        Order: user/LLM-blocked templates, then the deterministic rule engine, then (only for
        messages the rules call ambiguous) the optional LLM judge. Anything unproven is rejected.

        received_at is the device delivery time (epoch ms/s). It dates messages whose body carries
        no explicit date, and supplies the time of day shown next to each transaction.
        """
        raw = (text or "").strip()
        if not raw:
            return SmsClassification(accepted=False, rejection_reason="empty_message")

        th = sms_rules.template_hash(raw)
        snippet = raw[:60]

        def rejected(reason: str, used_llm: bool = False) -> SmsClassification:
            logger.info("Rejected SMS [%s]: %s", reason, snippet)
            return SmsClassification(
                accepted=False, rejection_reason=reason, used_llm=used_llm, raw_snippet=snippet, template_hash=th
            )

        if verdicts is not None:
            blocked = verdicts.blocked_by(th)
            if blocked:
                return rejected(f"blocked_by_{blocked}")

        res = sms_rules.analyze(raw, sender)

        used_llm = False
        if res.verdict == "ambiguous":
            res, used_llm = self._resolve_ambiguous(raw, sender, th, use_llm, verdicts)

        if res.verdict != "accept":
            return rejected(res.reason, used_llm)

        return SmsClassification(
            accepted=True,
            txn_type=res.txn_type,
            amount=res.amount,
            merchant=res.merchant,
            account_last4=res.account_last4 or "----",
            upi_ref=res.upi_ref,
            date=self.extract_date_from_body(raw, fallback_ts=received_at),
            confidence=res.confidence,
            used_llm=used_llm,
            raw_snippet=snippet,
            kind=res.kind,
            template_hash=th,
            time=sms_rules.delivery_time_ist(received_at),
        )

    def _resolve_ambiguous(
        self,
        raw: str,
        sender: str,
        th: str,
        use_llm: bool,
        verdicts: Optional[VerdictStore],
    ) -> tuple[sms_rules.RuleResult, bool]:
        """Ask the judge about a message the rules cannot place. Without a judge: reject."""
        if not use_llm:
            return sms_rules.RuleResult("reject", "ambiguous_unverified"), False

        judged = self.judge.judge(raw, sender)
        if judged is None:
            return sms_rules.RuleResult("reject", "ambiguous_unverified"), False

        if judged.verdict == "not_transaction":
            # Ads repeat verbatim, so remember this shape and never ask again
            if verdicts is not None:
                verdicts.block(th, "llm", judged.reason)
            return sms_rules.RuleResult("reject", f"llm_rejected: {judged.reason}"[:80]), True

        return sms_rules.RuleResult(
            verdict="accept",
            reason="llm_confirmed",
            txn_type=judged.verdict,
            amount=judged.amount,
            merchant=judged.merchant or sms_rules.extract_counterparty(raw, "credit" if judged.verdict == "credit" else "debit") or "Bank Transaction",
            account_last4=sms_rules.extract_account_last4(raw),
            upi_ref=sms_rules.extract_ref(raw),
            kind="llm",
            confidence="medium",
        ), True
