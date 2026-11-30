"""LLM fallback parser for emails and notifications that no regex or template parser matched.

The model is Groq when GROQ_API_KEY is set, otherwise Ollama (local, or hosted with OLLAMA_API_KEY).
Only the cleaned subject / body text is sent. When the model runs off this machine (Groq, hosted Ollama,
or an Ollama on another host) that text is masked first: email addresses, phone numbers, URLs, account digits
and long ids are replaced by placeholders. A local Ollama receives the text as is.

The model's answer is never trusted blindly: the amount must literally appear in the text it was shown, the
type and category must be known values, and the date must be a real date. Records returned here are always
tagged with confidence="low".
"""

from __future__ import annotations

from datetime import date as _date
import json
import logging
import math
import os
import re
from typing import TYPE_CHECKING, Any, Optional
from urllib.parse import urlparse

from dotenv import load_dotenv
from pydantic import ValidationError
import requests

from src.categorizer import VALID_CATEGORIES
from src.groq_client import groq_complete, groq_cooling_down, groq_enabled, groq_model
from src.models import TransactionRecord
from src.parsers.sms_rules import amount_appears_in, mask_for_llm

if TYPE_CHECKING:
    from src.gmail_client import EmailMessage

load_dotenv()
logger = logging.getLogger("finance_tracker.llm_fallback")

DEFAULT_OLLAMA_URL = os.getenv("OLLAMA_BASE_URL", "http://localhost:11434")
DEFAULT_OLLAMA_MODEL = os.getenv("OLLAMA_MODEL", "llama3.1")

_TYPES = ("debit", "credit", "investment", "bill")
_CATEGORY_BY_LOWER = {c.lower(): c for c in VALID_CATEGORIES}
_LOCAL_HOSTS = {"localhost", "127.0.0.1", "::1", "0.0.0.0"}
_FENCE_START = re.compile(r"^```(?:json)?\s*", re.MULTILINE)
_FENCE_END = re.compile(r"\s*```$", re.MULTILINE)


def ollama_headers() -> dict[str, str]:
    """Auth header for a hosted Ollama (Ollama Cloud, or a server behind a key). A local Ollama needs none.

    Set OLLAMA_API_KEY and point OLLAMA_BASE_URL at the hosted endpoint. Read on every call so a changed
    key takes effect without a restart.
    """
    key = os.getenv("OLLAMA_API_KEY", "").strip()
    return {"Authorization": f"Bearer {key}"} if key else {}


def _extraction_prompt(kind: str, not_financial_examples: str, details: str) -> str:
    return (
        "You are a strict financial data extraction assistant. "
        f"Analyze this {kind} and extract the transaction information.\n\n"
        f"If this {kind} is NOT an actual debit/credit/investment/bill payment alert "
        f"(e.g. {not_financial_examples}), output ONLY: {{\"is_financial\": false}}\n\n"
        "If it IS a financial alert, output ONLY valid JSON matching this schema:\n"
        "{\n"
        '  "is_financial": true,\n'
        '  "date": "YYYY-MM-DD",\n'
        '  "amount": 1250.00,\n'
        '  "currency": "INR",\n'
        '  "type": "debit" | "credit" | "investment" | "bill",\n'
        '  "merchant": "Merchant or Payee or Bank Name",\n'
        '  "account_last4": "1234" (or null if not mentioned),\n'
        f'  "category": {" | ".join(chr(34) + c + chr(34) for c in VALID_CATEGORIES)}\n'
        "}\n\n"
        "The amount must be written in the text below; never guess or compute one.\n\n"
        f"{details}\n\n"
        "Respond strictly with the raw JSON object and nothing else."
    )


class LlmFallbackParser:
    """LLM fallback extractor: Groq when configured, otherwise Ollama."""

    def __init__(
        self,
        base_url: Optional[str] = None,
        model: Optional[str] = None,
        timeout_seconds: int = 45,
    ) -> None:
        """Initialize connection parameters.

        Args:
            base_url: Ollama HTTP endpoint (default http://localhost:11434).
            model: Ollama model name (e.g. llama3.1, qwen2.5). Groq's model comes from GROQ_MODEL.
            timeout_seconds: Timeout for model inference.
        """
        self.base_url = (base_url or DEFAULT_OLLAMA_URL).rstrip("/")
        self.model = model or DEFAULT_OLLAMA_MODEL
        self.timeout_seconds = timeout_seconds

    # -- provider --------------------------------------------------------------

    @property
    def provider_name(self) -> str:
        return "groq" if groq_enabled() else "ollama"

    @property
    def active_model(self) -> str:
        """The model that answers right now."""
        return groq_model() if groq_enabled() else self.model

    @property
    def sends_off_machine(self) -> bool:
        """Whether prompts leave this machine (Groq, a hosted Ollama, or an Ollama on another host)."""
        if groq_enabled() or ollama_headers():
            return True
        return (urlparse(self.base_url).hostname or "localhost").lower() not in _LOCAL_HOSTS

    def _outgoing(self, text: str) -> str:
        """Text as it goes to the model: masked when the model is not on this machine."""
        return mask_for_llm(text) if self.sends_off_machine else text

    def generate(self, prompt: str, *, json_mode: bool = False, timeout: Optional[float] = None) -> Optional[str]:
        """Answer one prompt with the configured model: Groq when GROQ_API_KEY is set, else Ollama.

        Returns the text, or None if the model gave none. Network failures raise requests exceptions,
        which every caller already handles.
        """
        wait = timeout or self.timeout_seconds
        if groq_enabled():
            return groq_complete(prompt, json_mode=json_mode, timeout=wait)

        payload: dict[str, Any] = {"model": self.model, "prompt": prompt, "stream": False}
        if json_mode:
            payload["format"] = "json"
            payload["options"] = {"temperature": 0.0}
        resp = requests.post(f"{self.base_url}/api/generate", json=payload, headers=ollama_headers(), timeout=wait)
        if resp.status_code != 200:
            logger.warning("Ollama request failed with HTTP %d", resp.status_code)
            return None
        text = (resp.json().get("response") or "").strip()
        return text or None

    def is_available(self) -> bool:
        """Whether a model can be asked: Groq is configured and not resting, or the Ollama daemon answers."""
        if groq_enabled():
            return not groq_cooling_down()
        try:
            resp = requests.get(f"{self.base_url}/api/tags", headers=ollama_headers(), timeout=3.0)
            return resp.status_code == 200
        except Exception:
            return False

    # -- extraction ------------------------------------------------------------

    def parse(self, email: EmailMessage) -> Optional[TransactionRecord]:
        """Extract a transaction from the cleaned text of an email.

        PRIVACY: only the subject and cleaned plain-text body are sent (no sender address or credentials),
        masked first when the model runs off this machine.

        Returns:
            Validated TransactionRecord with confidence="low", or None if not financial/failed.
        """
        cleaned_text = (email.body_text or "").strip()
        if not cleaned_text:
            return None

        # Truncate to reasonable context window to ensure fast inference
        subject = (email.subject or "").strip()
        body_snippet = cleaned_text[:3500]
        prompt = _extraction_prompt(
            "email snippet",
            "it is marketing, a promotional offer, newsletter, terms update, or greeting",
            f"Subject: {self._outgoing(subject)}\nContent:\n{self._outgoing(body_snippet)}",
        )

        logger.info("Invoking %s model '%s' fallback for email id=%s...", self.provider_name, self.active_model, email.id)

        try:
            raw_response_text = self.generate(prompt, json_mode=True, timeout=self.timeout_seconds)
            if not raw_response_text:
                return None
            return self._parse_and_validate_response(raw_response_text, email)
        except requests.exceptions.ConnectionError:
            logger.warning("%s unreachable or resting. Skipping LLM fallback.", self.provider_name)
            return None
        except requests.exceptions.Timeout:
            logger.warning("%s inference timed out after %ds", self.provider_name, self.timeout_seconds)
            return None
        except Exception as e:
            logger.error("Error during %s fallback execution: %s", self.provider_name, type(e).__name__)
            return None

    def _parse_and_validate_response(
        self,
        raw_json_str: str,
        email: EmailMessage,
    ) -> Optional[TransactionRecord]:
        """Parse the model's JSON for an email and validate it against the text it was shown."""
        source_text = f"{email.subject or ''}\n{(email.body_text or '').strip()[:3500]}"
        fields = self._validated_fields(raw_json_str, source_text, str(email.date_iso)[:10])
        if fields is None:
            return None
        try:
            record = TransactionRecord(
                **fields,
                source_email_id=email.id,
                confidence="low",
                extra_details={"parser": "LlmFallbackParser", "provider": self.provider_name, "model": self.active_model},
            )
        except ValidationError as err:
            logger.warning("LLM response failed schema validation: %s", err.error_count())
            return None
        logger.info(
            "LLM fallback parsed email id=%s -> %s ₹%.2f (%s) [confidence=low]",
            email.id, record.type.upper(), record.amount, record.merchant,
        )
        return record

    def parse_notification(
        self,
        package_name: str,
        title: str,
        text: str,
        posted_at_iso: str,
        notification_hash: str,
    ) -> Optional[TransactionRecord]:
        """Extract a transaction from Android notification text.

        Returns TransactionRecord with confidence='low' and source='notification'.
        """
        title, text = (title or "").strip(), (text or "").strip()
        if not (title or text):
            return None

        prompt = _extraction_prompt(
            "Android payment notification",
            "it is marketing, an offer, reward scratch card, payment request, or login OTP",
            f"Package: {package_name}\nTitle: {self._outgoing(title)}\nBody: {self._outgoing(text)}\n"
            f"Posted Date: {posted_at_iso[:10]}",
        )

        try:
            raw_response_text = self.generate(prompt, json_mode=True, timeout=self.timeout_seconds)
            if not raw_response_text:
                return None
            fields = self._validated_fields(raw_response_text, f"{title}\n{text}", posted_at_iso[:10])
            if fields is None:
                return None
            return TransactionRecord(
                **fields,
                source="notification",
                notification_hash=notification_hash,
                confidence="low",
                extra_details={
                    "parser": "LlmFallbackNotificationParser",
                    "provider": self.provider_name,
                    "model": self.active_model,
                    "package_name": package_name,
                },
            )
        except Exception as e:
            logger.warning("LLM fallback notification extraction failed: %s", type(e).__name__)
            return None

    @staticmethod
    def _validated_fields(raw: str, source_text: str, fallback_date: str) -> Optional[dict[str, Any]]:
        """Turn model output into TransactionRecord fields, or None when it is not a trustworthy transaction.

        The amount has to be written in [source_text]; type and category must be known values (an unknown
        category becomes "Other"); the date has to be a real date (else [fallback_date] is used).
        """
        try:
            data = json.loads(_FENCE_END.sub("", _FENCE_START.sub("", raw)).strip())
        except (ValueError, TypeError):
            logger.warning("LLM response was not valid JSON")
            return None
        if not isinstance(data, dict) or not data.get("is_financial", True):
            return None

        try:
            amount = float(str(data.get("amount")).replace(",", "").replace("₹", "").strip())
        except (TypeError, ValueError):
            return None
        if not math.isfinite(amount) or amount <= 0:
            return None
        if not amount_appears_in(source_text, amount):
            logger.info("LLM amount is not in the message; dropped")
            return None

        txn_type = str(data.get("type") or "").strip().lower()
        if txn_type not in _TYPES:
            return None

        try:
            day = _date.fromisoformat(str(data.get("date") or "").strip()[:10]).isoformat()
        except ValueError:
            day = fallback_date

        merchant = data.get("merchant")
        merchant = str(merchant).strip()[:90] if merchant else ""
        currency = str(data.get("currency") or "").strip().upper()

        return {
            "date": day,
            "amount": amount,
            "currency": currency if re.fullmatch(r"[A-Z]{3}", currency) else "INR",
            "type": txn_type,
            "merchant": merchant or "Unknown Merchant",
            "account_last4": str(data["account_last4"]) if data.get("account_last4") else None,
            "category": _CATEGORY_BY_LOWER.get(str(data.get("category") or "").strip().lower(), "Other"),
        }


# The class began as an Ollama-only parser; the old name stays importable
OllamaFallbackParser = LlmFallbackParser
