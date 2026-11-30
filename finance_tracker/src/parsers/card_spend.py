"""Parser for credit card spend alerts.

Handles transaction alerts from SBI Card, OneCard, HDFC Credit Card,
ICICI Credit Card, Axis Bank Cards, American Express India, and RBL Bank.
"""

from __future__ import annotations

import logging
import re
from typing import TYPE_CHECKING, Optional

from src.models import TransactionRecord
from src.parsers import sms_rules
from src.parsers.base import BaseParser

if TYPE_CHECKING:
    from src.gmail_client import EmailMessage

logger = logging.getLogger("finance_tracker.parsers.card_spend")


class CreditCardSpendParser(BaseParser):
    """Parses real-time credit card swipe/online spend notifications."""

    name = "CreditCardSpendParser"
    description = "Parses credit card transaction spend alerts"

    CARD_DOMAINS = {
        "sbicard.com",
        "getonecard.app",
        "americanexpress.com",
        "aexp.com",
        "rblbank.com",
    }

    # Matches "spent Rs. 1,450.00 on card", "transaction of INR 2,999.00 on your SBI Card"
    SPEND_AMOUNT_REGEX = re.compile(
        r"(?:spent|used\s+for\s+a\s+transaction\s+of|transaction\s+of|charged)\s*"
        r"(?:INR|Rs\.?|₹)?\s*([0-9,]+\.?[0-9]*)",
        re.IGNORECASE,
    )

    PREFIX_SPEND_REGEX = re.compile(
        r"(?:INR|Rs\.?|₹)\s*([0-9,]+\.?[0-9]*)\s*(?:was\s+spent|spent|debited)",
        re.IGNORECASE,
    )

    def can_parse(self, email: EmailMessage) -> bool:
        """Determine if email is a credit card spend alert (excluding monthly bills/statements)."""
        subject = (email.subject or "").lower()

        # If it's a statement/bill, let CreditCardBillParser handle it
        if any(bill_term in subject for bill_term in ("statement", "total amount due", "e-statement", "bill payment due")):
            return False

        sender = (email.sender_email or "").lower()
        if any(d in sender for d in self.CARD_DOMAINS):
            return True

        body = (email.body_text or "").lower()[:250]
        if "credit card" in subject or "credit card" in body or "card ending" in body:
            return True

        return False

    def parse(self, email: EmailMessage) -> Optional[TransactionRecord]:
        """Extract credit card spend data."""
        text = email.body_text or ""
        subject = email.subject or ""
        combined_text = f"{subject}\n{text}"

        amount: Optional[float] = None

        # 1. Check direct spend regex
        match = self.SPEND_AMOUNT_REGEX.search(combined_text)
        if match:
            amount = self.clean_amount(match.group(1))

        # 2. Check prefix spend regex
        if not amount:
            prefix_m = self.PREFIX_SPEND_REGEX.search(combined_text)
            if prefix_m:
                amount = self.clean_amount(prefix_m.group(1))

        # 3. Fallback generic amount
        if not amount:
            gen_match = re.search(r"(?:INR|Rs\.?|₹)\s*([0-9,]+\.?[0-9]*)", combined_text)
            if gen_match and ("spent" in combined_text.lower() or "transaction" in combined_text.lower()):
                amount = self.clean_amount(gen_match.group(1))

        if not amount:
            logger.debug("CreditCardSpendParser: Could not extract spend amount in email id=%s", email.id)
            return None

        # Extract Card last 4 digits
        card_last4 = self._extract_card_digits(combined_text)

        # Extract Merchant
        merchant = self._extract_card_merchant(combined_text, email)

        # Extract Transaction Date
        txn_date = self.extract_date(combined_text, fallback_iso=email.date_iso)

        return TransactionRecord(
            date=txn_date,
            amount=amount,
            currency="INR",
            type="debit",
            merchant=merchant,
            account_last4=card_last4,
            category="Other",  # Enriched by Categorizer
            source_email_id=email.id,
            confidence="high",
            # This parser only handles card alerts; "card ending" alone can be a debit card, so an alert that
            # names a debit card (and no credit card) is not flagged
            is_card=not sms_rules.is_paying_a_card_bill(combined_text)
            and (
                sms_rules.is_credit_card_message(combined_text, email.sender_email)
                or "debit card" not in combined_text.lower()
            ),
            extra_details={
                "parser": self.name,
                "card_issuer": email.sender_name or email.sender_email,
            },
        )

    def _extract_card_digits(self, text: str) -> Optional[str]:
        """Extract credit card last 4 digits."""
        patterns = [
            r"card\s*(?:ending)?\s*(?:with|in)?\s*[\*xX]*(\d{4})\b",
            r"(?:ending\s+in|ending\s+with)\s+[\*xX]*(\d{4})\b",
            r"[\*xX]{4,}\s*(\d{4})\b",
        ]
        for p in patterns:
            m = re.search(p, text, re.IGNORECASE)
            if m:
                return m.group(1)
        return None

    def _extract_card_merchant(self, text: str, email: EmailMessage) -> str:
        """Extract merchant name from card spend alert."""
        patterns = [
            r"\b(?:at|info:)\s+([A-Za-z0-9\s\.\&\*\@\-\_]{3,35}?)(?:\s+on|\s+dated|\s+avl|\s+avail|\s+limit|\.|\n)",
            r"merchant[:\s]+([A-Za-z0-9\s\.\-]{3,30})",
        ]
        for p in patterns:
            m = re.search(p, text, re.IGNORECASE)
            if m:
                candidate = m.group(1).strip()
                if not any(bad in candidate.lower() for bad in ("credit card", "bank", "statement", "alert")):
                    return candidate

        return email.sender_name or "Card Merchant"
