"""LLM judge for the small slice of SMS the rule engine cannot decide.

The rule engine (sms_rules) settles the clear cases for free. Only messages that mention money
but fit no known shape reach this module. The judge:

  * sees a *masked* message (URLs, phone numbers, account digits and long ids removed);
  * is shown few-shot examples, including the hard look-alikes (plan expiry vs recharge receipt);
  * must answer in strict JSON, and its amount must literally appear in the message, so a
    hallucinated figure can never become a transaction;
  * is optional: with no provider configured, ambiguous messages are simply not imported.

Providers are tried in order: Groq (GROQ_API_KEY), Anthropic (ANTHROPIC_API_KEY), Gemini (GEMINI_API_KEY),
then Ollama. All but a local Ollama send the (masked) text off the machine.
"""

from __future__ import annotations

from dataclasses import dataclass
import json
import logging
import os
import re
import time
from typing import Any, Optional

import requests

from src.groq_client import groq_complete, groq_key
from src.llm_fallback import ollama_headers
from src.parsers.sms_rules import NUM, mask_for_llm

logger = logging.getLogger("finance_tracker.parsers.sms_judge")

VERDICTS = {"debit", "credit", "investment", "not_transaction"}

SYSTEM_PROMPT = (
    "You classify Indian bank / UPI / wallet SMS for a personal finance app.\n"
    "A message is a TRANSACTION only if it CONFIRMS that money has ALREADY moved on the recipient's OWN "
    "account, card or wallet (debit = money left, credit = money arrived, investment = IPO/SIP/mutual fund purchase).\n"
    "Everything else is not_transaction: offers, cashback ADS, discounts, loan or credit-card pitches, credit limits, "
    "plan-expiry or renewal notices, statements and bill reminders, future or scheduled payments, payment requests, OTPs, "
    "failed payments, stock tips, order or delivery updates.\n"
    "Cashback that has actually been credited IS a credit transaction. A recharge or payment RECEIPT is a debit.\n"
    "Amounts are only valid if they appear in the message. Mobile numbers and ids are never amounts.\n"
    'Reply with ONE JSON object and nothing else: {"verdict": "debit|credit|investment|not_transaction", '
    '"amount": <number or null>, "merchant": <string or null>, "reason": <short string>}'
)

# (masked message, expected JSON) - the hard cases first
FEW_SHOT: list[tuple[str, dict[str, Any]]] = [
    ("Your plan Rs 666_70D for Jio Number [PHONE] has expired on 08-Oct-26. You have already recharged with Rs 799_84D plan, which will automatically get activated.",
     {"verdict": "not_transaction", "amount": None, "merchant": None, "reason": "plan expiry notice, not a payment"}),
    ("Recharge Successful ! Plan Name : 799.0 Jio Number : [PHONE] Transaction ID : [ID] Validity - 84 Days",
     {"verdict": "debit", "amount": 799.0, "merchant": "Jio Recharge", "reason": "recharge receipt"}),
    ("Payein Rs. 200 tak ka cashback abhi! Bas Airtel app se recharge karein: [URL]",
     {"verdict": "not_transaction", "amount": None, "merchant": None, "reason": "cashback offer"}),
    ("Cashback of Rs 12 has been credited to your Paytm wallet.",
     {"verdict": "credit", "amount": 12.0, "merchant": "Cashback", "reason": "cashback actually credited"}),
    ("Dear Customer, your Tata Neu Card with up to Rs.4,00,000* is available. Confirm your details: [URL]",
     {"verdict": "not_transaction", "amount": None, "merchant": None, "reason": "card offer"}),
    ("Txn of INR 1,299.00 done on Card ending #### at AMAZON on 12-OCT-26.",
     {"verdict": "debit", "amount": 1299.0, "merchant": "Amazon", "reason": "card purchase confirmed"}),
    ("Rs 5,000 will be debited from your A/c XX#### on 5th Nov towards EMI.",
     {"verdict": "not_transaction", "amount": None, "merchant": None, "reason": "future scheduled payment"}),
    ("Your FASTag is debited with Rs 85 at Kherki Daula toll plaza.",
     {"verdict": "debit", "amount": 85.0, "merchant": "Kherki Daula Toll", "reason": "toll debit"}),
    ("E-statement of SBI Credit Card ending XX## has been mailed. Total Amt Due Rs 430; Min Amt Due Rs 200; Payable by 25/10/2026.",
     {"verdict": "not_transaction", "amount": None, "merchant": None, "reason": "statement / due reminder"}),
    ("Rs 250 added to your Paytm wallet via UPI.",
     {"verdict": "credit", "amount": 250.0, "merchant": "Paytm Wallet", "reason": "wallet top-up confirmed"}),
]

_FENCE_RE = re.compile(r"^```(?:json)?\s*|\s*```$", re.MULTILINE)
_NUM_RE = re.compile(NUM)


@dataclass
class JudgeVerdict:
    verdict: str
    amount: Optional[float] = None
    merchant: Optional[str] = None
    reason: str = ""
    provider: str = ""


# Groq's free tier allows ~2,000 tokens a minute for this model, so its prompt carries only the examples
# that teach the hardest distinctions (indexes into FEW_SHOT: plan expiry, recharge receipt, cashback ad,
# cashback credited, future payment). The full set goes to providers without that limit.
COMPACT_SHOTS = (0, 1, 2, 3, 6)


def build_user_prompt(masked_text: str, sender: str = "", compact: bool = False) -> str:
    chosen = [FEW_SHOT[i] for i in COMPACT_SHOTS] if compact else FEW_SHOT
    shots = "\n".join(
        f"SMS: {msg}\nANSWER: {json.dumps(ans)}" for msg, ans in chosen
    )
    sender_line = f"Sender: {sender}\n" if sender else ""
    return f"Examples:\n{shots}\n\nNow classify this message.\n{sender_line}SMS: {masked_text}\nANSWER:"


def parse_and_validate(raw: str, original_text: str) -> Optional[JudgeVerdict]:
    """Turn model output into a verdict, rejecting anything malformed or unsupported by the text."""
    try:
        data = json.loads(_FENCE_RE.sub("", raw.strip()).strip())
    except (ValueError, TypeError):
        return None
    if not isinstance(data, dict):
        return None
    verdict = str(data.get("verdict", "")).strip().lower()
    if verdict not in VERDICTS:
        return None
    reason = str(data.get("reason") or "")[:120]
    if verdict == "not_transaction":
        return JudgeVerdict("not_transaction", reason=reason)

    try:
        amount = float(data.get("amount"))
    except (TypeError, ValueError):
        return JudgeVerdict("not_transaction", reason="llm_gave_no_amount")
    present = {round(float(m.group(1).replace(",", "")), 2) for m in _NUM_RE.finditer(original_text)}
    if round(amount, 2) not in present:
        return JudgeVerdict("not_transaction", reason="llm_amount_not_in_message")

    merchant = data.get("merchant")
    return JudgeVerdict(verdict, amount=amount, merchant=str(merchant).strip()[:90] if merchant else None, reason=reason)


class SmsJudge:
    """Asks an LLM about ambiguous messages. All failures degrade to 'no opinion' (None)."""

    OLLAMA_RETRY_SECONDS = 60

    def __init__(
        self,
        groq_key_override: Optional[str] = None,
        anthropic_key: Optional[str] = None,
        gemini_key: Optional[str] = None,
        ollama_url: Optional[str] = None,
        ollama_model: Optional[str] = None,
    ) -> None:
        self.groq_key = groq_key_override if groq_key_override is not None else groq_key()
        self.anthropic_key = anthropic_key if anthropic_key is not None else os.getenv("ANTHROPIC_API_KEY", "")
        self.anthropic_model = os.getenv("SMS_JUDGE_ANTHROPIC_MODEL", "claude-haiku-5-5")
        self.gemini_key = gemini_key if gemini_key is not None else os.getenv("GEMINI_API_KEY", "")
        self.gemini_model = os.getenv("SMS_JUDGE_GEMINI_MODEL", "gemini-2.5-flash")
        self.ollama_url = (ollama_url or os.getenv("OLLAMA_BASE_URL", "http://localhost:11434")).rstrip("/")
        self.ollama_model = ollama_model or os.getenv("OLLAMA_MODEL", "llama3.1")
        self._ollama_down_until = 0.0
        self._groq_down_until = 0.0

    # -- providers -------------------------------------------------------------

    GROQ_RETRY_SECONDS = 30

    def _call_groq(self, masked: str, sender: str) -> Optional[str]:
        if time.monotonic() < self._groq_down_until:
            return None
        try:
            # Small answer budget: the verdict is one short JSON object, and the limit counts what is requested
            return groq_complete(
                build_user_prompt(masked, sender, compact=True),
                system=SYSTEM_PROMPT, json_mode=True, timeout=20, max_tokens=500, api_key=self.groq_key,
            )
        except requests.RequestException as e:
            status = getattr(getattr(e, "response", None), "status_code", None)
            if status in (413, 429) or status is None:  # rate-limited or unreachable: rest briefly, let others answer
                self._groq_down_until = time.monotonic() + self.GROQ_RETRY_SECONDS
            raise

    def _call_anthropic(self, prompt: str) -> Optional[str]:
        resp = requests.post(
            "https://api.anthropic.com/v1/messages",
            headers={"x-api-key": self.anthropic_key, "anthropic-version": "2023-06-01", "content-type": "application/json"},
            json={
                "model": self.anthropic_model,
                "max_tokens": 200,
                "temperature": 0,
                "system": SYSTEM_PROMPT,
                "messages": [{"role": "user", "content": prompt}],
            },
            timeout=15,
        )
        resp.raise_for_status()
        return resp.json()["content"][0]["text"]

    def _call_gemini(self, prompt: str) -> Optional[str]:
        url = f"https://generativelanguage.googleapis.com/v1beta/models/{self.gemini_model}:generateContent"
        resp = requests.post(
            url,
            headers={"x-goog-api-key": self.gemini_key},
            json={
                "systemInstruction": {"parts": [{"text": SYSTEM_PROMPT}]},
                "contents": [{"parts": [{"text": prompt}]}],
                "generationConfig": {"temperature": 0.0, "responseMimeType": "application/json"},
            },
            timeout=15,
        )
        resp.raise_for_status()
        return resp.json()["candidates"][0]["content"]["parts"][0]["text"]

    def _call_ollama(self, prompt: str) -> Optional[str]:
        if time.monotonic() < self._ollama_down_until:
            return None
        try:
            resp = requests.post(
                f"{self.ollama_url}/api/generate",
                json={"model": self.ollama_model, "system": SYSTEM_PROMPT, "prompt": prompt, "stream": False,
                      "format": "json", "options": {"temperature": 0.0}},
                headers=ollama_headers(),
                timeout=20,
            )
            resp.raise_for_status()
            return resp.json().get("response", "")
        except requests.RequestException:
            self._ollama_down_until = time.monotonic() + self.OLLAMA_RETRY_SECONDS
            raise

    # -- public ----------------------------------------------------------------

    def judge(self, text: str, sender: str = "") -> Optional[JudgeVerdict]:
        """Classify one ambiguous SMS, or return None if no provider could answer."""
        masked = mask_for_llm(text)
        prompt = build_user_prompt(masked, sender)
        providers: list[tuple[str, Any]] = []
        if self.groq_key:
            providers.append(("groq", lambda _prompt: self._call_groq(masked, sender)))
        if self.anthropic_key:
            providers.append(("anthropic", self._call_anthropic))
        if self.gemini_key:
            providers.append(("gemini", self._call_gemini))
        providers.append(("ollama", self._call_ollama))

        for name, call in providers:
            try:
                raw = call(prompt)
            except Exception as e:  # network, quota, bad key: fall through to the next provider
                logger.debug("SMS judge provider %s unavailable: %s", name, e)
                continue
            if not raw:
                continue
            verdict = parse_and_validate(raw, text)
            if verdict:
                verdict.provider = name
                return verdict
            logger.debug("SMS judge provider %s returned unusable output", name)
        return None
