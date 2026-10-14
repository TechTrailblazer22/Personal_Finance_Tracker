"""Parser for credit card bill, e-statement, and due-date notification emails.

Extracts Total Amount Due, Payment Due Date, Minimum Amount Due, and Card info.
"""

from __future__ import annotations

import logging
import re
from typing import TYPE_CHECKING, Optional

from src.models import TransactionRecord
from src.parsers.base import BaseParser

if TYPE_CHECKING:
    from src.gmail_client import EmailMessage

logger = logging.getLogger("finance_tracker.parsers.card_bill")


class CreditCardBillParser(BaseParser):
    """Parses monthly credit card statements and payment due-date reminders."""

    name = "CreditCardBillParser"
    description = "Parses credit card statements, total amounts due, and due dates"

    BILL_KEYWORDS = {
        "statement",
        "total amount due",
        "total due",
        "payment due",
        "due date",
        "e-statement",
        "bill payment",
    }

    # Matches "Total Amount Due: Rs. 18,450.00", "Total Due is Rs 12000"
    TOTAL_DUE_REGEX = re.compile(
        r"(?:total\s+amount\s+due|total\s+due|amount\s+due)[:\s]*"
        r"(?:INR|Rs\.?|₹)?\s*([0-9,]+\.?[0-9]*)",
        re.IGNORECASE,
    )

    # Matches "Payment Due Date: 15-Oct-2026", "Due Date: 20/11/2026", "due on 18-Nov-2026"
    DUE_DATE_REGEX = re.compile(
        r"(?:payment\s+due\s+date|due\s+date|due\s+on)[:\s]*"
        r"([0-9]{1,2}[-/\s][A-Za-z0-9]{3,9}[-/\s][0-9]{2,4})",
        re.IGNORECASE,
    )

    # Matches Minimum Amount Due
    MIN_DUE_REGEX = re.compile(
        r"(?:minimum\s+amount\s+due|min\s+due)[:\s]*"
        r"(?:INR|Rs\.?|₹)?\s*([0-9,]+\.?[0-9]*)",
        re.IGNORECASE,
    )

    def can_parse(self, email: EmailMessage) -> bool:
        """Check if email is a credit card statement or bill reminder."""
        subject = (email.subject or "").lower()
        body = (email.body_text or "").lower()[:350]

        return any(kw in subject for kw in self.BILL_KEYWORDS) or any(
            kw in body for kw in ("total amount due", "payment due date", "e-statement")
        )

    def parse(self, email: EmailMessage) -> Optional[TransactionRecord]:
        """Extract credit card bill details including due date and total due."""
        text = email.body_text or ""
        subject = email.subject or ""
        combined_text = f"{subject}\n{text}"

        # 1. Extract Total Amount Due
        amount: Optional[float] = None
        due_match = self.TOTAL_DUE_REGEX.search(combined_text)
        if due_match:
            amount = self.clean_amount(due_match.group(1))

        # Fallback to general due amount
        if not amount:
            alt_match = re.search(
                r"(?:INR|Rs\.?|₹)\s*([0-9,]+\.?[0-9]*)\s*(?:is\s+due|due\s+by)",
                combined_text,
                re.IGNORECASE,
            )
            if alt_match:
                amount = self.clean_amount(alt_match.group(1))

        if not amount:
            logger.debug("CreditCardBillParser: Could not find Total Amount Due in email id=%s", email.id)
            return None

        # 2. Extract Payment Due Date
        due_date_str = None
        date_match = self.DUE_DATE_REGEX.search(combined_text)
        if date_match:
            due_date_str = self.extract_date(date_match.group(1), fallback_iso="")

        # Fallback to standard date parser if specific due date pattern wasn't found
        if not due_date_str:
            due_date_str = self.extract_date(combined_text, fallback_iso=email.date_iso)

        # 3. Extract Minimum Due if present
        min_amount = None
        min_match = self.MIN_DUE_REGEX.search(combined_text)
        if min_match:
            min_amount = self.clean_amount(min_match.group(1))

        # 4. Extract Card digits
        card_last4 = self.extract_masked_account(combined_text)

        # 5. Merchant name: Card issuer (e.g. "SBI Card Bill", "HDFC Credit Card")
        issuer_name = email.sender_name or "Credit Card"
        if not any(w in issuer_name.lower() for w in ("card", "bank")):
            issuer_name = f"{issuer_name} Card"

        return TransactionRecord(
            date=due_date_str,
            amount=amount,
            currency="INR",
            type="bill",
            merchant=f"{issuer_name} Bill",
            account_last4=card_last4,
            category="Bills",
            source_email_id=email.id,
            confidence="high",
            extra_details={
                "parser": self.name,
                "due_date": due_date_str,
                "minimum_amount_due": min_amount,
                "issuer": email.sender_name,
            },
        )
