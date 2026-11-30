"""Base notification parser and extensible developer guidelines.

================================================================================
HOW TO ADD A NEW NOTIFICATION APP PARSER (e.g. CRED, BHIM, Amazon Pay, etc.):
================================================================================
1. Create a new module in `src/parsers/notifications/<app_name>.py`.
2. Define a class inheriting from `BaseNotificationParser`:
       class MyNewAppParser(BaseNotificationParser):
           PACKAGE_NAMES = {"com.example.paymentapp"}
           def can_handle(self, package_name: str) -> bool:
               return package_name in self.PACKAGE_NAMES
           def parse(
               self,
               package_name: str,
               title: str,
               text: str,
               posted_at_ms: int,
               notification_hash: str,
           ) -> Optional[TransactionRecord]:
               # Use self.clean_amount(), self.extract_account_last4(), etc.
               # Return TransactionRecord(..., source="notification", confidence="high")
3. Register the parser instance in `NotificationParserRegistry` in `registry.py`:
       self.register_parser(MyNewAppParser())
4. Ensure the package name is listed under `apps` in `config/notification_apps.yaml`.
5. Add unit test samples in `tests/test_notifications.py`.
================================================================================
"""

from __future__ import annotations

from abc import ABC, abstractmethod
from datetime import datetime, timedelta, timezone
import logging
import re
from typing import Any, Optional

from src.models import TransactionRecord

logger = logging.getLogger("finance_tracker.parsers.notifications")


_IST = timezone(timedelta(hours=5, minutes=30))

class BaseNotificationParser(ABC):
    """Abstract base class for all Android financial notification parsers."""

    @abstractmethod
    def can_handle(self, package_name: str) -> bool:
        """Return True if this parser supports the given Android package name."""
        pass

    @abstractmethod
    def parse(
        self,
        package_name: str,
        title: str,
        text: str,
        posted_at_ms: int,
        notification_hash: str,
    ) -> Optional[TransactionRecord]:
        """Extract a structured TransactionRecord from the notification payload.

        Args:
            package_name: Android package name.
            title: Notification title.
            text: Notification body / big_text.
            posted_at_ms: Notification post epoch timestamp in milliseconds.
            notification_hash: SHA-256 idempotency hash.

        Returns:
            Validated TransactionRecord with source="notification", or None if not matched.
        """
        pass

    # --------------------------------------------------------------------------
    # Common Extraction Utilities for Parsers
    # --------------------------------------------------------------------------

    @staticmethod
    def epoch_ms_to_iso(epoch_ms: int) -> str:
        """Convert an epoch millisecond timestamp to 'YYYY-MM-DDTHH:MM:SS' in Indian time.

        Every stored date is a calendar day in India, so a payment at 12:30 a.m. on the 1st belongs to the
        1st. (It used to be stored in UTC, which put it on the last day of the previous month.)
        """
        if not epoch_ms or epoch_ms <= 0:
            return datetime.now(_IST).strftime("%Y-%m-%dT%H:%M:%S")
        dt = datetime.fromtimestamp(epoch_ms / 1000.0, tz=_IST)
        return dt.strftime("%Y-%m-%dT%H:%M:%S")

    @staticmethod
    def clean_amount(text: str) -> Optional[float]:
        """Extract rupee amount from currency formatted strings (₹, Rs, INR)."""
        # Patterns like ₹ 1,450.50 | Rs. 450 | INR 25,000 | Rs 500.00
        patterns = [
            r"(?:₹|rs\.?|inr)\s*([\d,]+(?:\.\d{1,2})?)",
            r"([\d,]+(?:\.\d{1,2})?)\s*(?:₹|rs\.?|inr)",
        ]
        for pat in patterns:
            match = re.search(pat, text, re.IGNORECASE)
            if match:
                raw_val = match.group(1).replace(",", "")
                try:
                    val = float(raw_val)
                    if val > 0:
                        return val
                except ValueError:
                    continue
        return None

    @staticmethod
    def extract_account_last4(text: str) -> Optional[str]:
        """Extract masked 4-digit bank account or credit card number."""
        patterns = [
            r"(?:a/c|acct|account|card)\s*(?:ending|no\.?|is)?\s*[:\s]*[*X]*(\d{4})\b",
            r"[*X]{2,}(\d{4})\b",
            r"\b(?:ending\s+in|ending)\s+(\d{4})\b",
        ]
        for pat in patterns:
            match = re.search(pat, text, re.IGNORECASE)
            if match:
                return match.group(1)
        return None

    @staticmethod
    def extract_upi_ref(text: str) -> Optional[str]:
        """Extract UPI transaction reference / UTR number if present."""
        patterns = [
            r"(?:upi\s*ref(?:erence)?(?:\s*no\.?)?|txn\s*id|utr|rrn)[:\s]+([0-9a-zA-Z]+)",
            r"(?:ref\s*no\.?|order\s*id)[:\s]+([0-9a-zA-Z]+)",
        ]
        for pat in patterns:
            match = re.search(pat, text, re.IGNORECASE)
            if match:
                return match.group(1)
        return None
