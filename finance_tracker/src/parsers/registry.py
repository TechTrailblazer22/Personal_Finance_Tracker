"""Parser registry managing modular template and regex parsers.

Runs parsers in prioritized order to ensure specific parsers (e.g. credit card bills)
are evaluated before broader generic parsers (e.g. generic bank alerts).
"""

from __future__ import annotations

import logging
from typing import TYPE_CHECKING, Optional, Type

from src.parsers.base import BaseParser
from src.parsers.card_bill import CreditCardBillParser
from src.parsers.card_spend import CreditCardSpendParser
from src.parsers.upi_alerts import UPIAlertParser
from src.parsers.generic_bank import GenericBankParser

if TYPE_CHECKING:
    from src.gmail_client import EmailMessage
    from src.models import TransactionRecord

logger = logging.getLogger("finance_tracker.parsers.registry")

# Default registered parser classes in execution order
DEFAULT_PARSER_CLASSES: list[Type[BaseParser]] = [
    CreditCardBillParser,    # Prioritize statements and bills with due dates
    CreditCardSpendParser,   # Prioritize credit card spend alerts
    UPIAlertParser,          # Prioritize UPI transaction alerts
    GenericBankParser,       # Broad generic bank debits and credits
]


class ParserRegistry:
    """Coordinates modular parsers and executes them against incoming emails."""

    def __init__(self, parser_classes: Optional[list[Type[BaseParser]]] = None) -> None:
        """Initialize registry with parser instances.

        Args:
            parser_classes: Optional list of parser classes to initialize.
        """
        classes = parser_classes or DEFAULT_PARSER_CLASSES
        self.parsers: list[BaseParser] = [cls() for cls in classes]
        logger.debug("ParserRegistry initialized with %d parsers: %s", len(self.parsers), [p.name for p in self.parsers])

    def register(self, parser_class: Type[BaseParser], prioritize: bool = False) -> None:
        """Register a new parser class at runtime.

        Args:
            parser_class: Subclass of BaseParser to register.
            prioritize: If True, prepends parser to front of list.
        """
        instance = parser_class()
        if prioritize:
            self.parsers.insert(0, instance)
        else:
            self.parsers.append(instance)
        logger.info("Registered parser: %s (priority=%s)", instance.name, prioritize)

    def parse_email(self, email: EmailMessage) -> Optional[TransactionRecord]:
        """Attempt to parse an email using registered template/regex parsers.

        Args:
            email: Incoming EmailMessage.

        Returns:
            Extracted TransactionRecord if any parser succeeded, None otherwise.
        """
        for parser in self.parsers:
            try:
                if parser.can_parse(email):
                    logger.debug("Email id=%s matched candidate parser '%s'", email.id, parser.name)
                    record = parser.parse(email)
                    if record:
                        logger.info(
                            "Email id=%s successfully parsed by '%s' -> %s ₹%.2f (%s)",
                            email.id,
                            parser.name,
                            record.type.upper(),
                            record.amount,
                            record.merchant,
                        )
                        return record
            except Exception as e:
                logger.error("Error running parser '%s' on email id=%s: %s", parser.name, email.id, e)

        logger.debug("No regex/template parser matched email id=%s", email.id)
        return None
