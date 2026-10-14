"""PhonePe Android notification parser.

Target package: com.phonepe.app
"""

from __future__ import annotations

import logging
import re
from typing import Optional

from src.models import TransactionRecord
from src.parsers.notifications.base import BaseNotificationParser

logger = logging.getLogger("finance_tracker.parsers.notifications.phonepe")


class PhonePeNotificationParser(BaseNotificationParser):
    """Parser for PhonePe UPI payment and receipt notifications."""

    PACKAGE_NAMES = {"com.phonepe.app"}

    def can_handle(self, package_name: str) -> bool:
        """Verify package matches PhonePe."""
        return package_name.strip() in self.PACKAGE_NAMES

    def parse(
        self,
        package_name: str,
        title: str,
        text: str,
        posted_at_ms: int,
        notification_hash: str,
    ) -> Optional[TransactionRecord]:
        """Extract transaction from PhonePe notification."""
        combined = f"{title.strip()} {text.strip()}".strip()
        lower_combined = combined.lower()

        # Discard failed, declined, or pending requests
        if any(w in lower_combined for w in ["failed", "declined", "cancelled", "requested", "request from"]):
            return None

        # 1. Extract Amount
        amount = self.clean_amount(text) or self.clean_amount(title)
        if not amount:
            return None

        # 2. Determine Transaction Type
        if any(w in lower_combined for w in ["received", "credited", "money received"]):
            txn_type = "credit"
        elif any(w in lower_combined for w in ["paid", "sent", "debited", "payment successful", "recharge"]):
            txn_type = "debit"
        else:
            txn_type = "debit"

        # 3. Extract Payee / Merchant / Counterparty
        merchant = self._extract_merchant(title, text, txn_type)
        if not merchant:
            merchant = "PhonePe Payee" if txn_type == "debit" else "PhonePe Sender"

        # 4. Extract Account Last 4
        account_last4 = self.extract_account_last4(text) or self.extract_account_last4(title)

        # 5. Extract Txn ID / UTR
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
                "app_name": "PhonePe",
                "upi_ref": upi_ref,
                "posted_at_ms": posted_at_ms,
            },
        )

    def _extract_merchant(self, title: str, text: str, txn_type: str) -> Optional[str]:
        """Extract clean merchant or payee from title or text."""
        if txn_type == "credit":
            for src in (title, text):
                m = re.search(r"received\s+(?:₹\s*[\d,.]+\s+)?from\s+([^.(]+)", src, re.IGNORECASE)
                if m:
                    return self._clean_merchant_name(m.group(1))
        else:
            for src in (title, text):
                # Check recharge: "Paid ₹799 for Jio Mobile Prepaid"
                m_rec = re.search(r"paid\s+(?:₹\s*[\d,.]+\s+)?for\s+([^.(]+)", src, re.IGNORECASE)
                if m_rec:
                    return self._clean_merchant_name(m_rec.group(1))

                # "Paid ₹350 to Swiggy", "Payment of ₹1,200 to BigBasket successful", "sent to John Doe"
                m_to = re.search(
                    r"(?:paid|sent|payment of)\s+(?:₹\s*[\d,.]+\s+)?(?:to\s+|for\s+)([^.(]+)",
                    src,
                    re.IGNORECASE,
                )
                if m_to:
                    cand = self._clean_merchant_name(m_to.group(1))
                    if cand and cand.lower() not in {"using", "bank", "account"}:
                        return cand

                # Alternative: "sent to <counterparty>"
                m_sent = re.search(r"\bto\s+([^.(]+)", src, re.IGNORECASE)
                if m_sent:
                    cand = self._clean_merchant_name(m_sent.group(1))
                    if cand and cand.lower() not in {"using", "bank", "account"}:
                        return cand

        # Fallback to title
        if title.lower().startswith("paid to "):
            return self._clean_merchant_name(title[8:])

        return None

    @staticmethod
    def _clean_merchant_name(raw: str) -> str:
        """Strip trailing words like successfully, using, Txn ID, at, etc."""
        name = raw.strip()
        noise = [
            r"\s+successfully\b",
            r"\s+using\b",
            r"\s+in\s+[A-Za-z]+\s+Bank",
            r"\s+from\b",
            r"\s+via\b",
            r"\s+at\b",
            r"\s+txn\s*id\b",
            r"\s+utr\b",
        ]
        for p in noise:
            name = re.split(p, name, flags=re.IGNORECASE)[0].strip()
        name = re.sub(r"[.,;:-]+$", "", name).strip()
        return name[:80] if name else "Merchant"
