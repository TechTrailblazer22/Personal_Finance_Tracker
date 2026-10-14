"""Generic Bank Android notification parser.

Supports notifications from major Indian banks and card apps:
- HDFC Bank & PayZapp
- SBI YONO, YONO Lite, & SBI Card
- ICICI iMobile Pay
- Axis Mobile
- Kotak Mobile Banking
- IDFC FIRST Bank
- IndusInd, PNB ONE, Bank of Baroda bob World, OneCard, CRED
"""

from __future__ import annotations

import logging
import re
from typing import Optional

from src.models import TransactionRecord
from src.parsers.notifications.base import BaseNotificationParser

logger = logging.getLogger("finance_tracker.parsers.notifications.generic_bank")


class GenericBankNotificationParser(BaseNotificationParser):
    """Parser for SMS-style bank push notifications."""

    BANK_PACKAGES = {
        # HDFC
        "com.snapwork.hdfc",
        "com.enstage.wibmo.hdfc",
        # SBI
        "com.sbi.lotusintouch",
        "com.sbi.SBIFreedomPlus",
        "com.ge.capital.kononline",
        # ICICI
        "com.csam.icici.bank.imobile",
        # Axis
        "com.axis.mobile",
        # Kotak
        "com.msf.kbank.mobile",
        # IDFC
        "com.idfcfirstbank.optimus",
        # IndusInd, PNB, BoB, Cards
        "com.mgs.induspsp",
        "com.pnb.pnbone",
        "com.bankofbaroda.mconnect",
        "com.onecard",
        "com.dreamplug.androidapp",
        # Bank SMS Apps
        "com.google.android.apps.messaging",
        "com.samsung.android.messaging",
        "com.android.mms",
        "com.truecaller",
    }

    def can_handle(self, package_name: str) -> bool:
        """Handle allowlisted bank/card packages or any bank-themed app package."""
        pkg = package_name.strip()
        if pkg in self.BANK_PACKAGES:
            return True
        return any(bank in pkg.lower() for bank in ["bank", "sbi", "hdfc", "icici", "axis", "kotak", "idfc", "messaging", "mms"])

    def parse(
        self,
        package_name: str,
        title: str,
        text: str,
        posted_at_ms: int,
        notification_hash: str,
    ) -> Optional[TransactionRecord]:
        """Extract transaction from bank push notification."""
        combined = f"{title.strip()} {text.strip()}".strip()
        lower_combined = combined.lower()

        # Discard failure or declined notifications
        if any(w in lower_combined for w in ["failed", "declined", "unsuccessful", "insufficient"]):
            return None

        # 1. Extract Amount
        amount = self.clean_amount(text) or self.clean_amount(title)
        if not amount:
            return None

        # 2. Determine Transaction Type
        if any(w in lower_combined for w in ["credited", "credit of", "salary of", "deposit", "refund"]):
            txn_type = "credit"
        elif any(w in lower_combined for w in ["bill of", "bill due", "payment due", "minimum amount due"]):
            txn_type = "bill"
        elif any(w in lower_combined for w in ["spent", "debited", "debit of", "charged", "withdrawn", "paid"]):
            txn_type = "debit"
        else:
            txn_type = "debit"

        # 3. Extract Payee / Merchant / Entity Name
        merchant = self._extract_merchant(title, text, lower_combined, txn_type)
        if not merchant:
            merchant = self._guess_bank_name(package_name, combined)

        # 4. Extract Account / Card Last 4
        account_last4 = self.extract_account_last4(text) or self.extract_account_last4(title)

        # 5. Extract UPI Ref / Txn Ref if present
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
                "app_name": self._guess_bank_name(package_name, combined),
                "upi_ref": upi_ref,
                "posted_at_ms": posted_at_ms,
            },
        )

    def _extract_merchant(
        self,
        title: str,
        text: str,
        lower_combined: str,
        txn_type: str,
    ) -> Optional[str]:
        """Extract merchant name from bank SMS / push text patterns."""
        # 1. Pattern: "spent ... at <MERCHANT> on ..."
        m_spent = re.search(r"\bspent\b.*?at\s+([A-Za-z0-9&_ -]+?)(?:\s+on\b|\.|$)", text, re.IGNORECASE)
        if m_spent:
            return self._clean_merchant_name(m_spent.group(1))

        # 2. Pattern: "towards <MERCHANT>" or "towards UPI/<MERCHANT>/..."
        m_towards = re.search(r"\btowards\s+(?:UPI/)?([A-Za-z0-9&_ -]+?)(?:/[0-9]+|\s+on\b|\.|$)", text, re.IGNORECASE)
        if m_towards:
            return self._clean_merchant_name(m_towards.group(1))

        # 3. Pattern: "Info: UPI-<MERCHANT>-<REF>" or "Info: <MERCHANT>"
        m_info = re.search(r"Info:\s*(?:UPI-)?([A-Za-z0-9&_ -]+?)(?:-[0-9]+|\s+on\b|\.|$)", text, re.IGNORECASE)
        if m_info:
            return self._clean_merchant_name(m_info.group(1))

        # 4. Pattern: "transfer to <MERCHANT>"
        m_transfer = re.search(r"transfer to\s+(?:UPI/Ref\s*[0-9]+/)?([A-Za-z0-9&_ -]+?)(?:\s+on\b|\.|$)", text, re.IGNORECASE)
        if m_transfer:
            return self._clean_merchant_name(m_transfer.group(1))

        # 5. Salary credit
        if "salary" in lower_combined:
            return "Salary"

        # 6. Counterparty in credit
        if txn_type == "credit":
            m_from = re.search(r"(?:from|by transfer from)\s+([A-Za-z0-9&_ -]+?)(?:\s+on\b|\.|$)", text, re.IGNORECASE)
            if m_from:
                return self._clean_merchant_name(m_from.group(1))

        return None

    @staticmethod
    def _guess_bank_name(package_name: str, text: str) -> str:
        """Identify bank name from package or body text."""
        t_low = f"{package_name} {text}".lower()
        if "hdfc" in t_low:
            return "HDFC Bank"
        if "sbi" in t_low:
            return "State Bank of India"
        if "icici" in t_low:
            return "ICICI Bank"
        if "axis" in t_low:
            return "Axis Bank"
        if "kotak" in t_low:
            return "Kotak Mahindra Bank"
        if "idfc" in t_low:
            return "IDFC FIRST Bank"
        if "onecard" in t_low:
            return "OneCard"
        if "cred" in t_low:
            return "CRED"
        return "Bank"

    @staticmethod
    def _clean_merchant_name(raw: str) -> str:
        """Clean merchant name of extraneous trailing words."""
        name = raw.strip()
        noise = [
            r"\s+on\b",
            r"\s+bal\b",
            r"\s+available\b",
            r"\s+limit\b",
            r"\s+ref\b",
            r"\s+avl\b",
            r"\s+txnid\b",
        ]
        for p in noise:
            name = re.split(p, name, flags=re.IGNORECASE)[0].strip()
        name = re.sub(r"[.,;:-]+$", "", name).strip()
        return name[:80] if name else "Merchant"
