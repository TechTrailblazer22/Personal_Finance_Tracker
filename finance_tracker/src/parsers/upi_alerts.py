"""Parser for Unified Payments Interface (UPI) transaction alerts.

Supports Google Pay, PhonePe, Paytm, CRED, and standard bank UPI notifications.
"""

from __future__ import annotations

import logging
import re
from typing import TYPE_CHECKING, Optional

from src.models import TransactionRecord
from src.parsers.base import BaseParser

if TYPE_CHECKING:
    from src.gmail_client import EmailMessage

logger = logging.getLogger("finance_tracker.parsers.upi_alerts")


class UPIAlertParser(BaseParser):
    """Parses UPI transaction debit and credit notification emails."""

    name = "UPIAlertParser"
    description = "Parses UPI payment emails from Google Pay, PhonePe, Paytm, CRED, and bank UPI alerts"

    UPI_DOMAINS = {
        "phonepe.com",
        "paytm.com",
        "cred.club",
        "googlepay-noreply@google.com",
    }

    # Matches "Paid ₹150 to Swiggy", "Sent Rs 500 to Rahul", "Debited INR 240 for UPI"
    UPI_DEBIT_REGEX = re.compile(
        r"(?:paid|sent|debited|transferred)\s*(?:INR|Rs\.?|₹)?\s*([0-9,]+\.?[0-9]*)\s*(?:to|towards|for)?",
        re.IGNORECASE,
    )

    # Matches "Received ₹1,000 from Priya", "Credited with Rs 500 via UPI"
    UPI_CREDIT_REGEX = re.compile(
        r"(?:received|credited)\s*(?:INR|Rs\.?|₹)?\s*([0-9,]+\.?[0-9]*)\s*(?:from|via\s+upi)?",
        re.IGNORECASE,
    )

    # General amount regex fallback
    GENERAL_UPI_AMOUNT = re.compile(
        r"(?:INR|Rs\.?|₹)\s*([0-9,]+\.?[0-9]*)",
        re.IGNORECASE,
    )

    def can_parse(self, email: EmailMessage) -> bool:
        """Check if email is a UPI transaction."""
        sender = (email.sender_email or "").lower()
        if any(d in sender for d in self.UPI_DOMAINS):
            return True

        subject = (email.subject or "").lower()
        body = (email.body_text or "").lower()[:300]
        if "upi" in subject or "upi" in body:
            return True

        return False

    def parse(self, email: EmailMessage) -> Optional[TransactionRecord]:
        """Extract transaction details from UPI email."""
        text = email.body_text or ""
        subject = email.subject or ""
        combined_text = f"{subject}\n{text}"

        txn_type: str = "debit"
        amount: Optional[float] = None

        # Check for credit keywords first
        credit_match = self.UPI_CREDIT_REGEX.search(combined_text)
        if credit_match and any(w in combined_text.lower() for w in ("received", "credited")):
            amount = self.clean_amount(credit_match.group(1))
            if amount:
                txn_type = "credit"

        # Check debit keywords
        if not amount:
            debit_match = self.UPI_DEBIT_REGEX.search(combined_text)
            if debit_match:
                amount = self.clean_amount(debit_match.group(1))
                if amount:
                    txn_type = "debit"

        # General amount fallback if subject contains clear indicator
        if not amount:
            gen_match = self.GENERAL_UPI_AMOUNT.search(combined_text)
            if gen_match:
                amount = self.clean_amount(gen_match.group(1))
                if "received" in combined_text.lower() or "credited" in combined_text.lower():
                    txn_type = "credit"
                else:
                    txn_type = "debit"

        if not amount:
            logger.debug("UPIAlertParser: Could not extract amount in email id=%s", email.id)
            return None

        # Extract merchant / recipient
        merchant = self._extract_upi_merchant(combined_text, email)

        # Extract account last 4 (e.g. from Bank Account ending in 1234 or UPI ID)
        account_last4 = self.extract_masked_account(combined_text)

        # Extract transaction date
        txn_date = self.extract_date(combined_text, fallback_iso=email.date_iso)

        # Extract UTR / UPI Ref ID
        utr_match = re.search(r"(?:upi\s+ref(?:erence)?\s*(?:no|id)?|utr)[:\s]+([0-9]{9,15})", combined_text, re.IGNORECASE)
        utr_no = utr_match.group(1) if utr_match else None

        return TransactionRecord(
            date=txn_date,
            amount=amount,
            currency="INR",
            type=txn_type,  # type: ignore[arg-type]
            merchant=merchant,
            account_last4=account_last4,
            category="Other",  # Enriched by Categorizer
            source_email_id=email.id,
            confidence="high",
            extra_details={
                "parser": self.name,
                "utr": utr_no,
                "sender": email.sender_name or email.sender_email,
            },
        )

    def _extract_upi_merchant(self, text: str, email: EmailMessage) -> str:
        """Extract UPI payee name or VPA merchant identifier."""
        patterns = [
            # Matches 'paid Rs. 350 to Chai Point' or 'sent ₹500 to Rahul'
            r"(?:paid|sent)\s+(?:(?:INR|Rs\.?|₹)?\s*[0-9,]+\.?[0-9]*\s+)?to\s+([A-Za-z0-9\s\.\&\*\@\-\_]{2,35}?)(?:\s+using|\s+via|\s+from|\s+on|\.|\n)",
            # Matches 'paid to Chai Point' or 'paid at Starbucks'
            r"(?:paid\s+to|sent\s+to|paid\s+at)\s+([A-Za-z0-9\s\.\&\*\@\-\_]{2,35}?)(?:\s+using|\s+via|\s+from|\s+on|\.|\n)",
            # Matches explicit labels: Merchant: X, Payee: X, etc.
            r"(?:merchant\s+name|payee\s+name|transferred\s+to)[:\s]+([A-Za-z0-9\s\.\-]{2,30})",
            # Matches VPA / UPI ID
            r"(?:to\s+VPA|UPI\s+ID)[:\s]+([a-zA-Z0-9\.\_\-]+@[a-zA-Z0-9]+)",
            # Generic 'to Merchant using/via/on'
            r"\bto\s+([A-Za-z0-9\s\.\&\*\@\-\_]{2,35}?)(?:\s+using|\s+via|\s+from|\s+on|\.|\n)",
        ]
        for pattern in patterns:
            match = re.search(pattern, text, re.IGNORECASE)
            if match:
                candidate = match.group(1).strip()
                if not any(bad in candidate.lower() for bad in ("upi", "bank account", "account", "card", "vpa")):
                    return candidate

        # Fallback to sender name or generic
        return email.sender_name or "UPI Payee"

