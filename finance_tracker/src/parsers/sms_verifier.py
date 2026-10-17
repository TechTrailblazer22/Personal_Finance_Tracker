"""Smart SMS and Notification Transaction Verifier.

Distinguishes genuine personal bank/UPI debit & credit transactions from:
- Promotional messages, cashback offers, scratch cards, and reward ads
- Payment requests (money not yet sent)
- Loan / credit card marketing
- Disambiguates Indian mobile numbers (10 digits starting with 6-9) from payment amounts,
  account numbers, and UPI reference IDs.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from datetime import datetime, timezone
import json
import logging
import os
import re
from typing import Any, Optional, Union
import requests

from dotenv import load_dotenv

load_dotenv()
logger = logging.getLogger("finance_tracker.parsers.sms_verifier")

# ------------------------------------------------------------------------------
# Indian Phone Number & Helpline Patterns
# ------------------------------------------------------------------------------

# Indian mobile numbers: 10 digits starting with 6, 7, 8, 9, optionally prefixed by +91, 91, or 0
PHONE_NUMBER_RE = re.compile(
    r'(?:\+?91[\-\s]?)?(?:\b[6-9]\d{4}[\-\s]?\d{5}\b|\b[6-9]\d{9}\b)',
    re.IGNORECASE,
)

# Toll-free and customer care helplines (1800-xxx-xxxx, 1860-xxx-xxxx, 1901)
HELPLINE_RE = re.compile(
    r'\b18[06]0[\-\s]?\d{3}[\-\s]?\d{3,4}\b',
    re.IGNORECASE,
)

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

# Strong debit/credit movement keywords
POSITIVE_VERB_RE = re.compile(
    r'\b('
    r'debited(?:\s+(?:with|by|for|from|to))?|debit\s+(?:of|alert)|debit(?!\s+card)|'
    r'credited(?:\s+(?:with|by|for|to|into))?|credit\s+(?:of|alert)|'
    r'paid(?:\s+(?:for|to|at|via|with))?|payment(?:\s+(?:of|for|to|at|successful|received))?|'
    r'received(?:\s+(?:from|via|in|into))?|'
    r'sent(?:\s+(?:to|for|via))?|transferred(?:\s+(?:to|from|via))?|transfer(?:\s+(?:of|to|from))?|'
    r'spent(?:\s+(?:on|at|for))?|spend(?:\s+of)?|purchase(?:d)?(?:\s+(?:of|at|on))?|order(?:\s+(?:of|for|placed))?|'
    r'used(?:\s+(?:your\s+card|for|at))?|using(?:\s+(?:your\s+card|your|card))?|card\s+(?:was\s+)?used|'
    r'deducted(?:\s+(?:for|from))?|deduction|withdrawn(?:\s+(?:from|at))?|withdrawal|recharged?|'
    r'deposited(?:\s+(?:into|to))?|deposit|refund(?:ed)?(?:\s+(?:of|for|processed|credited))?|cashback(?:\s+(?:of|credited))?|'
    r'charged|charge\s+of|auto[- ]?debit(?:ed)?|auto[- ]?pay(?:ment)?|'
    r'transaction(?:\s+(?:of|done|made|at|on))?|txn(?:\s+(?:of|done|id))?|'
    r'was\s+successful|successfully\s+(?:paid|transferred|debited|credited|processed)'
    r')\b',
    re.IGNORECASE,
)

# Banking account reference signals
ACCOUNT_SIGNAL_RE = re.compile(
    r'\b(?:a\/c|acct|ac|account|card)\s*(?:no\.?\s*)?(?:ending\s*(?:with\s*)?)?'
    r'(?:[xX\*]+)?(\d{3,6})\b',
    re.IGNORECASE,
)

# Available balance patterns
AVL_BAL_RE = re.compile(
    r'\b(?:avl\s*bal|avail\s*bal|available\s*balance|bal\s*(?:is|:)?)\s*(?:rs\.?|inr|₹)?\s*[\d,]+',
    re.IGNORECASE,
)

# UPI / Reference numbers (accepts 6-22 chars reference IDs)
UPI_REF_RE = re.compile(
    r'\b(?:upi(?:\s*ref)?|rrn|ref(?:\s*no\.?)?|txn(?:\s*id)?|imps(?:\s*ref)?|utr)\s*[\:\#\-\s]*([A-Za-z0-9]{6,22})\b',
    re.IGNORECASE,
)

# Credit Limit / Card Offer / Loan Pitch Patterns (marketing offers, NOT transactions!)
CREDIT_LIMIT_OFFER_PATTERNS = [
    re.compile(r'\bcard\s+(?:with|having)\s+(?:up\s+to|upto)\s+(?:rs\.?|₹|inr)?\s*[\d,]+.*?\bis\s+(?:now\s+)?available\b', re.IGNORECASE),
    re.compile(r'\b(?:tata\s+neu|flipkart\s+axis|amazon\s+pay\s+icici)\s+card.*?\b(?:is\s+)?available\b', re.IGNORECASE),
    re.compile(r'\b(?:pre[- ]?approved|pre[- ]?qualified)\s+(?:for|credit|card|loan)\b', re.IGNORECASE),
    re.compile(r'\b(?:eligible\s+for|qualified\s+for)\s+(?:a\s+)?(?:loan|card|credit)\b', re.IGNORECASE),
    re.compile(r'\bactivate\s+(?:your|this)\s+card\b', re.IGNORECASE),
    re.compile(r'\bcard\s+(?:is\s+)?(?:ready|dispatched|delivered|shipped|approved)\b', re.IGNORECASE),
    re.compile(r'\b(?:instant|personal|home|car|gold|business)\s+loan\s+(?:of|upto|up\s+to|available|approved|disbursed\s+in)\b', re.IGNORECASE),
    re.compile(r'\bavail\s+(?:up\s+to|upto)\s+(?:rs\.?|₹|inr)\b', re.IGNORECASE),
    re.compile(r'\b(?:upgrade\s+your\s+card|get\s+free\s+card|lifetime\s+free\s+card)\b', re.IGNORECASE),
    re.compile(r'\bcredit\s+limit\s+(?:has\s+been\s+)?(?:increased|enhanced)\s+to\b', re.IGNORECASE),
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

# Trusted Indian bank and financial sender shortcodes
TRUSTED_BANK_SENDERS = {
    "HDFCBK", "HDFCB", "SBIBNK", "SBINB", "SBICRD", "ICICIB", "ICICIT", "AXISBK",
    "KOTAKB", "KOTAK", "PAYTMB", "PAYTM", "YESBNK", "SCBNK", "BOIIND", "IDFCFB",
    "INDUSB", "CANBNK", "PNBSMS", "UNIONB", "BARODB", "RBLBNK", "FBLBNK", "AUBANK",
    "GPAY", "PHONEPE", "CRED", "AMAZONP", "BHIM", "SLICE", "ONECARD", "JUPITER"
}


@dataclass
class SmsClassification:
    """Detailed classification output of an SMS message."""
    accepted: bool
    txn_type: Optional[str] = None  # "debit" | "credit" | None
    amount: Optional[float] = None
    merchant: Optional[str] = None
    account_last4: Optional[str] = None
    upi_ref: Optional[str] = None
    date: Optional[str] = None  # ISO format YYYY-MM-DD
    confidence: str = "medium"  # "high" | "medium" | "low"
    rejection_reason: Optional[str] = None
    used_llm: bool = False
    raw_snippet: Optional[str] = None


class SmsVerifier:
    """Two-layer smart classifier for SMS and push notifications."""

    def __init__(
        self,
        ollama_url: Optional[str] = None,
        ollama_model: Optional[str] = None,
        gemini_api_key: Optional[str] = None,
    ) -> None:
        self.ollama_url = (ollama_url or os.getenv("OLLAMA_BASE_URL", "http://localhost:11434")).rstrip("/")
        self.ollama_model = ollama_model or os.getenv("OLLAMA_MODEL", "llama3.1")
        self.gemini_api_key = gemini_api_key or os.getenv("GEMINI_API_KEY", "")

    # --------------------------------------------------------------------------
    # Layer 1: Heuristics & Number Disambiguation
    # --------------------------------------------------------------------------

    @staticmethod
    def is_trusted_sender(sender: str) -> bool:
        """Check if sender ID matches a known Indian bank or payment provider."""
        s = re.sub(r'[^A-Za-z]', '', sender or "").upper()
        return any(bank in s for bank in TRUSTED_BANK_SENDERS)

    @staticmethod
    def mask_phone_and_helpline(text: str) -> tuple[str, list[str]]:
        """Find and mask all 10-digit Indian phone numbers and helplines.

        Ensures that 10-digit numbers like 9876543210 are NEVER confused with
        payment amounts or account numbers.
        """
        extracted_phones: list[str] = []

        def _phone_sub(m: re.Match) -> str:
            val = m.group(0).strip()
            # Clean non-digits
            digits = re.sub(r'\D', '', val)
            if len(digits) >= 10:
                extracted_phones.append(digits[-10:])
            return " [PHONE_NUMBER] "

        # Mask toll-free numbers first
        masked = HELPLINE_RE.sub(" [HELPLINE] ", text)
        # Mask 10-digit mobile numbers
        masked = PHONE_NUMBER_RE.sub(_phone_sub, masked)
        return masked, extracted_phones

    @staticmethod
    def extract_upi_ref(text: str) -> Optional[str]:
        """Extract 8 to 22 digit UPI reference / RRN / Txn ID."""
        m = UPI_REF_RE.search(text)
        if m:
            return m.group(1).strip()
        # Fallback: check for standalone 12-digit numeric RRN
        m12 = re.search(r'\b(20\d{10}|30\d{10}|40\d{10}|50\d{10}|60\d{10})\b', text)
        if m12:
            return m12.group(1)
        return None

    @staticmethod
    def extract_account_last4(text: str) -> Optional[str]:
        """Extract 3-6 digit bank account or card ending number."""
        m = ACCOUNT_SIGNAL_RE.search(text)
        if m:
            digits = m.group(1)
            return digits[-4:] if len(digits) >= 4 else digits
        return None

    @staticmethod
    def extract_amount_and_type(text: str) -> tuple[Optional[float], Optional[str]]:
        """Safely extract transaction amount and type (debit/credit).

        Crucial logic:
        1. Mask mobile numbers first so numbers like '9876543210' are never picked as amount.
        2. Specifically locate currency symbol ₹ / Rs / INR before or after number.
        3. Exclude 'Avl Bal' and balance amounts from being picked as the transaction amount.
        4. Exclude amounts explicitly tied to 'cashback', 'scratch card', 'voucher', 'discount'.
        """
        # Step 1: Mask phones and helplines
        masked_text, _ = SmsVerifier.mask_phone_and_helpline(text)

        # Step 2: Determine transaction direction (debit vs credit)
        lower_t = masked_text.lower()
        txn_type = "debit"
        if any(w in lower_t for w in ("credited", "credit of", "credit alert", "received", "deposited", "refund", "cashback")):
            txn_type = "credit"
        elif any(w in lower_t for w in ("debited", "paid", "payment", "sent", "spent", "purchase", "deducted", "withdrawn", "used your", "transferred to", "transfer to")):
            txn_type = "debit"

        # Step 3: Remove 'Avl Bal / Available Balance' phrases temporarily to avoid picking balance
        text_without_bal = AVL_BAL_RE.sub(" [BALANCE_OMITTED] ", masked_text)

        # Step 4: Strict regex for transaction amount
        # Matches patterns like:
        # - debited with Rs. 450.00 / payment of Rs 150 / transfer of INR 2000
        # - Rs 1,299 debited / ₹1,200 paid / 1000 received
        # - paid ₹500 / spent INR 3200 / used for INR 850
        patterns = [
            # Action + currency + amount: e.g. "debited by Rs 450.00", "paid ₹ 120", "payment of Rs 150", "transfer of INR 2000"
            r'(?:debited|credited|paid|payment|spent|transferred|transfer|withdrawn|sent|received|refund|purchase|order|txn|transaction)\s+(?:for\s+|with\s+|by\s+|of\s+)?(?:rs\.?|inr|₹)\s*([\d,]+(?:\.\d{1,2})?)',
            # Currency + amount + action: e.g. "Rs. 450.00 debited", "₹1,200 paid", "INR 2,000 transferred"
            r'(?:rs\.?|inr|₹)\s*([\d,]+(?:\.\d{1,2})?)\s*(?:has\s+been\s+)?(?:debited|credited|paid|spent|transferred|withdrawn|sent|deducted|received|refunded)',
            # Direct action + number (e.g. SBI UPI: "debited by 150.0", "credited by 500.00")
            r'(?:debited\s+by|debited\s+with|debited\s+for|credited\s+by|credited\s+with)\s+([\d,]+(?:\.\d{1,2})?)',
            # Card spend pattern (e.g. "used for INR 850.00", "SBI Card ending 4455 for Rs. 3,200.00", "spent ... for INR 1250")
            r'(?:card.*?for|used.*?for|spent.*?for)\s+(?:rs\.?|inr|₹)?\s*([\d,]+(?:\.\d{1,2})?)',
            # General currency prefix: "Rs. 450", "₹450.50", "INR 1,200"
            r'(?:₹|rs\.?|inr)\s*([\d,]+(?:\.\d{1,2})?)',
            # Amount with suffix: "450.00 INR" or "450/-"
            r'([\d,]+(?:\.\d{1,2})?)\s*(?:\/\-|inr)',
        ]

        for pat in patterns:
            for match in re.finditer(pat, text_without_bal, re.IGNORECASE):
                raw_amt = match.group(1).replace(",", "").strip()
                try:
                    val = float(raw_amt)
                    # Discard zero, negative, or unrealistic amounts (> 1 crore in daily retail SMS)
                    if 0 < val <= 10_000_000:
                        # Make sure this specific amount isn't immediately followed by or preceded by "cashback/scratch/discount"
                        start_pos = max(0, match.start() - 35)
                        end_pos = min(len(text_without_bal), match.end() + 35)
                        surrounding = text_without_bal[start_pos:end_pos].lower()

                        if any(bad in surrounding for bad in ("cashback up to", "earn up to", "scratch card of", "voucher worth", "discount of", "save up to")):
                            logger.debug("Skipping promo-tied amount: %f in '%s'", val, surrounding)
                            continue

                        return val, txn_type
                except (ValueError, TypeError):
                    continue

        return None, None

    @staticmethod
    def extract_merchant(text: str, sender: str = "") -> str:
        """Extract merchant, payee, or institution name from SMS."""
        # Try finding: to VPA / to Merchant / at Store / for Swiggy
        merc_patterns = [
            r'(?:to|at|info|towards|for)\s+([A-Za-z0-9 &\'\-\.\@]+?)(?:\s*\.?\s*(?:on|for|ref|rrn|upi|avl|bal|a\/c|ac|using|$|\n))',
            r'(?:transfer to|vpa)\s+([A-Za-z0-9\.\-\@]+)',
        ]
        for pat in merc_patterns:
            m = re.search(pat, text, re.IGNORECASE)
            if m:
                cand = m.group(1).strip()
                # Clean up punctuation and stop words
                cand = re.sub(r'^(the|a|an)\s+', '', cand, flags=re.IGNORECASE)
                if len(cand) >= 2 and not cand.lower().startswith("phone_number"):
                    # Don't return long phrases as merchant
                    clean_merchant = cand[:45].strip().title()
                    return clean_merchant

        # Fallback to sender
        clean_sender = re.sub(r'[^A-Za-z0-9]', '', sender or "").upper()
        for bank in ("HDFC", "SBI", "ICICI", "AXIS", "KOTAK", "PAYTM", "GPAY", "PHONEPE", "CRED"):
            if bank in clean_sender:
                return f"{bank} Bank"

        return sender[:30] if sender else "Bank Transaction"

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
                    dt = datetime.fromtimestamp(raw_ts, tz=timezone.utc)
                    return dt.strftime("%Y-%m-%d")
            except Exception:
                pass

        return None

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

        # Check if message has a genuine money movement action verb
        has_real_action = bool(
            re.search(
                r'\b(?:debited|credited|paid|payment|sent|received|spent|spend|withdrawn|withdrawal|recharged|deposited|deducted|charged|auto[- ]?debit|auto[- ]?pay|purchase|purchased|used|using|refund|cashback|transaction|txn)\b',
                t_lower
            )
        )

        # 3. Credit limit / card availability / loan pitch patterns (Tata Neu Card, loan ads, etc.)
        for pat in CREDIT_LIMIT_OFFER_PATTERNS:
            if pat.search(t_lower):
                # If this message has a confirmed debit/credit/spend action, keep it!
                if not has_real_action:
                    return True, "credit_limit_or_card_offer"

        # 4. Hard promotional patterns (scratch cards, referral, loan ads)
        for pat in HARD_PROMO_PATTERNS:
            if pat.search(t_lower):
                if not has_real_action:
                    return True, f"promo_pattern_{pat.pattern[:20]}"

        # 5. Pure cashback messages without bank debit/credit
        if "cashback" in t_lower:
            has_bank_debit = bool(re.search(r'\b(debited|a\/c|acct|avl bal)\b', t_lower))
            if not has_bank_debit and not has_real_action:
                return True, "cashback_ad"

        return False, ""

    def has_positive_transaction_signal(self, text: str) -> bool:
        """Verify presence of at least one genuine banking/financial marker."""
        t_lower = text.lower()

        has_verb = bool(POSITIVE_VERB_RE.search(t_lower))
        has_acct = bool(ACCOUNT_SIGNAL_RE.search(t_lower))
        has_bal = bool(AVL_BAL_RE.search(t_lower)) or bool(re.search(r'\b(?:bal|balance|avl\s*lmt|limit)\b', t_lower))
        has_upi = bool(UPI_REF_RE.search(t_lower))
        has_provider = bool(re.search(r'\b(paytm|phonepe|gpay|google\s*pay|upi|bhim|cred|amazon\s*pay|card|bank|wallet|imps|neft|rtgs|sbi|hdfc|icici|axis|kotak|pnb|bob|boi|canara|union|idfc|rbl|indusind|federal|airtel|jio|vi|vodafone|bsnl|tatasky|bill)\b', t_lower))

        # Real banking SMS MUST have an action verb AND (account OR balance OR upi ref OR provider)
        return (has_verb and (has_acct or has_bal or has_upi or has_provider)) or (has_acct and has_bal and has_verb)

    # --------------------------------------------------------------------------
    # Layer 2: LLM Verification for Ambiguous Messages
    # --------------------------------------------------------------------------

    def verify_with_llm(self, text: str, sender: str = "") -> Optional[dict[str, Any]]:
        """Call LLM (Gemini REST API or Ollama) to classify ambiguous messages.

        Returns JSON dict or None if LLM is unavailable.
        """
        prompt = (
            "You are a strict Indian banking SMS classifier.\n"
            "Analyze this SMS and determine if it represents a REAL financial debit/credit transaction "
            "that actually occurred from/to the user's account.\n\n"
            "STRICT RULES:\n"
            "1. REAL TRANSACTION: Bank account/wallet was debited, credited, or transferred. User spent or received money.\n"
            "2. NOT A TRANSACTION (DISCARD):\n"
            "   - Credit card offers, card availability alerts (e.g. 'Tata Neu Card with up to Rs 4,00,000 is available')\n"
            "   - Credit limit notices or increases (e.g. 'your credit limit is Rs 2,00,000')\n"
            "   - Pre-approved loan offers or credit card marketing\n"
            "   - Card delivery, activation, or dispatch notices\n"
            "   - Unpaid bill/statement reminders (e.g. 'statement generated', 'minimum amount due')\n"
            "   - Cashback offers, vouchers, or discount coupons\n"
            "   - Scratch card rewards, lottery, or referral bonuses ('refer and earn')\n"
            "   - Payment requests (e.g. 'X has requested Rs 500 from you' - not yet paid!)\n"
            "   - Bill reminders without actual debit confirmation\n"
            "   - Login OTPs or security codes\n\n"
            "NUMBER DISAMBIGUATION:\n"
            "- 10-digit numbers starting with 6-9 are Indian MOBILE PHONE numbers, NOT payment amounts!\n"
            "- UPI reference numbers / RRN are 10-16 digit reference IDs, NOT payment amounts!\n"
            "- Real payment amounts are ALWAYS preceded or followed by ₹, Rs., INR.\n\n"
            f"Sender: {sender}\n"
            f"SMS Text: {text}\n\n"
            "Respond strictly with a JSON object in this format (no markdown, no other text):\n"
            "{\n"
            '  "is_real_transaction": true,\n'
            '  "type": "debit",\n'
            '  "amount": 450.0,\n'
            '  "merchant": "Swiggy",\n'
            '  "account_last4": "4321",\n'
            '  "reason": "verified debit from bank account"\n'
            "}"
        )

        # 1. Try Gemini API if API key exists
        if self.gemini_api_key:
            try:
                gemini_url = f"https://generativelanguage.googleapis.com/v1beta/models/gemini-1.5-flash:generateContent?key={self.gemini_api_key}"
                payload = {
                    "contents": [{"parts": [{"text": prompt}]}],
                    "generationConfig": {"temperature": 0.0, "responseMimeType": "application/json"}
                }
                resp = requests.post(gemini_url, json=payload, timeout=8.0)
                if resp.status_code == 200:
                    data = resp.json()
                    raw = data["candidates"][0]["content"]["parts"][0]["text"]
                    clean_json = re.sub(r"^```(?:json)?\s*", "", raw.strip(), flags=re.MULTILINE)
                    clean_json = re.sub(r"\s*```$", "", clean_json, flags=re.MULTILINE).strip()
                    return json.loads(clean_json)
            except Exception as e:
                logger.debug("Gemini REST API verification failed: %s", e)

        # 2. Try Ollama local daemon
        try:
            payload = {
                "model": self.ollama_model,
                "prompt": prompt,
                "stream": False,
                "format": "json",
                "options": {"temperature": 0.0},
            }
            resp = requests.post(f"{self.ollama_url}/api/generate", json=payload, timeout=10.0)
            if resp.status_code == 200:
                raw_txt = resp.json().get("response", "").strip()
                clean_json = re.sub(r"^```(?:json)?\s*", "", raw_txt, flags=re.MULTILINE)
                clean_json = re.sub(r"\s*```$", "", clean_json, flags=re.MULTILINE).strip()
                return json.loads(clean_json)
        except Exception as e:
            logger.debug("Ollama verification unavailable: %s", e)

        return None

    # --------------------------------------------------------------------------
    # Orchestrator: Classify Single SMS
    # --------------------------------------------------------------------------

    def classify_sms(
        self,
        text: str,
        sender: str = "",
        received_at: Optional[Union[int, float, str]] = None,
        use_llm: bool = True,
    ) -> SmsClassification:
        """Classify incoming SMS, filter promotional ads, and extract financial fields."""
        raw_text = (text or "").strip()
        if not raw_text:
            return SmsClassification(
                accepted=False,
                rejection_reason="empty_message",
            )

        # 1. Check for pure promotional ads, cashback scratch cards, card limit offers, loan spam, payment requests
        is_promo, promo_reason = self.is_promotional_or_ad(raw_text)
        if is_promo:
            logger.info("Rejected promotional/ad message [%s]: %s", promo_reason, raw_text[:60])
            return SmsClassification(
                accepted=False,
                rejection_reason=promo_reason,
                raw_snippet=raw_text[:60],
            )

        # 2. Extract amount and type safely (with phone number masking)
        amount, txn_type = self.extract_amount_and_type(raw_text)
        if not amount or amount <= 0:
            return SmsClassification(
                accepted=False,
                rejection_reason="no_valid_amount",
                raw_snippet=raw_text[:60],
            )

        # 3. Mandatory Action Verb Gate (Permanent architectural fix):
        # A real financial transaction MUST contain an explicit movement verb (debited/credited/paid/sent/transferred/spent/etc.).
        # Marketing messages ("card with Rs 4L available", "loan of Rs 5L approved", "credit limit increased to Rs 2L")
        # NEVER contain transaction movement action verbs.
        if not POSITIVE_VERB_RE.search(raw_text):
            logger.info("Rejected message lacking transaction action verb: %s", raw_text[:60])
            return SmsClassification(
                accepted=False,
                rejection_reason="no_action_verb",
                raw_snippet=raw_text[:60],
            )

        # Extract transaction date from body (with fallback to delivery timestamp, then current date)
        extracted_date = self.extract_date_from_body(raw_text, fallback_ts=received_at)
        if not extracted_date:
            extracted_date = datetime.now(timezone.utc).strftime("%Y-%m-%d")

        # 4. Check for positive transaction signal (banking keywords, account number, or balance)
        has_signals = self.has_positive_transaction_signal(raw_text)
        is_bank_sender = self.is_trusted_sender(sender)

        # 5. If signals are ambiguous (e.g. amount and verb found, but no clear bank account/balance/ref) -> escalate to LLM
        if not has_signals and not is_bank_sender:
            if use_llm:
                llm_res = self.verify_with_llm(raw_text, sender)
                if llm_res is not None:
                    if not llm_res.get("is_real_transaction", False):
                        return SmsClassification(
                            accepted=False,
                            rejection_reason=f"llm_rejected_{llm_res.get('reason', 'not_real_txn')}",
                            used_llm=True,
                            raw_snippet=raw_text[:60],
                        )
                    # LLM confirmed it as real
                    return SmsClassification(
                        accepted=True,
                        txn_type=str(llm_res.get("type") or txn_type or "debit").lower(),
                        amount=float(llm_res.get("amount") or amount),
                        merchant=str(llm_res.get("merchant") or self.extract_merchant(raw_text, sender)),
                        account_last4=str(llm_res.get("account_last4") or self.extract_account_last4(raw_text) or "----"),
                        upi_ref=self.extract_upi_ref(raw_text),
                        date=extracted_date,
                        confidence="medium",
                        used_llm=True,
                        raw_snippet=raw_text[:60],
                    )

            # Without LLM confirmation and without positive banking signals, drop
            return SmsClassification(
                accepted=False,
                rejection_reason="lacks_banking_signals",
                raw_snippet=raw_text[:60],
            )

        # 6. Extract remaining fields
        merchant = self.extract_merchant(raw_text, sender)
        account_last4 = self.extract_account_last4(raw_text) or "----"
        upi_ref = self.extract_upi_ref(raw_text) or (sender[:40] if sender else "SMS")

        confidence = "high" if (has_signals and is_bank_sender) else "medium"

        return SmsClassification(
            accepted=True,
            txn_type=txn_type or "debit",
            amount=amount,
            merchant=merchant,
            account_last4=account_last4,
            upi_ref=upi_ref,
            date=extracted_date,
            confidence=confidence,
            raw_snippet=raw_text[:60],
        )
