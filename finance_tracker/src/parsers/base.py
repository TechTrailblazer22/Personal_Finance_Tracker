"""Base class and interface for modular financial email parsers.

================================================================================
HOW TO ADD A NEW PARSER:
================================================================================
To add support for a new bank, broker, or custom email template:

1. Create a new file in `src/parsers/` (e.g. `src/parsers/zerodha_broker.py`).
2. Subclass `BaseParser` and implement the two required methods:
   - `can_parse(self, email: EmailMessage) -> bool`:
       Inspect sender email, domain, or subject keywords to quickly determine
       if this parser should handle the email.
   - `parse(self, email: EmailMessage) -> Optional[TransactionRecord]`:
       Extract the required fields using regex or DOM traversal:
       - date: Transaction date in ISO 'YYYY-MM-DD'
       - amount: Float transaction amount
       - currency: Currency symbol/code (default 'INR')
       - type: 'debit' | 'credit' | 'investment' | 'bill'
       - merchant: Merchant or institution name
       - account_last4: Masked account/card last 4 digits
       - category: Assigned category (or None to let Categorizer handle it)
       - source_email_id: email.id
       - confidence: 'high' | 'medium' | 'low'
3. Register your new parser class in `src/parsers/registry.py`:
   - Import your parser class.
   - Add it to `DEFAULT_PARSER_CLASSES` in `ParserRegistry`.
================================================================================
"""

from __future__ import annotations

from abc import ABC, abstractmethod
from datetime import datetime, timezone
import logging
import re
from typing import TYPE_CHECKING, Optional

if TYPE_CHECKING:
    from src.gmail_client import EmailMessage
    from src.models import TransactionRecord

logger = logging.getLogger("finance_tracker.parsers.base")


class BaseParser(ABC):
    """Abstract base class for email template parsers."""

    name: str = "BaseParser"
    description: str = "Base abstract parser for financial emails"

    @abstractmethod
    def can_parse(self, email: EmailMessage) -> bool:
        """Check whether this parser handles the given email.

        Args:
            email: Fetched EmailMessage instance.

        Returns:
            True if this parser can handle the email, False otherwise.
        """
        raise NotImplementedError

    @abstractmethod
    def parse(self, email: EmailMessage) -> Optional[TransactionRecord]:
        """Extract financial transaction data from the email.

        Args:
            email: Fetched EmailMessage instance.

        Returns:
            Populated TransactionRecord if parsing succeeds, None otherwise.
        """
        raise NotImplementedError

    # --------------------------------------------------------------------------
    # Utility extraction helpers available to all subclasses
    # --------------------------------------------------------------------------

    @staticmethod
    def clean_amount(raw_amount: str) -> Optional[float]:
        """Convert a regex-matched amount string like '1,450.00' to a float."""
        if not raw_amount:
            return None
        try:
            cleaned = raw_amount.replace(",", "").replace(" ", "").strip()
            val = float(cleaned)
            return val if val > 0 else None
        except ValueError:
            return None

    @staticmethod
    def extract_masked_account(text: str) -> Optional[str]:
        """Extract masked account or card number (last 4 digits)."""
        # Patterns like A/C XX1234, Account ending with 1234, Card ending in 1234, **1234
        patterns = [
            r"(?:a/c|acct|account|card)\s*(?:no\.?|ending)?\s*(?:with|in)?\s*[\*xX]*(\d{4})\b",
            r"[\*xX]{2,}\s*(\d{4})\b",
            r"(?:ending\s+with|ending\s+in)\s+(\d{4})\b",
        ]
        for pattern in patterns:
            match = re.search(pattern, text, re.IGNORECASE)
            if match:
                return match.group(1)
        return None

    @staticmethod
    def extract_date(text: str, fallback_iso: str) -> str:
        """Extract transaction date from text, falling back to email delivery date."""
        # Common Indian date formats: DD-MM-YYYY, DD/MM/YYYY, DD-Mon-YYYY (e.g. 10-Oct-2026)
        date_patterns = [
            (r"\b(\d{1,2})[-/](\d{1,2})[-/](\d{4})\b", "%d-%m-%Y"),
            (r"\b(\d{1,2})-(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*-(\d{2,4})\b", None),
            (r"\b(\d{1,2})\s+(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\s+(\d{2,4})\b", None),
        ]

        # 1. Mon DD YYYY / DD Mon YYYY
        month_map = {
            "jan": "01", "feb": "02", "mar": "03", "apr": "04", "may": "05", "jun": "06",
            "jul": "07", "aug": "08", "sep": "09", "oct": "10", "nov": "11", "dec": "12",
        }

        for pattern, _ in date_patterns[1:]:
            m = re.search(pattern, text, re.IGNORECASE)
            if m:
                day = m.group(1).zfill(2)
                mon = month_map.get(m.group(2).lower()[:3], "01")
                year = m.group(3)
                if len(year) == 2:
                    year = f"20{year}"
                return f"{year}-{mon}-{day}"

        # 2. DD-MM-YYYY or DD/MM/YYYY
        m_num = re.search(date_patterns[0][0], text)
        if m_num:
            day, month, year = m_num.group(1).zfill(2), m_num.group(2).zfill(2), m_num.group(3)
            # Ensure month <= 12
            if int(month) <= 12 and int(day) <= 31:
                return f"{year}-{month}-{day}"

        # Fallback to email ISO date
        if fallback_iso:
            return fallback_iso[:10]
        return datetime.now(timezone.utc).strftime("%Y-%m-%d")
