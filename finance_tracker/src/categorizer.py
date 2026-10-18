"""Rule-based financial transaction categorizer.

Maps merchants and transaction text to standard categories using keyword matching
and manual merchant overrides defined in config/categories.yaml.
"""

from __future__ import annotations

import logging
from pathlib import Path
import re
from typing import Any, Optional
import yaml

logger = logging.getLogger("finance_tracker.categorizer")

VALID_CATEGORIES = [
    "Food",
    "Groceries",
    "Travel",
    "Shopping",
    "Bills",
    "Rent",
    "Entertainment",
    "Investments",
    "Subscriptions",
    # Own-account transfers and similar: kept in the ledger but left out of income, spending and savings
    "Transfers",
    "Other",
]


class Categorizer:
    """Categorizes transactions using keyword rules and merchant overrides."""

    def __init__(self, config_path: Optional[str | Path] = None) -> None:
        """Initialize categorizer with rule file.

        Args:
            config_path: Path to categories.yaml configuration.
        """
        self.project_root = Path(__file__).resolve().parent.parent
        self.config_path = Path(
            config_path or self.project_root / "config" / "categories.yaml"
        )
        self.categories_map: dict[str, list[str]] = {}
        self.merchant_overrides: dict[str, str] = {}
        self.load_config()

    def load_config(self) -> None:
        """Load keyword rules and merchant overrides from categories.yaml."""
        if not self.config_path.exists():
            logger.warning(
                "Categories configuration not found at '%s'. Using defaults.",
                self.config_path,
            )
            self.categories_map = {cat: [] for cat in VALID_CATEGORIES}
            self.merchant_overrides = {}
            return

        try:
            with open(self.config_path, "r", encoding="utf-8") as f:
                data = yaml.safe_load(f) or {}

            raw_categories = data.get("categories", {})
            self.categories_map = {}
            for cat, rules in raw_categories.items():
                if isinstance(rules, dict):
                    keywords = rules.get("keywords", [])
                elif isinstance(rules, list):
                    keywords = rules
                else:
                    keywords = []
                self.categories_map[cat] = [kw.strip().lower() for kw in keywords if kw]

            # Load manual merchant overrides
            raw_overrides = data.get("merchant_overrides", {})
            self.merchant_overrides = {
                k.strip().lower(): v.strip() for k, v in raw_overrides.items()
            }

            logger.debug(
                "Categorizer loaded %d categories and %d merchant overrides",
                len(self.categories_map),
                len(self.merchant_overrides),
            )
        except Exception as e:
            logger.error("Failed to load categories.yaml: %s. Using default map.", e)
            self.categories_map = {cat: [] for cat in VALID_CATEGORIES}
            self.merchant_overrides = {}

    def set_override(self, merchant: str, category: str, persist: bool = False) -> None:
        """Manually override the category for a specific merchant.

        Args:
            merchant: Merchant name.
            category: Standard category name.
            persist: If True, writes the override to categories.yaml on disk.
        """
        norm_merchant = merchant.strip().lower()
        if category not in VALID_CATEGORIES:
            logger.warning("Category '%s' is not in standard list %s", category, VALID_CATEGORIES)

        self.merchant_overrides[norm_merchant] = category
        logger.info("Set merchant override: '%s' -> '%s'", norm_merchant, category)

        if persist and self.config_path.exists():
            try:
                with open(self.config_path, "r", encoding="utf-8") as f:
                    data = yaml.safe_load(f) or {}
                if "merchant_overrides" not in data or not isinstance(data["merchant_overrides"], dict):
                    data["merchant_overrides"] = {}
                data["merchant_overrides"][norm_merchant] = category
                with open(self.config_path, "w", encoding="utf-8") as f:
                    yaml.dump(data, f, sort_keys=False)
                logger.info("Persisted override to %s", self.config_path)
            except Exception as e:
                logger.error("Failed to persist merchant override: %s", e)

    def categorize(
        self,
        merchant: str,
        text_context: str = "",
        type_hint: Optional[str] = None,
        default_category: str = "Other",
    ) -> str:
        """Assign category based on merchant name, overrides, and context.

        Precedence:
        1. Manual merchant overrides (exact or substring).
        2. Transaction type hint (e.g. investment -> Investments, bill -> Bills).
        3. Keyword matching against merchant name.
        4. Keyword matching against email text/context.
        5. Fallback to default_category.

        Args:
            merchant: Extracted merchant or institution name.
            text_context: Email body text or subject snippet.
            type_hint: Optional transaction type ("debit", "credit", "investment", "bill").
            default_category: Fallback category if no rules match.

        Returns:
            Matched category string.
        """
        merchant_clean = (merchant or "").strip().lower()
        text_clean = (text_context or "").strip().lower()

        # 1. Check exact or substring merchant overrides
        if merchant_clean:
            if merchant_clean in self.merchant_overrides:
                return self.merchant_overrides[merchant_clean]

            for override_key, cat in self.merchant_overrides.items():
                if override_key in merchant_clean:
                    return cat

        # 2. Strong type hint defaults
        if type_hint == "investment":
            return "Investments"
        if type_hint == "bill" and not merchant_clean:
            return "Bills"

        # 3. Match keyword in merchant name (high priority)
        if merchant_clean:
            for cat, keywords in self.categories_map.items():
                for kw in keywords:
                    if re.search(rf"\b{re.escape(kw)}\b", merchant_clean):
                        return cat

        # 4. Match keyword in email context (medium priority)
        if text_clean:
            for cat, keywords in self.categories_map.items():
                for kw in keywords:
                    if re.search(rf"\b{re.escape(kw)}\b", text_clean):
                        return cat

        # 5. Type hint fallback
        if type_hint == "bill":
            return "Bills"

        return default_category
