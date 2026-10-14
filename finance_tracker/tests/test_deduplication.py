"""Unit tests for Phase 2: Cross-Source Financial Transaction Deduplication.

Tests verify:
1. Notification + email duplicate merging (1 row kept, sources="email, notification").
2. Email + notification duplicate merging (reverse order).
3. Repeated notification duplicate prevention (same hash / notification_key).
4. Two genuinely different payments of the same amount within minutes (Swiggy vs Netflix).
5. Two identical payments outside the +/- 10 minute window (both kept).
6. Fuzzy merchant similarity matching (e.g. Swiggy vs Swiggy Bangalore).
7. Field merging prioritizing reference numbers and higher confidence.
"""

from datetime import datetime, timezone
from pathlib import Path
import tempfile
import unittest

from sqlalchemy import create_engine, func, select
from sqlalchemy.orm import sessionmaker

from src.db import Base, Transaction, init_db
from src.deduplicator import (
    calculate_merchant_similarity,
    deduplicate_and_save,
    find_matching_transaction,
    is_within_time_window,
    merge_transaction,
    parse_datetime_flexible,
)
from src.models import TransactionRecord


class TestCrossSourceDeduplication(unittest.TestCase):
    """Test suite for cross-source deduplication matching and merging rules."""

    def setUp(self) -> None:
        """Create isolated SQLite database for testing."""
        self.temp_dir = tempfile.TemporaryDirectory()
        self.db_path = Path(self.temp_dir.name) / "test_dedupe.db"
        self.engine = create_engine(
            f"sqlite:///{self.db_path.as_posix()}",
            connect_args={"check_same_thread": False},
        )
        init_db(self.engine)
        self.SessionLocal = sessionmaker(
            autocommit=False, autoflush=False, bind=self.engine
        )

    def tearDown(self) -> None:
        """Release Windows file locks and clean temp directory."""
        if hasattr(self, "engine") and self.engine:
            self.engine.dispose()
        self.temp_dir.cleanup()

    # --------------------------------------------------------------------------
    # 1. Notification + Email Duplicate Merging
    # --------------------------------------------------------------------------

    def test_notification_then_email_duplicate_merges_into_one_row(self) -> None:
        """A payment arrives first via GPay notification, then via Gmail confirmation email.

        Must keep exactly 1 row, merge sources into 'email, notification',
        and retain UPI reference.
        """
        # 1. GPay notification arrives at 14:30:00
        notif_rec = TransactionRecord(
            date="2026-10-10T14:30:00",
            amount=450.00,
            currency="INR",
            type="debit",
            merchant="Swiggy",
            account_last4="1234",
            category="Food",
            source="notification",
            sources="notification",
            notification_hash="notif_hash_450_swiggy",
            upi_ref="429182736451",
            confidence="high",
            extra_details={"upi_ref": "429182736451", "posted_at_ms": 1773000000000},
        )

        with self.SessionLocal() as session:
            txn1, merged1 = deduplicate_and_save(session, notif_rec)
            session.commit()
            self.assertFalse(merged1)
            self.assertEqual(txn1.source, "notification")
            self.assertEqual(txn1.sources, "notification")
            self.assertEqual(txn1.upi_ref, "429182736451")

        # 2. Email alert arrives 2 minutes later at 14:32:00
        email_rec = TransactionRecord(
            date="2026-10-10T14:32:00",
            amount=450.00,
            currency="INR",
            type="debit",
            merchant="Swiggy",
            account_last4="1234",
            category="Food",
            source="email",
            sources="email",
            source_email_id="gmail_msg_swiggy_450",
            upi_ref="429182736451",
            confidence="high",
            extra_details={"utr": "429182736451"},
        )

        with self.SessionLocal() as session:
            txn2, merged2 = deduplicate_and_save(session, email_rec)
            session.commit()

            # Must report as merged
            self.assertTrue(merged2)
            self.assertEqual(txn2.id, txn1.id)
            self.assertEqual(txn2.source, "both")
            self.assertIn("email", txn2.sources)
            self.assertIn("notification", txn2.sources)
            self.assertEqual(txn2.upi_ref, "429182736451")
            self.assertEqual(txn2.source_email_id, "gmail_msg_swiggy_450")
            self.assertEqual(txn2.notification_hash, "notif_hash_450_swiggy")

            # Database must have exactly ONE row
            total_count = session.scalar(select(func.count(Transaction.id)))
            self.assertEqual(total_count, 1)

    # --------------------------------------------------------------------------
    # 2. Email + Notification Duplicate Merging (Reverse Order)
    # --------------------------------------------------------------------------

    def test_email_then_notification_duplicate_merges_into_one_row(self) -> None:
        """A payment is fetched first from Gmail, then received via push notification."""
        email_rec = TransactionRecord(
            date="2026-10-10T10:00:00",
            amount=1200.00,
            currency="INR",
            type="debit",
            merchant="Amazon India",
            account_last4="5678",
            category="Shopping",
            source="email",
            sources="email",
            source_email_id="gmail_msg_amazon_1200",
            confidence="high",
        )

        with self.SessionLocal() as session:
            txn1, merged1 = deduplicate_and_save(session, email_rec)
            session.commit()
            self.assertFalse(merged1)
            self.assertEqual(txn1.source, "email")

        # Notification arrives 4 minutes later
        notif_rec = TransactionRecord(
            date="2026-10-10T10:04:00",
            amount=1200.00,
            currency="INR",
            type="debit",
            merchant="Amazon",
            account_last4="5678",
            category="Shopping",
            source="notification",
            sources="notification",
            notification_hash="notif_hash_amazon_1200",
            upi_ref="981029384712",
            confidence="high",
        )

        with self.SessionLocal() as session:
            txn2, merged2 = deduplicate_and_save(session, notif_rec)
            session.commit()

            self.assertTrue(merged2)
            self.assertEqual(txn2.id, txn1.id)
            self.assertEqual(txn2.source, "both")
            self.assertEqual(txn2.upi_ref, "981029384712")

            total_count = session.scalar(select(func.count(Transaction.id)))
            self.assertEqual(total_count, 1)

    # --------------------------------------------------------------------------
    # 3. Repeated Notification (Same hash / notification_key)
    # --------------------------------------------------------------------------

    def test_repeated_notification_handled_without_duplicate_row(self) -> None:
        """The same Android notification posted twice must not create 2 rows."""
        notif_rec = TransactionRecord(
            date="2026-10-10T16:00:00",
            amount=250.00,
            currency="INR",
            type="debit",
            merchant="Starbucks",
            account_last4="9012",
            source="notification",
            notification_hash="hash_starbucks_250",
            extra_details={"notification_key": "notif_key_sb_01"},
        )

        with self.SessionLocal() as session:
            txn1, m1 = deduplicate_and_save(session, notif_rec)
            session.commit()
            self.assertFalse(m1)

            # Re-post same notification
            txn2, m2 = deduplicate_and_save(session, notif_rec)
            session.commit()
            self.assertTrue(m2)
            self.assertEqual(txn1.id, txn2.id)

            total_count = session.scalar(select(func.count(Transaction.id)))
            self.assertEqual(total_count, 1)

    # --------------------------------------------------------------------------
    # 4. Two Genuinely Different Payments of Same Amount Within Minutes
    # --------------------------------------------------------------------------

    def test_two_different_payments_same_amount_within_minutes_not_merged(self) -> None:
        """CRITICAL EDGE CASE: User spends ₹500 at Swiggy, then ₹500 at Netflix 2 minutes later.

        Both have amount=500.0, type=debit, and are within 2 minutes.
        Since merchants are completely distinct (Swiggy vs Netflix) and UPI refs differ,
        they MUST NOT be merged and must create 2 distinct rows.
        """
        # 1. ₹500 at Swiggy (Food) at 14:30:00
        swiggy_rec = TransactionRecord(
            date="2026-10-10T14:30:00",
            amount=500.00,
            currency="INR",
            type="debit",
            merchant="Swiggy",
            account_last4="1234",
            category="Food",
            source="notification",
            sources="notification",
            notification_hash="hash_swiggy_500",
            upi_ref="UPI_REF_SWIGGY_500",
        )

        # 2. ₹500 at Netflix (Subscriptions) at 14:32:00 (2 minutes later on same card)
        netflix_rec = TransactionRecord(
            date="2026-10-10T14:32:00",
            amount=500.00,
            currency="INR",
            type="debit",
            merchant="Netflix",
            account_last4="1234",
            category="Subscriptions",
            source="notification",
            sources="notification",
            notification_hash="hash_netflix_500",
            upi_ref="UPI_REF_NETFLIX_500",
        )

        with self.SessionLocal() as session:
            t1, m1 = deduplicate_and_save(session, swiggy_rec)
            session.commit()
            self.assertFalse(m1)

            t2, m2 = deduplicate_and_save(session, netflix_rec)
            session.commit()
            self.assertFalse(m2)  # MUST NOT BE MERGED

            self.assertNotEqual(t1.id, t2.id)

            # Database MUST have 2 distinct rows
            total_count = session.scalar(select(func.count(Transaction.id)))
            self.assertEqual(total_count, 2)

            merchants = {t.merchant for t in session.scalars(select(Transaction)).all()}
            self.assertEqual(merchants, {"Swiggy", "Netflix"})

    # --------------------------------------------------------------------------
    # 5. Two Payments of Same Amount Outside 10-Minute Window
    # --------------------------------------------------------------------------

    def test_two_payments_same_merchant_outside_window_not_merged(self) -> None:
        """Two ₹500 payments to Swiggy 2 hours apart must not be merged."""
        p1 = TransactionRecord(
            date="2026-10-10T12:00:00",
            amount=500.00,
            currency="INR",
            type="debit",
            merchant="Swiggy",
            account_last4="1234",
            source="notification",
            notification_hash="hash_lunch_500",
        )
        p2 = TransactionRecord(
            date="2026-10-10T14:30:00",  # 2.5 hours later
            amount=500.00,
            currency="INR",
            type="debit",
            merchant="Swiggy",
            account_last4="1234",
            source="notification",
            notification_hash="hash_dinner_500",
        )

        with self.SessionLocal() as session:
            t1, m1 = deduplicate_and_save(session, p1)
            session.commit()
            t2, m2 = deduplicate_and_save(session, p2)
            session.commit()

            self.assertFalse(m1)
            self.assertFalse(m2)
            self.assertNotEqual(t1.id, t2.id)

            total_count = session.scalar(select(func.count(Transaction.id)))
            self.assertEqual(total_count, 2)

    # --------------------------------------------------------------------------
    # 6. Merchant Similarity Fuzzy Matching
    # --------------------------------------------------------------------------

    def test_merchant_similarity_fuzzy_matching(self) -> None:
        """Verify fuzzy similarity recognizes common merchant name variants."""
        # Substrings and corporate suffixes
        self.assertGreaterEqual(
            calculate_merchant_similarity("Swiggy", "Swiggy Bangalore"), 0.6
        )
        self.assertGreaterEqual(
            calculate_merchant_similarity("Zomato", "Zomato Media Pvt Ltd"), 0.6
        )
        self.assertGreaterEqual(
            calculate_merchant_similarity("BookMyShow", "Book My Show"), 0.6
        )
        self.assertGreaterEqual(
            calculate_merchant_similarity("Uber India Systems", "Uber"), 0.6
        )

        # Genuinely different merchants must have low similarity
        self.assertLess(
            calculate_merchant_similarity("Swiggy", "Netflix"), 0.3
        )
        self.assertLess(
            calculate_merchant_similarity("Zomato", "Uber"), 0.3
        )

    # --------------------------------------------------------------------------
    # 7. Field Merging Prefers Reference Number & Higher Confidence
    # --------------------------------------------------------------------------

    def test_merge_prefers_reference_number_and_higher_confidence(self) -> None:
        """Low-confidence fallback record is upgraded when high-confidence alert arrives."""
        # Initial low-confidence record (e.g. from LLM fallback with generic name)
        low_rec = TransactionRecord(
            date="2026-10-10T11:00:00",
            amount=850.00,
            currency="INR",
            type="debit",
            merchant="Unknown Merchant",
            account_last4="4321",
            category="Other",
            source="email",
            confidence="low",
            source_email_id="email_llm_fallback_01",
        )

        with self.SessionLocal() as session:
            t1, _ = deduplicate_and_save(session, low_rec)
            session.commit()
            self.assertEqual(t1.confidence, "low")
            self.assertEqual(t1.merchant, "Unknown Merchant")
            self.assertIsNone(t1.upi_ref)

        # High-confidence notification with specific merchant and UPI ref arrives
        high_rec = TransactionRecord(
            date="2026-10-10T11:03:00",
            amount=850.00,
            currency="INR",
            type="debit",
            merchant="Decathlon",
            account_last4="4321",
            category="Shopping",
            source="notification",
            confidence="high",
            upi_ref="UPI888777666",
            notification_hash="hash_decathlon_850",
        )

        with self.SessionLocal() as session:
            t2, merged = deduplicate_and_save(session, high_rec)
            session.commit()

            self.assertTrue(merged)
            self.assertEqual(t2.id, t1.id)
            # Upgraded confidence and merchant
            self.assertEqual(t2.confidence, "high")
            self.assertEqual(t2.merchant, "Decathlon")
            self.assertEqual(t2.category, "Shopping")
            self.assertEqual(t2.upi_ref, "UPI888777666")
            self.assertEqual(t2.source, "both")

            total_count = session.scalar(select(func.count(Transaction.id)))
            self.assertEqual(total_count, 1)
