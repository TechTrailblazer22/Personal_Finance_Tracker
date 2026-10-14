"""Google Pay (GPay) Android notification parser.

Target package: com.google.android.apps.nbu.paisa.user
"""

from __future__ import annotations

import logging
import re
from typing import Optional

from src.models import TransactionRecord
from src.parsers.notifications.base import BaseNotificationParser

logger = logging.getLogger("finance_tracker.parsers.notifications.gpay")


class GooglePayNotificationParser(BaseNotificationParser):
    """Parser for Google Pay UPI payment and receipt notifications."""

    PACKAGE_NAMES = {"com.google.android.apps.nbu.paisa.user"}

    def can_handle(self, package_name: str) -> bool:
        """Verify package matches Google Pay."""
        return package_name.strip() in self.PACKAGE_NAMES

    def parse(
        self,
        package_name: str,
        title: str,
        text: str,
        posted_at_ms: int,
        notification_hash: str,
    ) -> Optional[TransactionRecord]:
        """Extract transaction from GPay notification."""
        combined = f"{title.strip()} {text.strip()}".strip()
        lower_combined = combined.lower()

        # Discard failed or declined attempts
        if any(w in lower_combined for w in ["failed", "declined", "cancelled", "requested"]):
            return None

        # 1. Extract Amount
        amount = self.clean_amount(text) or self.clean_amount(title)
        if not amount:
            return None

        # 2. Determine Transaction Type
        if any(w in lower_combined for w in ["received", "credited", "deposited"]):
            txn_type = "credit"
        elif any(w in lower_combined for w in ["paid", "debited", "sent", "payment to"]):
            txn_type = "debit"
        else:
            # Default to debit if paying
            txn_type = "debit"

        # 3. Extract Payee / Merchant / Sender Name
        merchant = self._extract_merchant(title, text, txn_type)
        if not merchant:
            merchant = "Google Pay Payee" if txn_type == "debit" else "Google Pay Sender"

        # 4. Extract Account Last 4
        account_last4 = self.extract_account_last4(text) or self.extract_account_last4(title)

        # 5. Extract UPI Reference
        upi_ref = self.extract_upi_ref(text) or self.extract_upi_ref(title)

        date_iso = self.epoch_ms_to_iso(posted_at_ms)

        return TransactionRecord(
            date=date_iso,
            amount=amount,
            currency="INR",
            type=txn_type,
            merchant=merchant,
            account_last4=account_last4,
            source="notification",
            sources="notification",
            notification_hash=notification_hash,
            upi_ref=upi_ref,
            confidence="high",
            extra_details={
                "package_name": package_name,
                "app_name": "Google Pay",
                "upi_ref": upi_ref,
                "posted_at_ms": posted_at_ms,
            },
        )

    def _extract_merchant(self, title: str, text: str, txn_type: str) -> Optional[str]:
        """Extract clean merchant or counterparty name from title or text."""
        # Check patterns based on transaction type
        if txn_type == "credit":
            for src in (title, text):
                m = re.search(r"received\s+(?:₹\s*[\d,.]+\s+)?from\s+([^.(]+)", src, re.IGNORECASE)
                if m:
                    return self._clean_merchant_name(m.group(1))
        else:
            for src in (title, text):
                # "Paid ₹450 to Swiggy", "You paid ₹320 to Uber", "Paid to Starbucks"
                m = re.search(r"(?:paid|payment|sent)\s+(?:(?:to|₹\s*[\d,.]+)\s+)*(?:to\s+)?([^.(]+)", src, re.IGNORECASE)
                if m:
                    candidate = self._clean_merchant_name(m.group(1))
                    if candidate and candidate.lower() not in {"using", "bank", "account"}:
                        return candidate
                m_for = re.search(r"for payment to\s+([^.(]+)", src, re.IGNORECASE)
                if m_for:
                    return self._clean_merchant_name(m_for.group(1))

        # Fallback to scanning title if it starts with "Paid to "
        if title.lower().startswith("paid to "):
            return self._clean_merchant_name(title[8:])

        return None

    @staticmethod
    def _clean_merchant_name(raw: str) -> str:
        """Strip trailing noise, punctuation, or payment method qualifiers."""
        name = raw.strip()
        # Cut off at keywords like "using", "successfully", "via", "at", "upi", "txn", "ref"
        noise = [
            r"\s+using\b",
            r"\s+successfully\b",
            r"\s+via\b",
            r"\s+on\b",
            r"\s+with\b",
            r"\s+at\b",
            r"\s+upi\b",
            r"\s+txn\b",
            r"\s+ref\b",
        ]
        for p in noise:
            name = re.split(p, name, flags=re.IGNORECASE)[0].strip()
        # Strip trailing punctuation
        name = re.sub(r"[.,;:-]+$", "", name).strip()
        return name[:80] if name else "Merchant"
