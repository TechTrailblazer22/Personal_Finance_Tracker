"""Unit tests for Phase 2 modular parsers, categorizer, and deduplication engine.

All tests use realistic sample emails with masked test accounts and fake data.
"""

import unittest

from src.categorizer import Categorizer
from src.gmail_client import EmailMessage
from src.models import TransactionRecord
from src.parsers.card_bill import CreditCardBillParser
from src.parsers.card_spend import CreditCardSpendParser
from src.parsers.generic_bank import GenericBankParser
from src.parsers.upi_alerts import UPIAlertParser
from src.pipeline import ParsingPipeline


def create_mock_email(
    msg_id: str,
    subject: str,
    body_text: str,
    sender_name: str,
    sender_email: str,
    date_iso: str = "2026-10-10T10:00:00Z",
) -> EmailMessage:
    """Helper to instantiate mock EmailMessage objects."""
    return EmailMessage(
        id=msg_id,
        thread_id=f"thread_{msg_id}",
        internal_date_ms=1791621792000,
        date_iso=date_iso,
        sender_name=sender_name,
        sender_email=sender_email,
        recipient="user@example.com",
        subject=subject,
        snippet=body_text[:100],
        body_text=body_text,
        body_html="",
    )


class TestParsers(unittest.TestCase):
    """Test suite for individual regex parsers."""

    def test_generic_bank_debit_alert(self) -> None:
        """Test parsing HDFC/SBI bank debit alert."""
        sample_body = (
            "Dear Customer, INR 1,450.00 has been debited from your A/c no. XX4321 "
            "on 10-Oct-2026 at SWIGGY BANGALORE. Available balance: INR 45,210.00."
        )
        email = create_mock_email(
            msg_id="email_bank_01",
            subject="Alert: Update on your A/c **4321",
            body_text=sample_body,
            sender_name="HDFC Bank",
            sender_email="alerts@hdfcbank.net",
        )
        parser = GenericBankParser()
        self.assertTrue(parser.can_parse(email))

        record = parser.parse(email)
        self.assertIsNotNone(record)
        self.assertEqual(record.amount, 1450.00)
        self.assertEqual(record.type, "debit")
        self.assertEqual(record.account_last4, "4321")
        self.assertEqual(record.date, "2026-10-10")
        self.assertIn("SWIGGY", record.merchant.upper())
        self.assertEqual(record.confidence, "high")

    def test_generic_bank_credit_alert(self) -> None:
        """Test parsing bank salary/credit alert."""
        sample_body = (
            "Dear Customer, Your A/c **9876 has been credited with INR 65,000.00 "
            "on 01-10-2026 towards SALARY OCTOBER. Ref no: CMS12345678."
        )
        email = create_mock_email(
            msg_id="email_bank_02",
            subject="Account **9876 Credited",
            body_text=sample_body,
            sender_name="State Bank of India",
            sender_email="alerts@sbi.co.in",
        )
        parser = GenericBankParser()
        self.assertTrue(parser.can_parse(email))

        record = parser.parse(email)
        self.assertIsNotNone(record)
        self.assertEqual(record.amount, 65000.00)
        self.assertEqual(record.type, "credit")
        self.assertEqual(record.account_last4, "9876")
        self.assertEqual(record.date, "2026-10-01")
        self.assertEqual(record.confidence, "high")

    def test_upi_debit_alert(self) -> None:
        """Test parsing Google Pay / PhonePe UPI transaction alert."""
        sample_body = (
            "You paid Rs. 350.00 to Chai Point Bangalore using UPI from "
            "State Bank of India A/c ending in 5544. UPI Ref: 429381928312."
        )
        email = create_mock_email(
            msg_id="email_upi_01",
            subject="Paid ₹350 to Chai Point",
            body_text=sample_body,
            sender_name="Google Pay",
            sender_email="googlepay-noreply@google.com",
        )
        parser = UPIAlertParser()
        self.assertTrue(parser.can_parse(email))

        record = parser.parse(email)
        self.assertIsNotNone(record)
        self.assertEqual(record.amount, 350.00)
        self.assertEqual(record.type, "debit")
        self.assertEqual(record.account_last4, "5544")
        self.assertIn("Chai Point", record.merchant)
        self.assertEqual(record.confidence, "high")

    def test_credit_card_spend_alert(self) -> None:
        """Test parsing credit card swipe spend alert."""
        sample_body = (
            "Rs. 4,999.00 spent on your SBI Credit Card ending in 7722 at "
            "CROMA ELECTRONICS on 08-Oct-2026. Avail Limit: Rs 92,000.00."
        )
        email = create_mock_email(
            msg_id="email_card_01",
            subject="Transaction alert on SBI Card ending 7722",
            body_text=sample_body,
            sender_name="SBI Card",
            sender_email="alerts@sbicard.com",
        )
        parser = CreditCardSpendParser()
        self.assertTrue(parser.can_parse(email))

        record = parser.parse(email)
        self.assertIsNotNone(record)
        self.assertEqual(record.amount, 4999.00)
        self.assertEqual(record.type, "debit")
        self.assertEqual(record.account_last4, "7722")
        self.assertEqual(record.date, "2026-10-08")
        self.assertIn("CROMA", record.merchant.upper())
        self.assertEqual(record.confidence, "high")

    def test_credit_card_bill_and_due_date(self) -> None:
        """Test parsing monthly credit card statement with due date."""
        sample_body = (
            "Dear Customer, Your monthly credit card statement for Card ending with 3311 is ready.\n"
            "Total Amount Due: Rs. 14,820.50\n"
            "Minimum Amount Due: Rs. 1,200.00\n"
            "Payment Due Date: 22-Oct-2026\n"
            "Please make the payment before the due date to avoid charges."
        )
        email = create_mock_email(
            msg_id="email_bill_01",
            subject="Your Credit Card e-Statement: Total Amount Due",
            body_text=sample_body,
            sender_name="HDFC Bank Cards",
            sender_email="cards@hdfcbank.net",
        )
        parser = CreditCardBillParser()
        self.assertTrue(parser.can_parse(email))

        record = parser.parse(email)
        self.assertIsNotNone(record)
        self.assertEqual(record.amount, 14820.50)
        self.assertEqual(record.type, "bill")
        self.assertEqual(record.account_last4, "3311")
        self.assertEqual(record.date, "2026-10-22")
        self.assertEqual(record.category, "Bills")
        self.assertEqual(record.confidence, "high")


class TestCategorizer(unittest.TestCase):
    """Test suite for rule-based categorization and merchant overrides."""

    def setUp(self) -> None:
        self.categorizer = Categorizer()

    def test_standard_categories(self) -> None:
        """Verify keyword matching for standard categories."""
        self.assertEqual(self.categorizer.categorize("Swiggy"), "Food")
        self.assertEqual(self.categorizer.categorize("Blinkit"), "Groceries")
        self.assertEqual(self.categorizer.categorize("Uber India"), "Travel")
        self.assertEqual(self.categorizer.categorize("Amazon Seller"), "Shopping")
        self.assertEqual(self.categorizer.categorize("Netflix Subscription"), "Entertainment")
        self.assertEqual(self.categorizer.categorize("Zerodha Broking"), "Investments")
        self.assertEqual(self.categorizer.categorize("Electricity BESCOM"), "Bills")

    def test_manual_merchant_override(self) -> None:
        """Verify that manually overriding a merchant takes precedence."""
        # By default an unknown shop defaults to 'Other'
        self.assertEqual(self.categorizer.categorize("Local Corner Store"), "Other")

        # Set manual override
        self.categorizer.set_override("Local Corner Store", "Groceries")
        self.assertEqual(self.categorizer.categorize("Local Corner Store"), "Groceries")


class TestPipelineAndDeduplication(unittest.TestCase):
    """Test suite for pipeline deduplication logic."""

    def test_deduplication_filters_identical_records(self) -> None:
        """Verify deduplication using source_email_id + amount + date + merchant."""
        pipeline = ParsingPipeline(enable_llm_fallback=False)

        sample_body = (
            "Dear Customer, INR 250.00 has been debited from your A/c XX1234 "
            "on 10-Oct-2026 at ZOMATO."
        )
        email1 = create_mock_email(
            msg_id="email_dup_01",
            subject="Debit Alert",
            body_text=sample_body,
            sender_name="SBI",
            sender_email="alerts@sbi.co.in",
        )
        email2 = create_mock_email(
            msg_id="email_dup_01",  # Same email ID and details
            subject="Debit Alert",
            body_text=sample_body,
            sender_name="SBI",
            sender_email="alerts@sbi.co.in",
        )

        rec1 = pipeline.parse_message(email1)
        self.assertIsNotNone(rec1)

        # Second identical record must be dropped as duplicate
        rec2 = pipeline.parse_message(email2)
        self.assertIsNone(rec2)


class TestPydanticSchemaValidation(unittest.TestCase):
    """Test validation of TransactionRecord Pydantic model."""

    def test_valid_transaction_record(self) -> None:
        """Verify valid transaction creation."""
        rec = TransactionRecord(
            date="2026-10-10",
            amount=500.0,
            currency="INR",
            type="debit",
            merchant="Swiggy",
            account_last4="1234",
            category="Food",
            source_email_id="msg_123",
            confidence="high",
        )
        self.assertEqual(rec.amount, 500.0)
        self.assertEqual(rec.account_last4, "1234")
        self.assertTrue(len(rec.dedup_key) > 0)


if __name__ == "__main__":
    unittest.main()
