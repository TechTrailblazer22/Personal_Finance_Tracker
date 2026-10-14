"""Modular email parsers package for Personal Finance Tracker."""

from src.parsers.base import BaseParser
from src.parsers.generic_bank import GenericBankParser
from src.parsers.upi_alerts import UPIAlertParser
from src.parsers.card_spend import CreditCardSpendParser
from src.parsers.card_bill import CreditCardBillParser
from src.parsers.registry import ParserRegistry

__all__ = [
    "BaseParser",
    "GenericBankParser",
    "UPIAlertParser",
    "CreditCardSpendParser",
    "CreditCardBillParser",
    "ParserRegistry",
]
