"""Generic parser for Indian bank debit and credit email alerts.

Handles HDFC Bank, SBI, ICICI Bank, Axis Bank, Kotak Mahindra, IDFC FIRST,
Punjab National Bank, Bank of Baroda, and similar core banking alerts.
"""

from __future__ import annotations

import logging
import re
from typing import TYPE_CHECKING, Optional

from src.models import TransactionRecord
from src.parsers.base import BaseParser

if TYPE_CHECKING:
    from src.gmail_client import EmailMessage

logger = logging.getLogger("finance_tracker.parsers.generic_bank")


class GenericBankParser(BaseParser):
    """Parses standard bank transaction alerts (both debits and credits)."""

    name = "GenericBankParser"
    description = "Parses core bank debit and credit transaction notification emails"

    BANK_DOMAINS = {
        "hdfcbank.net",
        "hdfcbank.com",
        "sbi.co.in",
        "icicibank.com",
        "axisbank.com",
        "kotak.com",
        "idfcfirstbank.com",
        "indusind.com",
        "pnb.co.in",
        "bankofbaroda.co.in",
    }

    # Debit indicator regex
    DEBIT_REGEX = re.compile(
        r"(?:debited\s+(?:with|by|for)?|has\s+been\s+debited|withdrawn|spent|paid)\s*"
        r"(?:INR|Rs\.?|₹)?\s*([0-9,]+\.?[0-9]*)",
        re.IGNORECASE,
    )

    # Credit indicator regex
    CREDIT_REGEX = re.compile(
        r"(?:credited\s+(?:with|by|for)?|has\s+been\s+credited|deposited|received)\s*"
        r"(?:INR|Rs\.?|₹)?\s*([0-9,]+\.?[0-9]*)",
        re.IGNORECASE,
    )

    # Secondary amount patterns: e.g. "INR 1,450.00 has been debited"
    PREFIX_AMOUNT_REGEX = re.compile(
        r"(?:INR|Rs\.?|₹)\s*([0-9,]+\.?[0-9]*)\s*(?:has\s+been\s+|is\s+)?(debited|credited)",
        re.IGNORECASE,
    )

    def can_parse(self, email: EmailMessage) -> bool:
        """Check if email originates from a supported bank or contains bank alert keywords."""
        sender = (email.sender_email or "").lower()
        domain = sender.split("@")[-1] if "@" in sender else ""

        # Check domain match
        if any(b_dom in domain for b_dom in self.BANK_DOMAINS):
            return True

        # Check banking keywords in subject
        subject_lower = (email.subject or "").lower()
        if any(term in subject_lower for term in ("debited", "credited", "acct", "a/c", "alert:")):
            return True

        return False

    def parse(self, email: EmailMessage) -> Optional[TransactionRecord]:
        """Extract transaction details from bank alert email."""
        text = email.body_text or ""
        subject = email.subject or ""
        combined_text = f"{subject}\n{text}"

        txn_type: Optional[str] = None
        amount: Optional[float] = None

        # 1. Look for Prefix Amount pattern (e.g. "INR 500 has been debited")
        prefix_match = self.PREFIX_AMOUNT_REGEX.search(combined_text)
        if prefix_match:
            raw_amt = prefix_match.group(1)
            action = prefix_match.group(2).lower()
            amount = self.clean_amount(raw_amt)
            txn_type = "debit" if "debit" in action else "credit"

        # 2. Look for Debit pattern (e.g. "debited with Rs 1,450.00")
        if not amount:
            debit_match = self.DEBIT_REGEX.search(combined_text)
            if debit_match:
                amount = self.clean_amount(debit_match.group(1))
                if amount:
                    txn_type = "debit"

        # 3. Look for Credit pattern (e.g. "credited with Rs 25,000.00")
        if not amount:
            credit_match = self.CREDIT_REGEX.search(combined_text)
            if credit_match:
                amount = self.clean_amount(credit_match.group(1))
                if amount:
                    txn_type = "credit"

        if not amount or not txn_type:
            logger.debug("GenericBankParser: Could not match amount or type in email id=%s", email.id)
            return None

        # 4. Extract Account Number (last 4 digits)
        account_last4 = self.extract_masked_account(combined_text)

        # 5. Extract Merchant / Beneficiary / Payee
        merchant = self._extract_merchant(combined_text, email.sender_name)

        # 6. Extract Date
        txn_date = self.extract_date(combined_text, fallback_iso=email.date_iso)

        return TransactionRecord(
            date=txn_date,
            amount=amount,
            currency="INR",
            type=txn_type,  # type: ignore[arg-type]
            merchant=merchant,
            account_last4=account_last4,
            category="Other",  # Will be enriched by Categorizer
            source_email_id=email.id,
            confidence="high",
            extra_details={
                "parser": self.name,
                "subject": email.subject,
                "sender": email.sender_name or email.sender_email,
            },
        )

    def _extract_merchant(self, text: str, default_bank_name: str) -> str:
        """Extract payee or merchant name from transaction alert text."""
        # Patterns like: "at SWIGGY BANGALORE", "to VIJAY", "info: SWIGGY", "towards BILL"
        patterns = [
            r"\b(?:at|to|towards|info[:\s]|vpa[:\s]|merchant[:\s])\s+([A-Za-z0-9\s\.\&\*\@\-\_]{3,35}?)(?:\s+on|\s+ref|\s+dated|\s+avl|\s+balance|\s+avail|\.|\n)",
            r"beneficiary\s+name[:\s]+([A-Za-z0-9\s\.\-]{3,30})",
        ]
        for pattern in patterns:
            match = re.search(pattern, text, re.IGNORECASE)
            if match:
                candidate = match.group(1).strip()
                # Exclude false positives like "your account", "bank", "card"
                if not any(bad in candidate.lower() for bad in ("account", "a/c", "card", "request", "branch")):
                    return candidate

        return default_bank_name or "Bank Transaction"
