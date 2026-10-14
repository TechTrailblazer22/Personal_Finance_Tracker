"""Unit tests for Phase 3 SQLite database storage, privacy guarantees, and data wiping."""

from pathlib import Path
import tempfile
import unittest

from sqlalchemy import create_engine, func, inspect, select
from sqlalchemy.orm import sessionmaker

from src.db import (
    Base,
    Bill,
    Investment,
    ProcessedEmail,
    Subscription,
    Transaction,
    get_all_transactions,
    get_pending_bills,
    init_db,
    is_email_processed,
    record_processed_email,
    save_bill_from_record,
    save_investment_from_record,
    save_transaction,
    wipe_all_data,
)
from src.models import TransactionRecord


class TestDatabaseStorageAndPrivacy(unittest.TestCase):
    """Test suite for SQLite models, privacy checks, and CRUD operations."""

    def setUp(self) -> None:
        """Create a temporary SQLite database for isolated test execution."""
        self.temp_dir = tempfile.TemporaryDirectory()
        self.db_path = Path(self.temp_dir.name) / "test_finance.db"
        self.db_url = f"sqlite:///{self.db_path.as_posix()}"
        self.engine = create_engine(self.db_url)
        Base.metadata.create_all(bind=self.engine)
        self.SessionLocal = sessionmaker(bind=self.engine)

    def tearDown(self) -> None:
        """Clean up temporary database and release Windows file locks."""
        if hasattr(self, "engine") and self.engine:
            self.engine.dispose()
        self.temp_dir.cleanup()

    def test_tables_created(self) -> None:
        """Verify that all 5 required tables exist in database schema."""
        inspector = inspect(self.engine)
        table_names = set(inspector.get_table_names())
        required_tables = {"transactions", "subscriptions", "bills", "investments", "processed_emails"}
        self.assertTrue(required_tables.issubset(table_names))

    def test_privacy_guarantee_no_raw_bodies_stored(self) -> None:
        """CRITICAL PRIVACY CHECK: Ensure NO table has raw body or HTML storage columns."""
        inspector = inspect(self.engine)
        for table in ["transactions", "subscriptions", "bills", "investments", "processed_emails"]:
            columns = [col["name"].lower() for col in inspector.get_columns(table)]
            # Verify no body or raw email payload fields exist
            for forbidden in ["body", "body_text", "body_html", "raw_email", "email_content", "payload"]:
                self.assertNotIn(
                    forbidden,
                    columns,
                    f"Privacy violation: Column '{forbidden}' found in table '{table}'!",
                )

    def test_save_transaction_and_deduplication(self) -> None:
        """Verify transaction saving and dedup hash uniqueness."""
        rec = TransactionRecord(
            date="2026-10-10",
            amount=1450.00,
            currency="INR",
            type="debit",
            merchant="Swiggy",
            account_last4="4321",
            category="Food",
            source_email_id="email_test_101",
            confidence="high",
        )

        with self.SessionLocal() as session:
            # 1. First save must succeed
            txn1 = save_transaction(session, rec)
            session.commit()
            self.assertIsNotNone(txn1)
            self.assertEqual(txn1.amount, 1450.00)
            self.assertEqual(txn1.category, "Food")

            # 2. Duplicate attempt must return None
            txn2 = save_transaction(session, rec)
            self.assertIsNone(txn2)

            # Total rows in transactions table must still be 1
            count = session.scalar(select(func.count(Transaction.id)))
            self.assertEqual(count, 1)

    def test_save_bill_and_investment(self) -> None:
        """Verify saving bill and investment records."""
        bill_rec = TransactionRecord(
            date="2026-10-25",
            amount=12500.00,
            currency="INR",
            type="bill",
            merchant="HDFC Credit Card Bill",
            account_last4="8811",
            category="Bills",
            source_email_id="email_bill_99",
            confidence="high",
            extra_details={"due_date": "2026-10-25", "minimum_amount_due": 1000.00},
        )

        inv_rec = TransactionRecord(
            date="2026-10-05",
            amount=5000.00,
            currency="INR",
            type="investment",
            merchant="Zerodha",
            category="Investments",
            source_email_id="email_inv_88",
            confidence="high",
        )

        with self.SessionLocal() as session:
            bill = save_bill_from_record(session, bill_rec)
            inv = save_investment_from_record(session, inv_rec)
            session.commit()

            self.assertIsNotNone(bill)
            self.assertEqual(bill.amount_due, 12500.00)
            self.assertEqual(bill.due_date, "2026-10-25")
            self.assertEqual(bill.status, "pending")

            self.assertIsNotNone(inv)
            self.assertEqual(inv.institution, "Zerodha")
            self.assertEqual(inv.amount, 5000.00)

            # Query helpers
            pending = get_pending_bills(session)
            self.assertEqual(len(pending), 1)

    def test_processed_email_tracking(self) -> None:
        """Verify tracking of processed email IDs."""
        with self.SessionLocal() as session:
            self.assertFalse(is_email_processed(session, "msg_xyz"))

            record_processed_email(
                session=session,
                email_id="msg_xyz",
                internal_date_ms=1791621792000,
                received_date="2026-10-10T10:00:00Z",
                sender_email="alerts@hdfcbank.net",
                subject="Debit alert",
                status="parsed",
            )
            session.commit()

            self.assertTrue(is_email_processed(session, "msg_xyz"))

    def test_wipe_all_data(self) -> None:
        """Verify one-step wipe command purges all records and resets tables."""
        with self.SessionLocal() as session:
            rec = TransactionRecord(
                date="2026-10-10",
                amount=500.00,
                currency="INR",
                type="debit",
                merchant="Uber",
                category="Travel",
                source_email_id="msg_wipe_01",
            )
            save_transaction(session, rec)
            record_processed_email(
                session=session,
                email_id="msg_wipe_01",
                internal_date_ms=1791621792000,
                received_date="2026-10-10",
                sender_email="uber@uber.com",
                subject="Trip receipt",
                status="parsed",
            )
            session.commit()

            # Confirm records exist
            self.assertEqual(session.scalar(select(func.count(Transaction.id))), 1)
            self.assertEqual(session.scalar(select(func.count(ProcessedEmail.id))), 1)

        # Release session / engine handles before wipe
        self.engine.dispose()

        # Execute wipe
        wipe_all_data(db_path=self.db_path)

        # Reconnect to verify tables are completely empty
        self.engine = create_engine(self.db_url)
        self.SessionLocal = sessionmaker(bind=self.engine)

        with self.SessionLocal() as session:
            self.assertEqual(session.scalar(select(func.count(Transaction.id))), 0)
            self.assertEqual(session.scalar(select(func.count(ProcessedEmail.id))), 0)
            self.assertEqual(session.scalar(select(func.count(Bill.id))), 0)


if __name__ == "__main__":
    unittest.main()
