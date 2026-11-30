"""Data schemas and standard record definitions for parsed financial transactions.

Every parser (regex, template, or LLM fallback) outputs records conforming to TransactionRecord.
"""

from __future__ import annotations

from datetime import date, datetime
import hashlib
from typing import Any, Literal, Optional
from pydantic import BaseModel, Field, field_validator


TransactionType = Literal["debit", "credit", "investment", "bill"]
ConfidenceLevel = Literal["high", "medium", "low"]


class TransactionRecord(BaseModel):
    """Standardized financial transaction record extracted from emails."""

    date: str = Field(
        ...,
        description="Transaction or due date in ISO format YYYY-MM-DD (or YYYY-MM-DDTHH:MM:SS)",
    )
    amount: float = Field(
        ...,
        description="Transaction amount in positive float",
        gt=0,
    )
    currency: str = Field(
        default="INR",
        description="Currency code (e.g. INR)",
    )
    type: TransactionType = Field(
        ...,
        description="Transaction type: debit, credit, investment, or bill",
    )
    merchant: str = Field(
        ...,
        description="Extracted merchant, payee, sender, or institution name",
    )
    account_last4: Optional[str] = Field(
        default=None,
        description="Masked account or card last 4 digits (e.g. 1234)",
    )
    category: str = Field(
        default="Other",
        description="Categorization bucket (Food, Bills, Shopping, Travel, etc.)",
    )
    source: Literal["email", "notification", "both", "statement"] = Field(
        default="email",
        description="Origin of transaction: email, notification, both, or statement",
    )
    sources: Optional[str] = Field(
        default=None,
        description="Recorded origin sources (e.g. 'notification', 'email', 'notification, email')",
    )
    source_email_id: Optional[str] = Field(
        default=None,
        description="Unique Gmail message ID source (if parsed from email)",
    )
    notification_hash: Optional[str] = Field(
        default=None,
        description="SHA-256 hash of package_name + notification_key + text for idempotency",
    )
    upi_ref: Optional[str] = Field(
        default=None,
        description="UPI transaction reference number or UTR",
    )
    confidence: ConfidenceLevel = Field(
        default="high",
        description="Confidence level of parser: high (regex/template), medium, or low (LLM fallback)",
    )
    extra_details: Optional[dict[str, Any]] = Field(
        default=None,
        description="Optional auxiliary data (e.g. reference number, due date, original subject)",
    )
    is_card: bool = Field(
        default=False,
        description="True when the money moved on a credit card (a purchase or refund), not on a bank account",
    )
    user_id: Optional[str] = Field(
        default="default_user",
        description="User account identifier linking record to dashboard user",
    )

    @field_validator("date")
    @classmethod
    def validate_date_format(cls, v: str) -> str:
        """Ensure date can be normalized into standard ISO date or datetime string."""
        v = v.strip()
        # If timestamp contains time (T or space), preserve ISO datetime
        for fmt in ("%Y-%m-%dT%H:%M:%S", "%Y-%m-%d %H:%M:%S"):
            try:
                clean_v = v.replace("Z", "").split("+")[0]
                dt_fmt = "%Y-%m-%dT%H:%M:%S" if "T" in clean_v else "%Y-%m-%d %H:%M:%S"
                parsed = datetime.strptime(clean_v, dt_fmt)
                return parsed.strftime("%Y-%m-%dT%H:%M:%S")
            except ValueError:
                pass
        # Date only formats
        for fmt in ("%Y-%m-%d", "%d-%m-%Y", "%d/%m/%Y"):
            try:
                parsed = datetime.strptime(v[:10] if len(v) >= 10 else v, "%Y-%m-%d")
                return parsed.strftime("%Y-%m-%d")
            except ValueError:
                pass
        return v

    @field_validator("account_last4")
    @classmethod
    def sanitize_account_last4(cls, v: Optional[str]) -> Optional[str]:
        """Keep only the last 4 digits if masked characters were included."""
        if not v:
            return None
        # Extract the last 4 digits
        digits = [c for c in v if c.isdigit()]
        if len(digits) >= 4:
            return "".join(digits[-4:])
        if digits:
            return "".join(digits)
        return None

    @property
    def dedup_key(self) -> str:
        """Generate deduplication fingerprint based on source/id, amount, date, and merchant."""
        ref = self.upi_ref or (self.extra_details.get("ref_no") if self.extra_details else None)
        line_id = (self.extra_details.get("row_index") if self.extra_details else None)
        if self.source_email_id:
            source_id = self.source_email_id
        elif self.notification_hash:
            source_id = self.notification_hash
        elif ref:
            source_id = str(ref)
        elif line_id is not None:
            source_id = f"stmt_{line_id}"
        elif self.source == "statement":
            source_id = "statement"
        else:
            source_id = "unknown"
        raw_key = f"{source_id}|{self.amount:.2f}|{self.date[:10]}|{self.merchant.strip().lower()}"
        return hashlib.sha256(raw_key.encode("utf-8")).hexdigest()
