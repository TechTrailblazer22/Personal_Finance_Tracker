"""Deterministic, evidence-based classification of bank / UPI / wallet SMS.

Design: a message is a transaction only if it *proves* that money moved on the user's own
account, card or wallet. That means all of:

  1. a confirmed, past-tense movement event ("debited", "Sent Rs..", "credited", ...), not a
     future or conditional one ("can be credited", "will be debited", "get cashback");
  2. an amount attached to that event (balances, limits and dues are excluded);
  3. an anchor tying it to the user (A/c, card, UPI, wallet, a reference id or a balance).

Anything else is *rejected with a reason* (offer, loan pitch, statement, plan expiry, ...), or
marked *ambiguous* when it looks money-related but fits no known shape. Only ambiguous messages
are ever shown to an LLM. This replaces the earlier blacklist approach, where every new ad
wording needed a new pattern.
"""

from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
import hashlib
import re
from typing import Optional, Union

# SMS delivery times are shown and dated in Indian time
IST = timezone(timedelta(hours=5, minutes=30))

# ------------------------------------------------------------------------------
# Building blocks
# ------------------------------------------------------------------------------

_I = re.IGNORECASE

CUR = r"(?:rs\.?|inr|₹)\s*:?\s*"
NUM = r"(\d{1,3}(?:,\d{2,3})+(?:\.\d{1,2})?|\d+(?:\.\d{1,2})?)"
CUR_AMT_RE = re.compile(CUR + NUM, _I)

URL_RE = re.compile(r"(?:https?://|www\.)\S+|\b[\w.-]+\.(?:in|com|io|cc|co|bank\.in|me|ly)/\S*", _I)
PHONE_RE = re.compile(r"(?:\+?91[\-\s]?)?(?:\b[6-9]\d{4}[\-\s]?\d{5}\b|\b[6-9]\d{9}\b)")
HELPLINE_RE = re.compile(r"\b1800[\-\s]?\d{3}[\-\s]?\d{3,4}\b|\b1860[\-\s]?\d{3}[\-\s]?\d{3,4}\b")

# Balances, limits and dues are never the transaction amount
_BALANCE_SPAN_RE = re.compile(
    r"\b(?:avl|avail(?:able)?|ledger|closing|clear)?\.?\s*(?:bal(?:ance)?|lmt|limit)\b\s*(?:is|:|-)?\s*"
    r"(?:rs\.?|inr|₹)?\s*:?\s*\d[\d,]*(?:\.\d{1,2})?",
    _I,
)
_DUE_SPAN_RE = re.compile(
    r"\b(?:total|min(?:imum)?)\s+(?:amt|amount)\s+due\s*(?:rs\.?|inr|₹)?\s*:?\s*\d[\d,]*(?:\.\d+)?", _I
)

# ------------------------------------------------------------------------------
# Movement events
# ------------------------------------------------------------------------------

_DEBIT_VERBS = {"debited", "deducted", "withdrawn", "spent", "paid", "sent", "transferred", "charged", "purchased"}
_EVENT_RE = re.compile(
    r"\b(debited|deducted|withdrawn|spent|paid|sent|transferred|charged|purchased|credited|received|deposited|refunded)\b",
    _I,
)
_ADDED_RE = re.compile(r"\badded\s+to\s+(?:your\s+)?(?:\w+\s+)?(?:wallet|a\/c|account|balance)\b", _I)
_TXN_DONE_RE = re.compile(
    r"\b(?:txn|transaction|purchase|payment)\s+of\s+" + CUR + NUM + r".{0,60}?\b(?:done|successful|approved|completed)\b", _I
)
# Future / conditional / promotional framing immediately before a verb ("can be credited", "get ... credited")
_GUARD_LEFT_RE = re.compile(
    r"\b(?:can|could|will|would|may|might|should|shall|get|gets|win|earn|to\s+be|if|when|once|upon|after|before|until|unless|expected)\b",
    _I,
)
_CLAUSE_SPLIT_RE = re.compile(r"(?<=[!?;])\s|(?<=[a-z0-9\)])\.\s+(?=[A-Z])")

_FAILED_RE = re.compile(
    r"\b(?:failed|declined|unsuccessful|not\s+(?:been\s+)?(?:successful|processed|completed)|"
    r"could\s+not\s+be\s+processed|unable\s+to\s+process|insufficient\s+(?:funds|balance)|"
    r"will\s+be\s+(?:refunded|reversed)|reversed\s+back)\b",
    _I,
)
_OTP_RE = re.compile(
    r"\b\d{4,8}\s+is\s+(?:your\s+|the\s+)?(?:otp|one[- ]time|verification|secret|security)|"
    r"\b(?:otp|one[- ]time\s+password|verification\s+code|passcode)\b.{0,80}?\b(?:is|:)\s*\d{4,8}\b|"
    r"\buse\s+\d{4,8}\s+(?:as|to)\b",
    _I,
)
# Real bank alerts end with "never share OTP/PIN"; that boilerplate must not make them look like OTPs
_SHARE_WARNING_RE = re.compile(r"\b(?:do\s*n[o']?t|never|not)\s+share\b[^.]{0,60}", _I)
_PAYMENT_REQUEST_RE = re.compile(
    r"\b(?:has\s+requested|requested\s+money|requesting\s+payment|collect\s+request|approve\s+(?:the\s+)?payment\s+request)\b", _I
)
# "Payment of Rs X received on your <bank> card": the card-bill acknowledgement. The bank-side
# debit SMS already records the money leaving, so counting this too would double it.
_CARD_PAYMENT_ACK_RE = re.compile(
    r"\bpayment\s+of\s+" + CUR + NUM + r"\s+(?:has\s+been\s+|is\s+)?(?:received|credited)\s+(?:on|towards|in|to)\s+your\s+.{0,40}?card",
    _I,
)

# Anchors tying a message to the user's own instrument
_INSTRUMENT_RE = re.compile(r"\b(?:a\/c|acct?\.?|account|card|wallet|upi|vpa|imps|neft|rtgs|fastag)\b", _I)
_REF_RE = re.compile(
    r"\b(?:upi(?:\s*ref)?|rrn|ref(?:\s*no\.?)?|refno|txn(?:\s*id)?|transaction\s*(?:id|no\.?)|utr|trxn\s*id)\s*[:#\-\s]*([A-Za-z0-9]{8,24})\b",
    _I,
)
_BALANCE_RE = re.compile(r"\b(?:avl|avail(?:able)?)\.?\s*(?:bal(?:ance)?|lmt|limit)\b|\bbal(?:ance)?\s*(?:is|:)", _I)
_ACCOUNT_RE = re.compile(
    r"\b(?:a\/c|acct?\.?|account|card)\s*(?:no\.?\s*)?(?:ending\s*(?:with\s*|in\s*)?)?[xX*\-]*\s*(\d{2,6})\b", _I
)

# ------------------------------------------------------------------------------
# Special templates (shapes with no plain "debited"/"credited" verb)
# ------------------------------------------------------------------------------

_IPO_RE = re.compile(
    r"\bIPO\s+(.+?)\s*:\s*App(?:lication)?\s*(?:no\.?|number)\s*[:\-]?\s*(\d+)\s+for\s+" + CUR + NUM + r"\s+received", _I
)
_MANDATE_KIND_RE = re.compile(r"e-?mandate|auto(?:matic)?\s*pay(?:ment)?|standing\s+instruction", _I)
_MANDATE_DONE_RE = re.compile(
    r"\b(?:has|have)\s+been\s+(?:successfully\s+)?(?:registered|set\s*up|created|activated)\b|"
    r"\b(?:registered|set\s*up|setup)\s+successfully\b",
    _I,
)
_MANDATE_AMOUNT_RES = [
    re.compile(r"limit\s+amount\s*(?:\([^)]*\))?\s*:?\s*(?:" + CUR + r")?" + NUM, _I),
    re.compile(r"\bdebit\s+of\s+(?:" + CUR + r")?" + NUM, _I),
    re.compile(r"\bpayment\s+of\s+" + CUR + NUM, _I),
]
_RECHARGE_DONE_RE = re.compile(
    r"\brecharge\s+(?:is\s+)?successful\b|\bsuccessfully\s+recharged\b|\brecharge\s+of\s+" + CUR + NUM + r"\s+(?:is\s+)?(?:successful|done|completed)",
    _I,
)
_RECHARGE_AMOUNT_RES = [
    re.compile(r"(?:plan\s*name|recharge\s+amount|amount|recharge\s+of)\s*[:\-]?\s*(?:" + CUR + r")?" + NUM, _I),
    CUR_AMT_RE,
]
_OPERATOR_RE = re.compile(r"\b(jio|airtel|vodafone\s+idea|vi|bsnl|tata\s*play|dish\s*tv|d2h)\b", _I)
_PAYMENT_RECEIPT_RES = [
    re.compile(r"\b(?:successfully\s+)?(?:received|processed)\s+your\s+payment\s+of\s+" + CUR + NUM, _I),
    re.compile(r"\byour\s+payment\s+of\s+" + CUR + NUM + r"(?:\s+(?:to|for|towards)\s+.{1,40}?)?\s+(?:is|was|has\s+been)\s+(?:successful|received|completed)", _I),
]
_CARD_USE_RE = re.compile(
    r"\b(?:using|used)\s+(?:your\s+)?.{0,40}?\b(?:card|a\/c|account)\b.{0,30}?\b(?:for|of)\s+" + CUR + NUM, _I
)
_SIP_RE = re.compile(r"\bsip\b", _I)
_SIP_DONE_RE = re.compile(r"\b(?:successful(?:ly)?|processed|executed|debited|installment\s+received)\b", _I)

# ------------------------------------------------------------------------------
# Why a non-transaction was rejected (reason strings feed the import summary)
# ------------------------------------------------------------------------------

_NEGATIVES: list[tuple[str, re.Pattern]] = [
    ("scheduled_future_payment", re.compile(
        r"\b(?:will|shall|to)\s+be\s+(?:auto-?\s*)?(?:debited|credited|charged|deducted)\b|\bwill\s+(?:auto-?\s*)?debit\b", _I)),
    ("statement_or_due_reminder", re.compile(
        r"\b(?:e-?statement|statement\s+(?:for|is|has)|total\s+amt\s+due|min(?:imum)?\s+(?:amt|amount)\s+due|"
        r"payable\s+by|due\s+(?:date|on|by)|bill\s+(?:is\s+)?due|pay\s+your\s+bill|reminder)\b", _I)),
    ("plan_expiry_notice", re.compile(
        r"\b(?:plan|pack|validity|subscription)\b.{0,80}\b(?:expired|expiring|expires|expiry)\b|"
        r"\b(?:expired|expiring)\s+(?:on|soon)\b|\bupcoming\s+plan\b|\bautomatically\s+get\s+activated\b", _I)),
    ("market_tips", re.compile(
        r"\b(?:buy\s+band|target\s+rs|entry\s+price|listing\s+rs|profitable\s+ipo|multibagger|registered\s+broker|"
        r"stock\s+(?:tip|pick)|ipo\s+(?:details|allotment\s+status|gmp)|next\s+pick)\b", _I)),
    ("loan_or_card_offer", re.compile(
        r"\b(?:loan|emi\s+from|pre-?approved|pre-?qualified|eligib\w+|credit\s+limit|card\s+limit|"
        r"(?:card|limit)\b.{0,40}\b(?:is\s+)?(?:available|ready|approved)|lifetime\s+free|same-?day\s+(?:credit|approval)|"
        r"apply\s+(?:now|today)|disburs\w+|your\s+application)\b", _I)),
    ("promotional_offer", re.compile(
        r"\b(?:cashback|cash\s+back|offer|discount|off|flat|up\s*to|upto|bonus|voucher|coupon|e-?voucher|reward|points|"
        r"win|free|exclusive|congratulations?|claim|avail|book\s+now|shop|use\s+code|t\s*&\s*c|tnc|terms|"
        r"click|recharge\s+(?:now|with|karein)|get\s+(?:up|flat|rs|\d)|tak\s+ka|abhi)\b|%\s*off", _I)),
]

# A message that talks about money but fits no shape above goes to the (optional) LLM judge
_WEAK_EVENT_RE = re.compile(
    r"\b(?:credited|debited|paid|sent|received|payment|txn|transaction|recharge[d]?|refund(?:ed)?|purchase[d]?|"
    r"withdraw\w*|deposit\w*|autopay|mandate|emi|premium|transferred|spent|charged)\b",
    _I,
)

# Sender IDs: "VM-HDFCBK-S" = operator prefix, header, suffix (P promotional, S/T service/transactional)
_SENDER_RE = re.compile(r"^(?:[A-Z]{2}-)?([A-Z0-9&]{3,11})(?:-([A-Z]))?$")
TRUSTED_HEADERS = (
    "HDFCBK", "HDFCBN", "SBIBNK", "SBIUPI", "SBIPSG", "SBICRD", "SBIINB", "ICICIB", "ICICIT", "AXISBK", "KOTAKB", "KOTAK",
    "PAYTMB", "PAYTM", "YESBNK", "SCBNK", "BOIIND", "IDFCFB", "INDUSB", "CANBNK", "PNBSMS", "UNIONB", "BARODB", "RBLBNK",
    "FBLBNK", "AUBANK", "GPAY", "PHONEPE", "CRED", "AMAZON", "BHIM", "SLICE", "ONECARD", "JUPITER", "JIOPAY", "AIRTEL",
)


@dataclass
class RuleResult:
    """Outcome of the rule engine for a single message."""

    verdict: str  # "accept" | "reject" | "ambiguous"
    reason: str
    txn_type: Optional[str] = None  # debit | credit | investment
    amount: Optional[float] = None
    merchant: Optional[str] = None
    account_last4: Optional[str] = None
    upi_ref: Optional[str] = None
    kind: Optional[str] = None  # movement | mandate | recharge | ipo | sip | cashback | receipt
    confidence: str = "medium"
    is_card: bool = False  # the money moved on a credit card (see is_credit_card_message)


# ------------------------------------------------------------------------------
# Small utilities
# ------------------------------------------------------------------------------

def normalize(text: str) -> str:
    return re.sub(r"\s+", " ", (text or "").replace(" ", " ")).strip()


def mask_urls_and_phones(text: str) -> str:
    """Hide URLs, mobile numbers and helplines so they can never be read as amounts or ids."""
    masked = URL_RE.sub(" [URL] ", text)
    masked = HELPLINE_RE.sub(" [HELPLINE] ", masked)
    return PHONE_RE.sub(" [PHONE] ", masked)


EMAIL_RE = re.compile(r"[\w.+-]+@[\w-]+(?:\.[\w-]+)+")
_NUM_RE = re.compile(NUM)


def mask_for_llm(text: str) -> str:
    """Strip personal identifiers before a message is sent to any external model."""
    # Email addresses first: a UPI id (name@bank) has no dot after the @, so it is left to the rules below
    masked = EMAIL_RE.sub("[EMAIL]", normalize(text))
    masked = mask_urls_and_phones(masked)
    masked = re.sub(r"(?<=[Xx*])\d{2,6}\b", "####", masked)
    masked = re.sub(r"\b\d{9,}\b", "[ID]", masked)
    return masked


def amount_appears_in(text: str, amount: float) -> bool:
    """Whether [amount] is written somewhere in [text] (so a model cannot invent a figure)."""
    present = {round(float(m.group(1).replace(",", "")), 2) for m in _NUM_RE.finditer(text or "")}
    return round(float(amount), 2) in present


def template_hash(text: str) -> str:
    """Stable fingerprint of a message's *shape* (digits and URLs collapsed), never its content."""
    t = URL_RE.sub("<u>", normalize(text).lower())
    t = re.sub(r"\d+", "0", t)
    return hashlib.sha256(re.sub(r"\s+", " ", t).encode("utf-8")).hexdigest()[:32]


def delivery_time_ist(ts: Union[int, float, str, None]) -> Optional[str]:
    """Format a device delivery timestamp (epoch ms or s) as HH:MM:SS in Indian time."""
    if ts is None:
        return None
    try:
        raw = float(ts)
    except (TypeError, ValueError):
        return None
    if raw > 1e11:
        raw /= 1000.0
    if not 0 < raw < 4e9:
        return None
    return datetime.fromtimestamp(raw, tz=IST).strftime("%H:%M:%S")


def delivery_date_ist(ts: Union[int, float, str, None]) -> Optional[date]:
    """Calendar date (Indian time) of a device delivery timestamp (epoch ms or s)."""
    if ts is None:
        return None
    try:
        raw = float(ts)
    except (TypeError, ValueError):
        return None
    if raw > 1e11:
        raw /= 1000.0
    if not 0 < raw < 4e9:
        return None
    return datetime.fromtimestamp(raw, tz=IST).date()


def sender_gate(sender: Optional[str]) -> Optional[str]:
    """Reject by sender alone: personal numbers (privacy) and DLT-promotional (-P) headers."""
    s = (sender or "").strip().upper()
    if not s:
        return None
    if re.fullmatch(r"\+?[\d\s\-]+", s):
        return "personal_number_sender" if len(re.sub(r"\D", "", s)) >= 10 else None
    m = _SENDER_RE.match(s)
    if m and m.group(2) == "P":
        return "promotional_sender"
    return None


def is_trusted_sender(sender: Optional[str]) -> bool:
    s = (sender or "").strip().upper()
    m = _SENDER_RE.match(s)
    header = m.group(1) if m else s
    return any(header == h or header.startswith(h) for h in TRUSTED_HEADERS)


# ------------------------------------------------------------------------------
# Credit-card detection
# ------------------------------------------------------------------------------
# Headers that only ever send credit-card alerts (a bank's own header, such as HDFCBK, sends both kinds)
CARD_ONLY_HEADERS = ("SBICRD", "SBICARD", "ONECARD", "AMEXIN")

_CREDIT_CARD_RE = re.compile(
    r"\bcredit\s*card\b|\bcc\s*(?:ending|x+|\*+|no\b)"  # "HDFC Credit Card", "CC ending 1234"
    r"|\b(?:avl|avail(?:able)?)\.?\s*(?:credit\s*)?(?:lmt|limit)\b",  # a card has a limit; an account has a balance
    _I,
)
_DEBIT_CARD_RE = re.compile(r"\bdebit\s*card\b", _I)
# Paying the card's bill from a bank account mentions the card too, but the money moved on the BANK account.
# That debit is what should count (it is the spending catching up), so it must not look like a card purchase.
_PAYING_A_CARD_RE = re.compile(
    r"\b(?:to|towards)\b[^.\n]{0,40}\bcredit\s*card\b|\bcredit\s*card\s*(?:bill|payment|dues|outstanding|autopay)\b"
    r"|\bcc\s*(?:bill|payment|dues)\b",
    _I,
)


def is_paying_a_card_bill(text: str) -> bool:
    """True when the text is about paying a credit card's bill (money leaving a bank account towards the card)."""
    return bool(_PAYING_A_CARD_RE.search(normalize(text)))


def is_credit_card_message(text: str, sender: Optional[str] = None) -> bool:
    """True when the money in this message moved on a credit card (a purchase or refund), not on a bank account.

    Signals: the words "credit card", a card-only sender header, or "available limit" (cards report a limit,
    accounts report a balance). A message that is the *payment* of a card bill is not a card purchase, and a
    message that only names a debit card is not a credit card.
    """
    t = normalize(text)
    if not t or _PAYING_A_CARD_RE.search(t):
        return False
    if _CREDIT_CARD_RE.search(t):
        return True
    if _DEBIT_CARD_RE.search(t):
        return False
    m = _SENDER_RE.match((sender or "").strip().upper())
    return bool(m and m.group(1) in CARD_ONLY_HEADERS)


def _to_float(raw: str) -> Optional[float]:
    try:
        val = float(raw.replace(",", ""))
    except ValueError:
        return None
    return val if 0 < val <= 10_000_000 else None


# ------------------------------------------------------------------------------
# Field extraction
# ------------------------------------------------------------------------------

_NAME = r"([A-Za-z0-9][A-Za-z0-9 &'.@_\-]{1,48}?)"
_STOP = (
    r"(?=\s+(?:ref(?:no)?|rrn|utr|upi|on|via|using|avl|bal|if|not|call|from|a\/c|acct?|dated?|at|for|towards|txn|"
    r"transaction|id|info)\b|\s*[,;(]|\.\s|\.$|\s*$)"
)
_NOT_A_NAME = {"your", "you", "a/c", "bank", "account", "self", "the", "me"}
_MODES = {"neft", "imps", "rtgs", "upi", "cash", "cheque", "clearing", "transfer", "branch", "atm"}

_DEBIT_NAME_RES = [
    re.compile(r"\b(?:trf|transfer(?:red)?|sent|paid|payment)\b.{0,80}?\bto\s+(?:vpa\s+)?" + _NAME + _STOP, _I),
    re.compile(r"\bto\s+(?:vpa\s+)?" + _NAME + _STOP, _I),
    re.compile(r"\b(?:at|towards)\s+" + _NAME + _STOP, _I),
]
_CREDIT_NAME_RES = [
    re.compile(r"\bfrom\s+(?:vpa\s+)?" + _NAME + _STOP, _I),
    re.compile(r"\bby\s+" + _NAME + _STOP, _I),
]
_BANK_BRAND_RE = re.compile(
    r"\b(HDFC|ICICI|SBI|Axis|Kotak|Yes|IDFC(?:\s+FIRST)?|PNB|Canara|Union|Bank\s+of\s+Baroda|IndusInd|RBL|Federal|AU)\s+(?:Small\s+Finance\s+)?Bank\b",
    _I,
)
_SIGNATURE_RE = re.compile(r"[-–]\s*([A-Za-z][A-Za-z &]{2,40})\s*$")


def _clean_name(raw: str) -> Optional[str]:
    name = raw.strip(" .,-")
    if len(name) < 2 or name.lower() in _NOT_A_NAME or name.lower() in _MODES or re.fullmatch(r"[\d\s.]+", name):
        return None
    if name.isupper() or name.islower():
        name = name.title()
    return name[:60]


def extract_counterparty(text: str, side: str) -> Optional[str]:
    """Who the money went to / came from, or None when the message doesn't say."""
    m = re.search(r"\bmerchant\s*:\s*([^,]+?)\s*,", text, _I)
    if m and _clean_name(m.group(1)):
        return _clean_name(m.group(1))
    info = re.search(r"\binfo\s*:\s*(?:upi-)?([A-Za-z][A-Za-z0-9 &]{1,40}?)-\d", text, _I)
    if info and side == "debit" and _clean_name(info.group(1)):
        return _clean_name(info.group(1))
    for pat in (_DEBIT_NAME_RES if side == "debit" else _CREDIT_NAME_RES):
        for m in pat.finditer(text):
            name = _clean_name(m.group(1))
            if name:
                return name
    return None


def _bank_brand(text: str) -> Optional[str]:
    m = _BANK_BRAND_RE.search(text)
    return f"{m.group(1).title() if len(m.group(1)) > 3 else m.group(1).upper()} Bank" if m else None


def _signature_bank(text: str) -> Optional[str]:
    m = _SIGNATURE_RE.search(text)
    return _clean_name(m.group(1)) if m else None


def extract_account_last4(text: str) -> Optional[str]:
    m = _ACCOUNT_RE.search(text)
    return m.group(1)[-4:] if m else None


def extract_ref(text: str) -> Optional[str]:
    for m in _REF_RE.finditer(text):
        if any(c.isdigit() for c in m.group(1)):
            return m.group(1)
    return None


def _blocked_spans(text: str) -> list[tuple[int, int]]:
    return [m.span() for m in _BALANCE_SPAN_RE.finditer(text)] + [m.span() for m in _DUE_SPAN_RE.finditer(text)]


def _amount_near(text: str, ev_start: int, ev_end: int) -> Optional[float]:
    """The amount tied to an event: 'debited by 28.33' directly, else the nearest currency amount."""
    direct = re.match(r"\s*(?:by|with|for|of)\s+(?:" + CUR + r")?" + NUM + r"(?![\d,]*[A-Za-z])", text[ev_end:], _I)
    if direct:
        val = _to_float(direct.group(1))
        if val:
            return val

    blocked = _blocked_spans(text)
    best: Optional[tuple[int, float]] = None
    for m in CUR_AMT_RE.finditer(text):
        if any(a <= m.start() < b for a, b in blocked):
            continue
        val = _to_float(m.group(1))
        if not val:
            continue
        dist = abs(m.start() - ev_start)
        if dist <= 90 and (best is None or dist < best[0]):
            best = (dist, val)
    return best[1] if best else None


def _first_amount(text: str, patterns: list[re.Pattern]) -> Optional[float]:
    for pat in patterns:
        m = pat.search(text)
        if m:
            val = _to_float(m.group(m.lastindex))
            if val:
                return val
    return None


def _guarded(text: str, ev_start: int) -> bool:
    """True if the verb sits in a future/conditional/promotional clause."""
    left = text[max(0, ev_start - 90): ev_start]
    clause = _CLAUSE_SPLIT_RE.split(left)[-1]
    return bool(_GUARD_LEFT_RE.search(clause))


def _has_anchor(text: str) -> bool:
    return bool(_INSTRUMENT_RE.search(text) or extract_ref(text) or _BALANCE_RE.search(text))


# ------------------------------------------------------------------------------
# Templates
# ------------------------------------------------------------------------------

def _accept(text: str, **kw) -> RuleResult:
    ref = extract_ref(text)
    conf = "high" if (ref or _BALANCE_RE.search(text)) else "medium"
    return RuleResult(
        verdict="accept",
        reason=kw.pop("reason", "confirmed_transaction"),
        account_last4=extract_account_last4(text),
        upi_ref=ref,
        confidence=kw.pop("confidence", conf),
        **kw,
    )


def _try_ipo(t: str) -> Optional[RuleResult]:
    m = _IPO_RE.search(t)
    amount = _to_float(m.group(3)) if m else None
    if not m or not amount:
        return None
    return _accept(t, txn_type="investment", amount=amount, merchant=f"IPO - {m.group(1).strip()}"[:90],
                   kind="ipo", reason="ipo_application", confidence="high")


def _try_mandate(t: str) -> Optional[RuleResult]:
    if not (_MANDATE_KIND_RE.search(t) and _MANDATE_DONE_RE.search(t)):
        return None
    amount = _first_amount(t, _MANDATE_AMOUNT_RES)
    if not amount:
        return None
    merchant = None
    m = re.search(r"\bmerchant\s*:\s*([^,]+?)\s*,", t, _I) or re.search(r"\bfor\s+(.+?)\s+has\s+been\b", t, _I)
    if m:
        merchant = _clean_name(m.group(1))
    return _accept(t, txn_type="debit", amount=amount, merchant=merchant or "Auto-pay mandate",
                   kind="mandate", reason="autopay_mandate", confidence="medium")


def _try_recharge(t: str) -> Optional[RuleResult]:
    if not _RECHARGE_DONE_RE.search(t) or re.search(r"\balready\s+recharged\b", t, _I):
        return None
    amount = _first_amount(t, _RECHARGE_AMOUNT_RES)
    if not amount:
        return None
    op = _OPERATOR_RE.search(t)
    brand = op.group(1) if op else ""
    merchant = f"{brand.upper() if brand.lower() in ('vi', 'bsnl', 'd2h') else brand.title()} Recharge" if brand else "Mobile Recharge"
    return _accept(t, txn_type="debit", amount=amount, merchant=merchant, kind="recharge",
                   reason="recharge_successful", confidence="high")


def _try_receipt(t: str) -> Optional[RuleResult]:
    for pat in _PAYMENT_RECEIPT_RES:
        m = pat.search(t)
        if m:
            amount = _to_float(m.group(m.lastindex))
            if amount:
                dest = re.search(r"\b(?:to|for|towards)\s+(.+?)\s+(?:is|was|has)\b", t, _I)
                merchant = _clean_name(dest.group(1)) if dest else None
                return _accept(t, txn_type="debit", amount=amount, merchant=merchant or _signature_bank(t) or "Payment",
                               kind="receipt", reason="payment_receipt")
    return None


def _try_card_use(t: str) -> Optional[RuleResult]:
    """'Thank you for using your Axis Bank Card ending 4321 for INR 1,299.00 at AMAZON'."""
    m = _CARD_USE_RE.search(t)
    if not m or _guarded(t, m.start()) or not extract_account_last4(t):
        return None
    amount = _to_float(m.group(m.lastindex))
    if not amount:
        return None
    merchant = extract_counterparty(t, "debit") or _bank_brand(t) or "Card Purchase"
    return _accept(t, txn_type="debit", amount=amount, merchant=merchant, kind="movement", reason="card_purchase")


def _try_sip(t: str) -> Optional[RuleResult]:
    if not (_SIP_RE.search(t) and _SIP_DONE_RE.search(t)):
        return None
    m = CUR_AMT_RE.search(t)
    amount = _to_float(m.group(1)) if m else None
    if not amount:
        return None
    fund = re.search(r"\b(?:in|for)\s+(.{3,50}?(?:fund|scheme|plan))\b", t, _I)
    return _accept(t, txn_type="investment", amount=amount, merchant=(_clean_name(fund.group(1)) if fund else None) or "Mutual Fund SIP",
                   kind="sip", reason="sip_executed")


def _try_movement(t: str) -> Optional[RuleResult]:
    """The general case: a confirmed debit/credit verb + attached amount + anchor."""
    events: list[tuple[int, int, str, str]] = []  # (start, end, verb, side)
    for m in _EVENT_RE.finditer(t):
        verb = m.group(1).lower()
        if _guarded(t, m.start()):
            continue
        side = "debit" if verb in _DEBIT_VERBS else "credit"
        if verb == "transferred" and re.match(r"\s*to\s+your\b", t[m.end(): m.end() + 14], _I):
            side = "credit"
        events.append((m.start(), m.end(), verb, side))
    for m in _ADDED_RE.finditer(t):
        if not _guarded(t, m.start()):
            events.append((m.start(), m.end(), "added", "credit"))
    for m in _TXN_DONE_RE.finditer(t):
        events.append((m.start(), m.start() + 3, "txn", "debit"))
    events.sort()

    cashback = bool(re.search(r"\bcash\s*back\b", t, _I))
    anchored = _has_anchor(t)
    # Ads love "credited": when the text also reads like an offer, require hard proof that the money
    # hit the user's own account (account digits, a reference id or a balance), not just the word "account"
    offer_like = negative_reason(re.sub(r"\bcash\s*back\b", " ", t, flags=_I)) in _OFFER_REASONS
    hard_anchor = bool(extract_account_last4(t) or extract_ref(t) or _BALANCE_RE.search(t))
    for start, end, verb, side in events:
        amount = _amount_near(t, start, end)
        if not amount:
            continue
        is_cashback_credit = cashback and side == "credit"
        if not (anchored or is_cashback_credit):
            continue
        if offer_like and not hard_anchor:
            continue
        merchant = extract_counterparty(t, side)
        kind = "cashback" if is_cashback_credit else "movement"
        if kind == "cashback":
            merchant = "Cashback"
        merchant = merchant or _signature_bank(t) or _bank_brand(t) or ("Bank Credit" if side == "credit" else "Bank Debit")
        return _accept(t, txn_type=side, amount=amount, merchant=merchant, kind=kind,
                       reason="cashback_credited" if kind == "cashback" else "confirmed_transaction")
    return None


_TEMPLATES = (_try_ipo, _try_mandate, _try_recharge, _try_receipt, _try_sip, _try_card_use, _try_movement)


_OFFER_REASONS = {"loan_or_card_offer", "promotional_offer", "market_tips"}


def negative_reason(t: str) -> Optional[str]:
    """First matching 'this is not a transaction' category, or None."""
    for reason, pat in _NEGATIVES:
        if pat.search(t):
            return reason
    return None


def cashback_credited(text: str) -> bool:
    """True for 'Cashback of Rs 5 credited to your wallet' (a real credit), False for offers."""
    t = mask_urls_and_phones(normalize(text))
    if not re.search(r"\bcash\s*back\b", t, _I):
        return False
    for m in _EVENT_RE.finditer(t):
        if m.group(1).lower() in ("credited", "received") and not _guarded(t, m.start()) and _amount_near(t, m.start(), m.end()):
            return True
    return False


def has_confirmed_event(text: str) -> bool:
    """True if the text contains a confirmed (non-future, non-conditional) money-movement result."""
    t = mask_urls_and_phones(normalize(text))
    return any(fn(t) for fn in _TEMPLATES)


def analyze(text: str, sender: str = "") -> RuleResult:
    """Classify one SMS. Never calls out to a network or LLM."""
    raw = normalize(text)
    if not raw:
        return RuleResult("reject", "empty_message")

    gate = sender_gate(sender)
    if gate:
        return RuleResult("reject", gate)

    t = mask_urls_and_phones(raw)
    if _OTP_RE.search(_SHARE_WARNING_RE.sub(" ", t)):
        return RuleResult("reject", "otp")
    if _PAYMENT_REQUEST_RE.search(t):
        return RuleResult("reject", "payment_request")
    if _FAILED_RE.search(t):
        return RuleResult("reject", "failed_transaction")
    if _CARD_PAYMENT_ACK_RE.search(t):
        return RuleResult("reject", "card_bill_payment_ack")

    for fn in _TEMPLATES:
        res = fn(t)
        if res:
            if res.confidence == "medium" and is_trusted_sender(sender):
                res.confidence = "high"
            if res.txn_type in ("debit", "credit"):
                res.is_card = is_credit_card_message(raw, sender)
            return res

    reason = negative_reason(t)
    if reason:
        return RuleResult("reject", reason)

    has_money = bool(CUR_AMT_RE.search(t))
    if has_money and _WEAK_EVENT_RE.search(t):
        return RuleResult("ambiguous", "unrecognised_money_message")
    return RuleResult("reject", "no_transaction_event")
