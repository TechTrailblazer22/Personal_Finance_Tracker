"""Local LLM fallback parser powered by Ollama.

When no regex or template parser matches an email, this module sends ONLY
the cleaned email text to a local Ollama model (e.g. llama3.1, qwen2.5),
requests strict JSON in the standard transaction schema, and validates it with Pydantic.
Records returned here are always tagged with confidence="low".
"""

from __future__ import annotations

import json
import logging
import os
import re
from typing import TYPE_CHECKING, Any, Optional

from dotenv import load_dotenv
from pydantic import ValidationError
import requests

from src.groq_client import groq_complete, groq_enabled
from src.models import TransactionRecord

if TYPE_CHECKING:
    from src.gmail_client import EmailMessage

load_dotenv()
logger = logging.getLogger("finance_tracker.llm_fallback")

DEFAULT_OLLAMA_URL = os.getenv("OLLAMA_BASE_URL", "http://localhost:11434")
DEFAULT_OLLAMA_MODEL = os.getenv("OLLAMA_MODEL", "llama3.1")


def ollama_headers() -> dict[str, str]:
    """Auth header for a hosted Ollama (Ollama Cloud, or a server behind a key). A local Ollama needs none.

    Set OLLAMA_API_KEY and point OLLAMA_BASE_URL at the hosted endpoint. Read on every call so a changed
    key takes effect without a restart.
    """
    key = os.getenv("OLLAMA_API_KEY", "").strip()
    return {"Authorization": f"Bearer {key}"} if key else {}


class OllamaFallbackParser:
    """Local LLM fallback extractor using Ollama."""

    def __init__(
        self,
        base_url: Optional[str] = None,
        model: Optional[str] = None,
        timeout_seconds: int = 45,
    ) -> None:
        """Initialize Ollama connection parameters.

        Args:
            base_url: Ollama HTTP endpoint (default http://localhost:11434).
            model: Ollama model name (e.g. llama3.1, qwen2.5).
            timeout_seconds: Timeout for model inference.
        """
        self.base_url = (base_url or DEFAULT_OLLAMA_URL).rstrip("/")
        self.model = model or DEFAULT_OLLAMA_MODEL
        self.timeout_seconds = timeout_seconds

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

    @property
    def provider_name(self) -> str:
        return "groq" if groq_enabled() else "ollama"

    def is_available(self) -> bool:
        """Whether a model can be asked: Groq is configured, or the Ollama daemon answers."""
        if groq_enabled():
            return True
        try:
            resp = requests.get(f"{self.base_url}/api/tags", headers=ollama_headers(), timeout=3.0)
            return resp.status_code == 200
        except Exception:
            return False

    def parse(self, email: EmailMessage) -> Optional[TransactionRecord]:
        """Extract transaction from cleaned email text using local LLM.

        PRIVACY GUARANTEE: Only the cleaned plain text body and subject
        are sent to the local model. No sender addresses or credentials are sent.

        Args:
            email: Fetched EmailMessage.

        Returns:
            Validated TransactionRecord with confidence="low", or None if not financial/failed.
        """
        cleaned_text = (email.body_text or "").strip()
        if not cleaned_text:
            return None

        # Truncate to reasonable context window to ensure fast local inference
        body_snippet = cleaned_text[:3500]

        prompt = (
            "You are a strict financial data extraction assistant. "
            "Analyze this email snippet and extract the transaction information.\n\n"
            "If this email is NOT an actual transaction alert, bill, or investment (e.g. it is marketing, "
            "a promotional offer, newsletter, terms update, or greeting), output ONLY: {\"is_financial\": false}\n\n"
            "If it IS a financial alert, output ONLY valid JSON matching this schema:\n"
            "{\n"
            '  "is_financial": true,\n'
            '  "date": "YYYY-MM-DD",\n'
            '  "amount": 1250.00,\n'
            '  "currency": "INR",\n'
            '  "type": "debit" | "credit" | "investment" | "bill",\n'
            '  "merchant": "Merchant or Payee or Bank Name",\n'
            '  "account_last4": "1234" (or null if not mentioned),\n'
            '  "category": "Food" | "Groceries" | "Travel" | "Shopping" | "Bills" | "Rent" | "Entertainment" | "Investments" | "Subscriptions" | "Other"\n'
            "}\n\n"
            f"Subject: {email.subject}\n"
            f"Content:\n{body_snippet}\n\n"
            "Respond strictly with the raw JSON object and nothing else."
        )

        logger.info(
            "Invoking Ollama model '%s' fallback for email id=%s...",
            self.model,
            email.id,
        )

        try:
            raw_response_text = self.generate(prompt, json_mode=True, timeout=self.timeout_seconds)
            if not raw_response_text:
                return None

            return self._parse_and_validate_response(raw_response_text, email)

        except requests.exceptions.ConnectionError:
            logger.warning(
                "Ollama daemon unreachable at %s. Skipping LLM fallback.",
                self.base_url,
            )
            return None
        except requests.exceptions.Timeout:
            logger.warning("Ollama inference timed out after %ds", self.timeout_seconds)
            return None
        except Exception as e:
            logger.error("Error during Ollama fallback execution: %s", e)
            return None

    def _parse_and_validate_response(
        self,
        raw_json_str: str,
        email: EmailMessage,
    ) -> Optional[TransactionRecord]:
        """Parse raw LLM JSON string and validate against Pydantic schema."""
        try:
            # Strip markdown code blocks if the LLM outputted ```json ... ```
            clean_str = re.sub(r"^```(?:json)?\s*", "", raw_json_str, flags=re.MULTILINE)
            clean_str = re.sub(r"\s*```$", "", clean_str, flags=re.MULTILINE).strip()

            parsed_dict = json.loads(clean_str)

            # Check if model classified as non-financial
            if not parsed_dict.get("is_financial", True):
                logger.debug("Ollama determined email id=%s is non-financial", email.id)
                return None

            raw_amount = parsed_dict.get("amount")
            if raw_amount is None or float(raw_amount) <= 0:
                return None

            # Build record with confidence="low" as mandated
            record = TransactionRecord(
                date=str(parsed_dict.get("date") or email.date_iso[:10]),
                amount=float(raw_amount),
                currency=str(parsed_dict.get("currency", "INR")),
                type=str(parsed_dict.get("type", "debit")).lower(),  # type: ignore[arg-type]
                merchant=str(parsed_dict.get("merchant", "Unknown Merchant")),
                account_last4=parsed_dict.get("account_last4"),
                category=str(parsed_dict.get("category", "Other")),
                source_email_id=email.id,
                confidence="low",
                extra_details={
                    "parser": "OllamaFallbackParser",
                    "model": self.model,
                },
            )
            logger.info(
                "Ollama fallback successfully parsed email id=%s -> %s ₹%.2f (%s) [confidence=low]",
                email.id,
                record.type.upper(),
                record.amount,
                record.merchant,
            )
            return record

        except (json.JSONDecodeError, ValidationError, ValueError) as err:
            logger.warning("Failed to validate Ollama response against schema: %s", err)
            return None

    def parse_notification(
        self,
        package_name: str,
        title: str,
        text: str,
        posted_at_iso: str,
        notification_hash: str,
    ) -> Optional[TransactionRecord]:
        """Extract transaction from Android notification text using local LLM fallback.

        Returns TransactionRecord with confidence='low' and source='notification'.
        """
        combined_text = f"Title: {title.strip()}\nBody: {text.strip()}".strip()
        if not combined_text:
            return None

        prompt = (
            "You are a strict financial data extraction assistant. "
            "Analyze this Android payment notification and extract the transaction information.\n\n"
            "If this notification is NOT an actual debit/credit/investment/bill payment alert "
            "(e.g. it is marketing, an offer, reward scratch card, payment request, or login OTP), "
            "output ONLY: {\"is_financial\": false}\n\n"
            "If it IS a financial payment alert, output ONLY valid JSON matching this schema:\n"
            "{\n"
            '  "is_financial": true,\n'
            '  "date": "YYYY-MM-DD",\n'
            '  "amount": 1250.00,\n'
            '  "currency": "INR",\n'
            '  "type": "debit" | "credit" | "investment" | "bill",\n'
            '  "merchant": "Merchant or Payee or Bank Name",\n'
            '  "account_last4": "1234" (or null if not mentioned),\n'
            '  "category": "Food" | "Groceries" | "Travel" | "Shopping" | "Bills" | "Rent" | "Entertainment" | "Investments" | "Subscriptions" | "Other"\n'
            "}\n\n"
            f"Package: {package_name}\n"
            f"{combined_text}\n"
            f"Posted Date: {posted_at_iso[:10]}\n\n"
            "Respond strictly with the raw JSON object and nothing else."
        )

        try:
            raw_response_text = self.generate(prompt, json_mode=True, timeout=self.timeout_seconds)
            if not raw_response_text:
                return None

            clean_str = re.sub(r"^```(?:json)?\s*", "", raw_response_text, flags=re.MULTILINE)
            clean_str = re.sub(r"\s*```$", "", clean_str, flags=re.MULTILINE).strip()
            parsed_dict = json.loads(clean_str)

            if not parsed_dict.get("is_financial", True):
                return None

            raw_amount = parsed_dict.get("amount")
            if raw_amount is None or float(raw_amount) <= 0:
                return None

            record = TransactionRecord(
                date=str(parsed_dict.get("date") or posted_at_iso[:10]),
                amount=float(raw_amount),
                currency=str(parsed_dict.get("currency", "INR")),
                type=str(parsed_dict.get("type", "debit")).lower(),  # type: ignore[arg-type]
                merchant=str(parsed_dict.get("merchant", "Unknown Merchant")),
                account_last4=parsed_dict.get("account_last4"),
                category=str(parsed_dict.get("category", "Other")),
                source="notification",
                notification_hash=notification_hash,
                confidence="low",
                extra_details={
                    "parser": "OllamaFallbackNotificationParser",
                    "model": self.model,
                    "package_name": package_name,
                },
            )
            return record

        except Exception as e:
            logger.warning("Ollama fallback notification extraction failed: %s", e)
            return None
