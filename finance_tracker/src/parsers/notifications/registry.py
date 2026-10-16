"""Notification parser registry and dispatcher.

Coordinates allowlist checking, OTP & promotional filtering, parser selection,
and local LLM fallback extraction.
"""

from __future__ import annotations

import logging
from pathlib import Path
import re
from typing import Optional
import yaml

from src.llm_fallback import OllamaFallbackParser
from src.models import TransactionRecord
from src.parsers.notifications.base import BaseNotificationParser
from src.parsers.notifications.generic_bank import GenericBankNotificationParser
from src.parsers.notifications.gpay import GooglePayNotificationParser
from src.parsers.notifications.paytm import PaytmNotificationParser
from src.parsers.notifications.phonepe import PhonePeNotificationParser
from src.parsers.sms_verifier import SmsVerifier

logger = logging.getLogger("finance_tracker.parsers.notifications.registry")


class NotificationParserRegistry:
    """Registry managing Android payment notification parsers."""

    def __init__(self, config_path: Optional[str | Path] = None) -> None:
        """Initialize registry and register app parsers."""
        self.project_root = Path(__file__).resolve().parent.parent.parent.parent
        self.config_path = Path(
            config_path or self.project_root / "config" / "notification_apps.yaml"
        )
        self.allowlisted_packages: set[str] = set()
        self.otp_keywords: list[str] = []
        self.ignore_keywords: list[str] = []
        self.parsers: list[BaseNotificationParser] = []
        self.ollama_fallback = OllamaFallbackParser()
        self.sms_verifier = SmsVerifier()

        # Load allowlists and filter configurations
        self.load_config()

        # Register default parsers (ordered: app-specific first, generic bank fallback next)
        self.register_parser(GooglePayNotificationParser())
        self.register_parser(PhonePeNotificationParser())
        self.register_parser(PaytmNotificationParser())
        self.register_parser(GenericBankNotificationParser())

    def load_config(self) -> None:
        """Load allowlisted package names and filter rules from YAML."""
        if not self.config_path.exists():
            logger.warning("Configuration not found at %s. Using default allowlist.", self.config_path)
            self.allowlisted_packages = {
                "com.google.android.apps.nbu.paisa.user",
                "com.phonepe.app",
                "net.one97.paytm",
                "com.snapwork.hdfc",
                "com.sbi.lotusintouch",
                "com.csam.icici.bank.imobile",
                "com.axis.mobile",
            }
            return

        try:
            with open(self.config_path, "r", encoding="utf-8") as f:
                data = yaml.safe_load(f) or {}

            # Gather all allowlisted package names
            apps_section = data.get("apps", {})
            pkgs: set[str] = set()
            for group_name, app_list in apps_section.items():
                if isinstance(app_list, list):
                    for item in app_list:
                        if isinstance(item, dict) and "package" in item:
                            pkgs.add(item["package"].strip())
            self.allowlisted_packages = pkgs

            # Filter rules
            rules = data.get("filter_rules", {})
            self.otp_keywords = [
                kw.strip().lower() for kw in rules.get("otp_keywords", []) if kw
            ]
            self.ignore_keywords = [
                kw.strip().lower() for kw in rules.get("ignore_keywords", []) if kw
            ]

            logger.info(
                "Loaded %d allowlisted payment packages and %d filter rules",
                len(self.allowlisted_packages),
                len(self.otp_keywords) + len(self.ignore_keywords),
            )
        except Exception as e:
            logger.error("Failed to load %s: %s", self.config_path, e)

    def register_parser(self, parser: BaseNotificationParser) -> None:
        """Register a notification parser."""
        self.parsers.append(parser)

    def is_allowlisted(self, package_name: str) -> bool:
        """Check if incoming Android package name is allowlisted."""
        return package_name.strip() in self.allowlisted_packages

    def is_otp(self, title: str, text: str) -> bool:
        """Detect if notification contains a one-time password (OTP) or secret code.

        CRITICAL SECURITY RULE: OTPs must be dropped immediately and NEVER stored.
        """
        combined = f"{title} {text}".lower()

        # Check configured keywords
        for kw in self.otp_keywords:
            if kw in combined:
                return True

        # Regex patterns for OTP codes
        patterns = [
            r"\b\d{4,8}\s+is\s+your\s+(?:one[- ]time\s+password|otp|secret\s+code|verification\s+code)\b",
            r"\b(?:otp|code|one[- ]time\s+password)\s*(?:is|:)\s*\d{4,8}\b",
            r"\bdo\s+not\s+share\s+(?:this\s+)?(?:otp|code|password)\b",
            r"\bvalid\s+for\s+\d+\s+mins?\b",
        ]
        for pat in patterns:
            if re.search(pat, combined):
                return True

        return False

    def is_ignored_non_transaction(self, title: str, text: str) -> bool:
        """Detect promotional, spam, scratch card, or non-transaction messages."""
        combined = f"{title} {text}".strip()
        combined_lower = combined.lower()

        # 1. Check configured ignore keywords
        for kw in self.ignore_keywords:
            if kw in combined_lower:
                return True

        # 2. Check smart promotional / ad pattern detector
        is_promo, _ = self.sms_verifier.is_promotional_or_ad(combined)
        if is_promo:
            return True

        return False


    def parse(
        self,
        package_name: str,
        title: str,
        text: str,
        posted_at_ms: int,
        notification_hash: str,
    ) -> tuple[Optional[TransactionRecord], str]:
        """Dispatch notification to appropriate parser, falling back to Ollama LLM.

        Returns:
            Tuple of (TransactionRecord or None, parser_name_used).
        """
        # 1. Try regex-based parsers matching this package name
        for parser in self.parsers:
            if parser.can_handle(package_name):
                try:
                    record = parser.parse(
                        package_name=package_name,
                        title=title,
                        text=text,
                        posted_at_ms=posted_at_ms,
                        notification_hash=notification_hash,
                    )
                    if record:
                        logger.info(
                            "Parsed notification using %s: %s ₹%.2f from '%s'",
                            parser.__class__.__name__,
                            record.type.upper(),
                            record.amount,
                            record.merchant,
                        )
                        return record, parser.__class__.__name__
                except Exception as e:
                    logger.warning("Parser %s raised error: %s", parser.__class__.__name__, e)

        # 2. Local LLM Ollama Fallback if regex parsers didn't match
        posted_iso = BaseNotificationParser.epoch_ms_to_iso(posted_at_ms)
        try:
            llm_record = self.ollama_fallback.parse_notification(
                package_name=package_name,
                title=title,
                text=text,
                posted_at_iso=posted_iso,
                notification_hash=notification_hash,
            )
            if llm_record:
                logger.info(
                    "Parsed notification using Ollama fallback: %s ₹%.2f from '%s' [confidence=low]",
                    llm_record.type.upper(),
                    llm_record.amount,
                    llm_record.merchant,
                )
                return llm_record, "OllamaFallbackNotificationParser"
        except Exception as e:
            logger.debug("Ollama fallback unavailable or failed: %s", e)

        return None, "none"
