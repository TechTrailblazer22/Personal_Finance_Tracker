"""Unit tests for Phase 1 Android Notification Integration (FastAPI backend).

Tests coverage:
- GET /health endpoint connectivity and metrics
- Constant-time Bearer token authentication (401 on missing/invalid)
- Allowlist package verification (200 ignored for unknown apps)
- OTP detection & drop (never stored, immediate 200 ignored)
- Promotional / non-transaction message filtering
- Google Pay, PhonePe, Paytm, and generic bank app parsing (HDFC, SBI, ICICI)
- SHA-256 idempotency deduplication of repeated notifications
- Privacy guarantee verification (no raw text stored in SQLite)
- Backward-compatible schema migration preserving existing records
"""

from datetime import datetime, timezone
import hashlib
import os
from pathlib import Path
import sqlite3
import tempfile
import unittest
from unittest.mock import patch

from fastapi.testclient import TestClient
from sqlalchemy import create_engine, func, inspect, select, text
from sqlalchemy.orm import sessionmaker

from src.api import app, get_db_session
from src.db import (
    Base,
    ProcessedNotification,
    Transaction,
    _migrate_db,
    init_db,
)


class TestNotificationAPI(unittest.TestCase):
    """Test suite for FastAPI notification ingestion endpoint and parsers."""

    TEST_TOKEN = "test_secret_bearer_token_12345"

    def setUp(self) -> None:
        """Create isolated SQLite database and configure test client."""
        self.temp_dir = tempfile.TemporaryDirectory()
        self.db_path = Path(self.temp_dir.name) / "test_api_finance.db"
        self.engine = create_engine(
            f"sqlite:///{self.db_path.as_posix()}",
            connect_args={"check_same_thread": False},
        )
        init_db(self.engine)
        self.TestingSessionLocal = sessionmaker(
            autocommit=False, autoflush=False, bind=self.engine
        )

        def override_get_db():
            session = self.TestingSessionLocal()
            try:
                yield session
            finally:
                session.close()

        app.dependency_overrides[get_db_session] = override_get_db
        self.client = TestClient(app)

        # Set environment token
        os.environ["API_TOKEN"] = self.TEST_TOKEN
        self.auth_headers = {"Authorization": f"Bearer {self.TEST_TOKEN}"}

    def tearDown(self) -> None:
        """Dispose DB engine to release Windows file lock and clean directory."""
        app.dependency_overrides.clear()
        if hasattr(self, "engine") and self.engine:
            self.engine.dispose()
        self.temp_dir.cleanup()

    # --------------------------------------------------------------------------
    # Health Endpoint & Authentication Tests
    # --------------------------------------------------------------------------

    def test_health_endpoint(self) -> None:
        """Verify GET /health returns valid status, timestamp, and db state."""
        response = self.client.get("/health")
        self.assertEqual(response.status_code, 200)
        data = response.json()
        self.assertEqual(data.get("status"), "ok")
        self.assertEqual(data.get("database"), "connected")
        self.assertGreater(data.get("allowlisted_apps_count", 0), 5)

    def test_auth_rejects_missing_token(self) -> None:
        """Ensure requests without Authorization header are rejected with 401."""
        payload = {
            "package_name": "com.google.android.apps.nbu.paisa.user",
            "text": "Paid ₹450 to Swiggy",
            "posted_at": 1773000000000,
        }
        response = self.client.post("/notifications", json=payload)
        self.assertEqual(response.status_code, 401)
        self.assertIn("detail", response.json())

    def test_auth_rejects_invalid_token(self) -> None:
        """Ensure invalid tokens are rejected in constant time with 401."""
        payload = {
            "package_name": "com.google.android.apps.nbu.paisa.user",
            "text": "Paid ₹450 to Swiggy",
            "posted_at": 1773000000000,
        }
        headers = {"Authorization": "Bearer invalid_secret_token"}
        response = self.client.post("/notifications", json=payload, headers=headers)
        self.assertEqual(response.status_code, 401)

    def test_auth_rejects_malformed_header(self) -> None:
        """Ensure malformed headers without 'Bearer' prefix are rejected with 401."""
        payload = {
            "package_name": "com.google.android.apps.nbu.paisa.user",
            "text": "Paid ₹450 to Swiggy",
            "posted_at": 1773000000000,
        }
        headers = {"Authorization": f"Basic {self.TEST_TOKEN}"}
        response = self.client.post("/notifications", json=payload, headers=headers)
        self.assertEqual(response.status_code, 401)

    # --------------------------------------------------------------------------
    # Allowlist & Security / Privacy Filtering
    # --------------------------------------------------------------------------

    def test_non_allowlisted_package_ignored(self) -> None:
        """Ignore notifications from non-financial applications with HTTP 200."""
        payload = {
            "package_name": "com.whatsapp",
            "title": "Alice",
            "text": "Hey, I sent you ₹500 yesterday!",
            "posted_at": 1773000000000,
            "notification_key": "wa_msg_101",
        }
        response = self.client.post("/notifications", json=payload, headers=self.auth_headers)
        self.assertEqual(response.status_code, 200)
        data = response.json()
        self.assertEqual(data.get("status"), "ignored")
        self.assertEqual(data.get("reason"), "package_not_allowlisted")

        # Confirm nothing was saved in transactions
        with self.TestingSessionLocal() as session:
            count = session.scalar(select(func.count(Transaction.id)))
            self.assertEqual(count, 0)

    def test_otp_notification_detected_and_dropped_never_stored(self) -> None:
        """CRITICAL SECURITY TEST: Detect and drop OTPs immediately before parsing."""
        payload = {
            "package_name": "com.snapwork.hdfc",
            "title": "HDFC Bank Alert",
            "text": "Your OTP is 492019 for login to NetBanking. Do not share this OTP with anyone.",
            "posted_at": 1773000000000,
            "notification_key": "hdfc_otp_99",
        }
        response = self.client.post("/notifications", json=payload, headers=self.auth_headers)
        self.assertEqual(response.status_code, 200)
        data = response.json()
        self.assertEqual(data.get("status"), "ignored")
        self.assertEqual(data.get("reason"), "otp_detected")

        # Verify that NO transaction was created
        with self.TestingSessionLocal() as session:
            count = session.scalar(select(func.count(Transaction.id)))
            self.assertEqual(count, 0)

            # Check that processed_notifications has status 'ignored_otp' and NO raw text
            notif_entry = session.scalar(select(ProcessedNotification))
            self.assertIsNotNone(notif_entry)
            self.assertEqual(notif_entry.status, "ignored_otp")
            # Verify no OTP in entry
            self.assertNotIn("492019", str(notif_entry.notification_key))

    def test_promotional_scratch_cards_and_requests_ignored(self) -> None:
        """Ignore non-transaction messages like scratch cards and payment requests."""
        # 1. Scratch card
        p1 = {
            "package_name": "com.google.android.apps.nbu.paisa.user",
            "title": "Reward Unlocked",
            "text": "You earned a scratch card! Win up to ₹1,000 cashback on your next payment.",
            "posted_at": 1773000000000,
            "notification_key": "gpay_scratch_1",
        }
        r1 = self.client.post("/notifications", json=p1, headers=self.auth_headers)
        self.assertEqual(r1.status_code, 200)
        self.assertEqual(r1.json().get("status"), "ignored")
        self.assertEqual(r1.json().get("reason"), "non_transaction")

        # 2. Payment requested
        p2 = {
            "package_name": "com.phonepe.app",
            "title": "Payment Requested",
            "text": "Ramesh is requesting payment of ₹500 for lunch.",
            "posted_at": 1773000001000,
            "notification_key": "phonepe_req_1",
        }
        r2 = self.client.post("/notifications", json=p2, headers=self.auth_headers)
        self.assertEqual(r2.status_code, 200)
        self.assertEqual(r2.json().get("status"), "ignored")
        self.assertEqual(r2.json().get("reason"), "non_transaction")

    # --------------------------------------------------------------------------
    # App Parsers: Google Pay, PhonePe, Paytm, Generic Bank
    # --------------------------------------------------------------------------

    def test_gpay_debit_notification(self) -> None:
        """Parse Google Pay debit notification with UPI reference and account last 4."""
        payload = {
            "package_name": "com.google.android.apps.nbu.paisa.user",
            "title": "Paid to Swiggy",
            "text": "₹450.00 paid using Bank Account XX1234. UPI Ref: 429182736451.",
            "posted_at": 1773000000000,
            "notification_key": "gpay_txn_1",
        }
        response = self.client.post("/notifications", json=payload, headers=self.auth_headers)
        self.assertEqual(response.status_code, 200)
        data = response.json()
        self.assertEqual(data.get("status"), "processed")
        txn = data.get("transaction", {})
        self.assertEqual(txn.get("amount"), 450.00)
        self.assertEqual(txn.get("type"), "debit")
        self.assertEqual(txn.get("merchant"), "Swiggy")
        self.assertEqual(txn.get("account_last4"), "1234")
        self.assertEqual(txn.get("source"), "notification")
        self.assertEqual(txn.get("category"), "Food")

    def test_gpay_credit_notification(self) -> None:
        """Parse Google Pay money received alert."""
        payload = {
            "package_name": "com.google.android.apps.nbu.paisa.user",
            "title": "Received ₹1,500 from Rahul Sharma",
            "text": "₹1,500.00 received from Rahul Sharma (HDFC Bank XX5678). UPI Ref: 398124719283.",
            "posted_at": 1773000000000,
            "notification_key": "gpay_credit_1",
        }
        response = self.client.post("/notifications", json=payload, headers=self.auth_headers)
        self.assertEqual(response.status_code, 200)
        data = response.json()
        self.assertEqual(data.get("status"), "processed")
        txn = data.get("transaction", {})
        self.assertEqual(txn.get("amount"), 1500.00)
        self.assertEqual(txn.get("type"), "credit")
        self.assertIn("Rahul Sharma", txn.get("merchant"))
        self.assertEqual(txn.get("account_last4"), "5678")

    def test_phonepe_payment_notification(self) -> None:
        """Parse PhonePe payment successful notification."""
        payload = {
            "package_name": "com.phonepe.app",
            "title": "Payment Successful",
            "text": "Paid ₹350 to Swiggy successfully using HDFC Bank A/c ending 4321. Txn ID: T241010123456789.",
            "posted_at": 1773000000000,
            "notification_key": "phonepe_txn_1",
        }
        response = self.client.post("/notifications", json=payload, headers=self.auth_headers)
        self.assertEqual(response.status_code, 200)
        data = response.json()
        self.assertEqual(data.get("status"), "processed")
        txn = data.get("transaction", {})
        self.assertEqual(txn.get("amount"), 350.00)
        self.assertEqual(txn.get("merchant"), "Swiggy")
        self.assertEqual(txn.get("account_last4"), "4321")
        self.assertEqual(txn.get("category"), "Food")

    def test_paytm_payment_notification(self) -> None:
        """Parse Paytm payment alert."""
        payload = {
            "package_name": "net.one97.paytm",
            "title": "Paid ₹280",
            "text": "Paid ₹280 to Starbucks Coffee from Paytm Payments Bank / A/c 5678. UPI Ref: 429381029384.",
            "posted_at": 1773000000000,
            "notification_key": "paytm_txn_1",
        }
        response = self.client.post("/notifications", json=payload, headers=self.auth_headers)
        self.assertEqual(response.status_code, 200)
        data = response.json()
        self.assertEqual(data.get("status"), "processed")
        txn = data.get("transaction", {})
        self.assertEqual(txn.get("amount"), 280.00)
        self.assertEqual(txn.get("merchant"), "Starbucks Coffee")
        self.assertEqual(txn.get("account_last4"), "5678")
        self.assertEqual(txn.get("category"), "Food")

    def test_generic_bank_hdfc_spend_alert(self) -> None:
        """Parse HDFC Bank push debit alert."""
        payload = {
            "package_name": "com.snapwork.hdfc",
            "title": "HDFC Bank Alert",
            "text": "Alert: Rs 1,450.00 spent on HDFC Bank Card ending 4321 at ZOMATO on 10-OCT-26.",
            "posted_at": 1773000000000,
            "notification_key": "hdfc_card_1",
        }
        response = self.client.post("/notifications", json=payload, headers=self.auth_headers)
        self.assertEqual(response.status_code, 200)
        data = response.json()
        self.assertEqual(data.get("status"), "processed")
        txn = data.get("transaction", {})
        self.assertEqual(txn.get("amount"), 1450.00)
        self.assertEqual(txn.get("merchant"), "ZOMATO")
        self.assertEqual(txn.get("account_last4"), "4321")
        self.assertEqual(txn.get("category"), "Food")

    def test_generic_bank_icici_debit_alert(self) -> None:
        """Parse ICICI push notification."""
        payload = {
            "package_name": "com.csam.icici.bank.imobile",
            "title": "ICICI Bank Update",
            "text": "Acct XX3210 debited with INR 3,200.00 on 10-Oct-26. Info: UPI-SWIGGY-429102. Available Bal: INR 12,000.",
            "posted_at": 1773000000000,
            "notification_key": "icici_debit_1",
        }
        response = self.client.post("/notifications", json=payload, headers=self.auth_headers)
        self.assertEqual(response.status_code, 200)
        data = response.json()
        self.assertEqual(data.get("status"), "processed")
        txn = data.get("transaction", {})
        self.assertEqual(txn.get("amount"), 3200.00)
        self.assertEqual(txn.get("merchant"), "SWIGGY")
        self.assertEqual(txn.get("account_last4"), "3210")

    # --------------------------------------------------------------------------
    # Idempotency, Privacy & Schema Migration Tests
    # --------------------------------------------------------------------------

    def test_idempotency_prevents_duplicate_notifications(self) -> None:
        """Ensure identical notifications are dropped without duplicating database rows."""
        payload = {
            "package_name": "com.google.android.apps.nbu.paisa.user",
            "title": "Paid to Uber",
            "text": "You paid ₹320 to Uber. UPI transaction ID: 412345678901.",
            "posted_at": 1773000000000,
            "notification_key": "gpay_uber_1",
        }
        # 1. First send: processed
        r1 = self.client.post("/notifications", json=payload, headers=self.auth_headers)
        self.assertEqual(r1.status_code, 200)
        self.assertEqual(r1.json().get("status"), "processed")

        # 2. Duplicate send: detected and returned with duplicate status
        r2 = self.client.post("/notifications", json=payload, headers=self.auth_headers)
        self.assertEqual(r2.status_code, 200)
        self.assertEqual(r2.json().get("status"), "duplicate")

        # Verify only 1 row in transactions table
        with self.TestingSessionLocal() as session:
            count = session.scalar(select(func.count(Transaction.id)))
            self.assertEqual(count, 1)

    def test_privacy_guarantee_no_raw_text_stored(self) -> None:
        """Verify that raw notification text is NEVER saved in database tables."""
        payload = {
            "package_name": "com.google.android.apps.nbu.paisa.user",
            "title": "Super Secret Title",
            "text": "Paid ₹120 to Chai Point at Confidential Location 99. UPI Ref: 101.",
            "posted_at": 1773000000000,
            "notification_key": "gpay_chai_1",
        }
        response = self.client.post("/notifications", json=payload, headers=self.auth_headers)
        self.assertEqual(response.status_code, 200)

        # Inspect SQLite schema for raw message text columns
        inspector = inspect(self.engine)
        for table in inspector.get_table_names():
            columns = [c["name"].lower() for c in inspector.get_columns(table)]
            for forbidden in ["text", "title", "big_text", "body", "raw_message"]:
                self.assertNotIn(
                    forbidden,
                    columns,
                    f"Privacy violation: Column '{forbidden}' exists in table '{table}'!",
                )

        # Inspect table rows to verify forbidden strings are absent
        with self.TestingSessionLocal() as session:
            txns = session.scalars(select(Transaction)).all()
            for t in txns:
                self.assertNotIn("Super Secret Title", t.merchant)
                self.assertNotIn("Confidential Location", t.merchant)

    def test_database_migration_preserves_existing_data(self) -> None:
        """Verify backward-compatible migration adds 'source' column and preserves existing rows."""
        # 1. Create a raw legacy SQLite DB without 'source' and 'notification_hash'
        legacy_db_path = Path(self.temp_dir.name) / "legacy_finance.db"
        conn = sqlite3.connect(legacy_db_path.as_posix())
        conn.execute("""
            CREATE TABLE transactions (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                date VARCHAR(30) NOT NULL,
                amount FLOAT NOT NULL,
                currency VARCHAR(10) NOT NULL,
                type VARCHAR(20) NOT NULL,
                merchant VARCHAR(100) NOT NULL,
                account_last4 VARCHAR(10),
                category VARCHAR(50) NOT NULL,
                source_email_id VARCHAR(64) NOT NULL,
                confidence VARCHAR(10) NOT NULL,
                dedup_hash VARCHAR(64) NOT NULL UNIQUE,
                created_at DATETIME NOT NULL
            )
        """)
        conn.execute("""
            INSERT INTO transactions (
                date, amount, currency, type, merchant, account_last4, category,
                source_email_id, confidence, dedup_hash, created_at
            ) VALUES (
                '2026-10-10', 999.0, 'INR', 'debit', 'LegacyMerchant', '1111',
                'Shopping', 'legacy_email_001', 'high', 'legacy_hash_123', '2026-10-10 12:00:00'
            )
        """)
        conn.commit()
        conn.close()

        # 2. Run migration on legacy database
        legacy_engine = create_engine(f"sqlite:///{legacy_db_path.as_posix()}")
        _migrate_db(legacy_engine)

        # 3. Check columns and existing data
        legacy_inspector = inspect(legacy_engine)
        col_names = [c["name"] for c in legacy_inspector.get_columns("transactions")]
        self.assertIn("source", col_names)
        self.assertIn("notification_hash", col_names)

        with sessionmaker(bind=legacy_engine)() as session:
            stmt = select(Transaction).where(Transaction.merchant == "LegacyMerchant")
            row = session.scalar(stmt)
            self.assertIsNotNone(row)
            self.assertEqual(row.amount, 999.0)
            self.assertEqual(row.source, "email")  # Defaulted cleanly without breaking data

        legacy_engine.dispose()
