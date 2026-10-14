"""Parsing pipeline coordinator.

Connects the ParserRegistry, OllamaFallbackParser, Categorizer, and Deduplication logic
to convert raw EmailMessages into standardized, deduplicated TransactionRecords.
"""

from __future__ import annotations

import logging
from typing import Optional

from src.categorizer import Categorizer
from src.gmail_client import EmailMessage
from src.llm_fallback import OllamaFallbackParser
from src.models import TransactionRecord
from src.parsers.registry import ParserRegistry

logger = logging.getLogger("finance_tracker.pipeline")


class ParsingPipeline:
    """End-to-end extraction and deduplication pipeline for financial emails."""

    def __init__(
        self,
        enable_llm_fallback: bool = True,
        ollama_model: Optional[str] = None,
    ) -> None:
        """Initialize pipeline components.

        Args:
            enable_llm_fallback: Whether to query Ollama when regex parsers find no match.
            ollama_model: Specific Ollama model name to use for fallback.
        """
        self.registry = ParserRegistry()
        self.categorizer = Categorizer()
        self.enable_llm_fallback = enable_llm_fallback
        self.llm_fallback = OllamaFallbackParser(model=ollama_model)

        self.processed_dedup_keys: set[str] = set()

    def parse_message(self, email: EmailMessage) -> Optional[TransactionRecord]:
        """Process a single email through registry, fallback, categorizer, and dedup.

        Args:
            email: Fetched EmailMessage.

        Returns:
            Deduplicated and categorized TransactionRecord, or None if skipped/non-financial.
        """
        record: Optional[TransactionRecord] = None

        # 1. Try modular regex/template parsers
        record = self.registry.parse_email(email)

        # 2. If no parser matched, invoke LLM fallback
        if not record and self.enable_llm_fallback:
            logger.debug("No template matched for email id=%s. Trying LLM fallback...", email.id)
            record = self.llm_fallback.parse(email)

        if not record:
            return None

        # 3. Categorize (apply keyword rules & merchant overrides)
        refined_category = self.categorizer.categorize(
            merchant=record.merchant,
            text_context=email.body_text or "",
            type_hint=record.type,
            default_category=record.category or "Other",
        )
        record.category = refined_category

        # 4. Deduplicate using source_email_id + amount + date + merchant
        key = record.dedup_key
        if key in self.processed_dedup_keys:
            logger.info(
                "Skipping duplicate transaction key=%s for email id=%s (₹%.2f at %s)",
                key[:12],
                record.source_email_id,
                record.amount,
                record.merchant,
            )
            return None

        self.processed_dedup_keys.add(key)
        return record

    def parse_messages(self, emails: list[EmailMessage]) -> list[TransactionRecord]:
        """Process a batch of emails into standard transaction records.

        Args:
            emails: List of EmailMessage objects.

        Returns:
            List of parsed, validated, and deduplicated TransactionRecords.
        """
        results: list[TransactionRecord] = []
        for email in emails:
            rec = self.parse_message(email)
            if rec:
                results.append(rec)

        logger.info(
            "Parsing pipeline processed %d emails -> extracted %d unique financial transactions",
            len(emails),
            len(results),
        )
        return results
