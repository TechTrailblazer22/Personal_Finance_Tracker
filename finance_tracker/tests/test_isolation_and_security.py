"""Tests for multi-user data isolation, token hardening, the sandboxed AI chat and SQL-side filtering."""

from datetime import datetime, timedelta, timezone
import os
from pathlib import Path
import sqlite3
import tempfile
import unittest
from unittest.mock import MagicMock, patch

from fastapi import HTTPException
from fastapi.testclient import TestClient
import jwt
from sqlalchemy import create_engine, select, text
from sqlalchemy.orm import sessionmaker

from src import auth
from src.api import app, get_db_session, run_sandboxed_query
from src.auth import create_access_token, decode_user_payload
from src.db import Bill, Transaction, User, _migrate_db, init_db
from src.insights import InsightsEngine

USER_A = {"sub": "local|a@example.com", "email": "a@example.com", "name": "A"}
USER_B = {"sub": "local|b@example.com", "email": "b@example.com", "name": "B"}


def _bearer(user: dict) -> dict:
    return {"Authorization": f"Bearer {create_access_token(user)}"}


class IsolationTestCase(unittest.TestCase):
    """Base class: isolated file-backed database wired into the FastAPI app."""

    def setUp(self) -> None:
        self.temp_dir = tempfile.TemporaryDirectory()
        self.db_path = Path(self.temp_dir.name) / "isolation.db"
        self.engine = create_engine(
            f"sqlite:///{self.db_path.as_posix()}",
            connect_args={"check_same_thread": False},
        )
        init_db(self.engine)
        self.Session = sessionmaker(autocommit=False, autoflush=False, bind=self.engine)

        def override_get_db():
            session = self.Session()
            try:
                yield session
            finally:
                session.close()

        app.dependency_overrides[get_db_session] = override_get_db
        self.client = TestClient(app)

        self.env = patch.dict(os.environ, {"API_TOKEN": "iso_test_token", "OWNER_EMAIL": ""})
        self.env.start()
        # sign-in bookkeeping must use this test database too, not the developer's real one
        self.auth_db = patch("src.auth._get_session_factory", return_value=self.Session)
        self.auth_db.start()
        self.today = datetime.now(timezone.utc).strftime("%Y-%m-%d")

    def tearDown(self) -> None:
        self.auth_db.stop()
        self.env.stop()
        app.dependency_overrides.clear()
        self.engine.dispose()
        self.temp_dir.cleanup()

    def add_txn(self, user_id: str, merchant: str, amount: float = 100.0, **kw) -> int:
        with self.Session() as s:
            t = Transaction(
                user_id=user_id,
                date=kw.pop("date", self.today),
                amount=amount,
                type=kw.pop("type", "debit"),
                merchant=merchant,
                category=kw.pop("category", "Other"),
                source=kw.pop("source", "notification"),
                sources=kw.pop("sources", "notification"),
                account_last4=kw.pop("account_last4", None),
                is_card=kw.pop("is_card", False),
                dedup_hash=f"{user_id}|{merchant}|{amount}|{kw.get('n', '')}|{datetime.now().timestamp()}",
            )
            s.add(t)
            s.commit()
            return t.id


class TestUserIsolation(IsolationTestCase):
    def test_users_only_see_their_own_rows(self) -> None:
        self.add_txn(USER_A["sub"], "AlphaMart")
        self.add_txn(USER_B["sub"], "BetaMart")
        a = self.client.get("/api/transactions", headers=_bearer(USER_A)).json()
        self.assertEqual([i["merchant"] for i in a["items"]], ["AlphaMart"])
        b = self.client.get("/api/transactions", headers=_bearer(USER_B)).json()
        self.assertEqual([i["merchant"] for i in b["items"]], ["BetaMart"])

    def test_legacy_rows_visible_to_everyone_without_owner_email(self) -> None:
        self.add_txn("default_user", "LegacyShop")
        merchants = [i["merchant"] for i in self.client.get("/api/transactions", headers=_bearer(USER_B)).json()["items"]]
        self.assertIn("LegacyShop", merchants)

    def test_legacy_rows_restricted_to_owner_when_configured(self) -> None:
        self.add_txn("default_user", "LegacyShop")
        with patch.dict(os.environ, {"OWNER_EMAIL": "a@example.com"}):
            owner = self.client.get("/api/transactions", headers=_bearer(USER_A)).json()["items"]
            other = self.client.get("/api/transactions", headers=_bearer(USER_B)).json()["items"]
        self.assertEqual([i["merchant"] for i in owner], ["LegacyShop"])
        self.assertEqual(other, [])

    def test_cannot_edit_another_users_transaction_or_bill(self) -> None:
        txn_id = self.add_txn(USER_B["sub"], "BetaMart")
        res = self.client.put(
            f"/api/transactions/{txn_id}/category", json={"category": "Food"}, headers=_bearer(USER_A)
        )
        self.assertEqual(res.status_code, 404)
        with self.Session() as s:
            self.assertEqual(s.get(Transaction, txn_id).category, "Other")

        with self.Session() as s:
            bill = Bill(user_id=USER_B["sub"], biller_name="B Card", amount_due=10, due_date="2030-01-01", source_email_id="b1")
            s.add(bill)
            s.commit()
            bill_id = bill.id
        res = self.client.put(f"/api/bills/{bill_id}/pay", headers=_bearer(USER_A))
        self.assertEqual(res.status_code, 404)
        res = self.client.put(f"/api/bills/{bill_id}/pay", headers=_bearer(USER_B))
        self.assertEqual(res.status_code, 200)

    def test_gmail_sync_blocked_for_non_owner(self) -> None:
        with patch.dict(os.environ, {"OWNER_EMAIL": "a@example.com"}):
            res = self.client.post("/api/sync/gmail", headers=_bearer(USER_B))
        self.assertEqual(res.status_code, 403)

    def test_overview_pending_bills_and_insights_are_scoped(self) -> None:
        with self.Session() as s:
            s.add(Bill(user_id=USER_B["sub"], biller_name="B Card", amount_due=10, due_date=self.today, source_email_id="b2"))
            s.commit()
        overview = self.client.get("/api/analytics/overview", headers=_bearer(USER_A)).json()
        self.assertEqual(overview["kpis"]["pending_bills"], 0)

        self.add_txn(USER_B["sub"], "BetaMart", 500.0, category="Food")
        with self.Session() as s:
            only_a = InsightsEngine(s, user_ids=[USER_A["sub"]]).get_monthly_spend_by_category()
            only_b = InsightsEngine(s, user_ids=[USER_B["sub"]]).get_monthly_spend_by_category()
        self.assertEqual(only_a, [])
        self.assertEqual(sum(c.current_spend for c in only_b), 500.0)

    def test_health_counts_are_scoped_to_signed_in_user(self) -> None:
        self.add_txn(USER_A["sub"], "AlphaMart")
        self.add_txn(USER_B["sub"], "BetaMart")
        self.add_txn(USER_B["sub"], "BetaMart2")
        self.assertEqual(self.client.get("/api/health", headers=_bearer(USER_A)).json()["stats"]["transactions"], 1)
        self.assertEqual(self.client.get("/api/health", headers=_bearer(USER_B)).json()["stats"]["transactions"], 2)
        # Unauthenticated probes (Docker/Render health checks) still work
        self.assertEqual(self.client.get("/api/health").status_code, 200)


class TestPhoneIngestionAttribution(IsolationTestCase):
    PAYLOAD = {
        "package_name": "com.csam.icici.bank.imobile",
        "title": "ICICI Bank Update",
        "text": "Acct XX3210 debited with INR 3,200.00 on 10-Oct-26. Info: UPI-SWIGGY-429102. Available Bal: INR 12,000.",
        "posted_at": 1773000000000,
        "notification_key": "k1",
    }

    def _register(self, user: dict) -> None:
        with self.Session() as s:
            s.add(User(auth0_id=user["sub"], email=user["email"], name=user["name"], provider="local"))
            s.commit()

    def _post(self, user_id: str):
        body = {**self.PAYLOAD, "user_id": user_id}
        return self.client.post("/notifications", json=body, headers={"Authorization": "Bearer iso_test_token"})

    def test_email_user_id_is_resolved_to_account_id(self) -> None:
        self._register(USER_A)
        res = self._post("A@Example.com")
        self.assertEqual(res.json()["status"], "processed")
        with self.Session() as s:
            self.assertEqual(s.scalar(select(Transaction.user_id)), USER_A["sub"])
        mine = self.client.get("/api/transactions", headers=_bearer(USER_A)).json()["items"]
        self.assertEqual(len(mine), 1)

    def test_identical_alerts_for_two_accounts_are_both_kept(self) -> None:
        self._register(USER_A)
        self._register(USER_B)
        self.assertEqual(self._post("a@example.com").json()["status"], "processed")
        self.assertEqual(self._post("b@example.com").json()["status"], "processed")
        with self.Session() as s:
            owners = sorted(s.scalars(select(Transaction.user_id)).all())
        self.assertEqual(owners, [USER_A["sub"], USER_B["sub"]])

    def test_migration_reattributes_email_user_ids(self) -> None:
        self._register(USER_A)
        self.add_txn("a@example.com", "OldPhoneRow")
        self.add_txn("nobody@example.com", "Unregistered")
        _migrate_db(self.engine)
        with self.Session() as s:
            rows = dict(s.execute(select(Transaction.merchant, Transaction.user_id)).all())
        self.assertEqual(rows["OldPhoneRow"], USER_A["sub"])
        self.assertEqual(rows["Unregistered"], "nobody@example.com")


class TestTransactionFiltering(IsolationTestCase):
    def test_sql_filters_and_pagination(self) -> None:
        for i in range(5):
            self.add_txn(USER_A["sub"], f"Cafe {i}", 50 + i, category="Food", n=i)
        self.add_txn(USER_A["sub"], "Salary Co", 9000, type="credit", sources="email", source="email", date="2020-01-15")
        self.add_txn(USER_A["sub"], "Stmt Row", 70, sources="statement", source="statement")
        h = _bearer(USER_A)

        page = self.client.get("/api/transactions?limit=2&offset=0", headers=h).json()
        self.assertEqual((page["total"], len(page["items"])), (7, 2))
        self.assertEqual(self.client.get("/api/transactions?type=credit", headers=h).json()["total"], 1)
        self.assertEqual(self.client.get("/api/transactions?category=food", headers=h).json()["total"], 5)
        self.assertEqual(self.client.get("/api/transactions?q=salary", headers=h).json()["total"], 1)
        self.assertEqual(self.client.get("/api/transactions?month=2020-01", headers=h).json()["total"], 1)
        self.assertEqual(self.client.get("/api/transactions?source=statement", headers=h).json()["total"], 1)
        self.assertEqual(self.client.get("/api/transactions?source=email", headers=h).json()["total"], 1)
        # % and _ in search terms must be literal, not wildcards
        self.assertEqual(self.client.get("/api/transactions?q=%25", headers=h).json()["total"], 0)

    def test_week_filter_still_works(self) -> None:
        self.add_txn(USER_A["sub"], "ThisWeek")
        self.add_txn(USER_A["sub"], "LongAgo", date="2020-01-15")
        h = _bearer(USER_A)
        week_key = self.client.get("/api/transactions", headers=h).json()["items"][0]["week_key"]
        res = self.client.get(f"/api/transactions?week={week_key}", headers=h).json()
        self.assertEqual([i["merchant"] for i in res["items"]], ["ThisWeek"])

    def test_response_exposes_categories_for_the_ui(self) -> None:
        data = self.client.get("/api/transactions", headers=_bearer(USER_A)).json()
        self.assertIn("Food", data["categories"])


class TestChatSandbox(IsolationTestCase):
    def setUp(self) -> None:
        super().setUp()
        self.add_txn(USER_A["sub"], "AlphaMart", 111)
        self.add_txn(USER_B["sub"], "BetaMart", 222)
        self.path_patch = patch("src.api.get_db_path", return_value=self.db_path)
        self.path_patch.start()

    def tearDown(self) -> None:
        self.path_patch.stop()
        super().tearDown()

    def run_q(self, sql: str):
        return run_sandboxed_query(sql, [USER_A["sub"]])

    def test_only_own_rows_are_visible(self) -> None:
        cols, rows = self.run_q("SELECT merchant, amount FROM transactions")
        self.assertEqual(rows, [{"merchant": "AlphaMart", "amount": 111.0}])

    def test_attacks_are_rejected(self) -> None:
        attacks = [
            "SELECT * FROM users",
            "SELECT * FROM sqlite_master",
            "SELECT * FROM main.transactions",
            "SELECT user_id FROM transactions",
            "SELECT * FROM processed_notifications",
            "PRAGMA table_info(transactions)",
            f"ATTACH DATABASE '{Path(self.temp_dir.name) / 'x.db'}' AS x",
            "DELETE FROM transactions",
            "SELECT load_extension('x')",
        ]
        for sql in attacks:
            with self.subTest(sql=sql):
                with self.assertRaises(sqlite3.Error):
                    self.run_q(sql)
        with self.Session() as s:
            self.assertEqual(s.scalar(text("SELECT COUNT(*) FROM transactions")), 2)

    def test_runaway_query_is_aborted(self) -> None:
        with self.assertRaises(sqlite3.Error):
            self.run_q(
                "WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM c) SELECT COUNT(*) FROM c"
            )

    def test_endpoint_returns_scoped_rows_and_hides_errors(self) -> None:
        res = self.client.post("/api/chat", json={"query": "show recent transactions"}, headers=_bearer(USER_A))
        merchants = {r["merchant"] for r in res.json()["rows"]}
        self.assertEqual(merchants, {"AlphaMart"})


class TestTokenHardening(unittest.TestCase):
    def test_expired_local_token_is_rejected(self) -> None:
        token = create_access_token(USER_A, expires_delta=timedelta(seconds=-5))
        with self.assertRaises(HTTPException) as ctx:
            decode_user_payload(token)
        self.assertEqual(ctx.exception.status_code, 401)
        self.assertIn("expired", ctx.exception.detail)

    def test_default_user_is_not_a_bearer_credential_in_production(self) -> None:
        with patch.dict(os.environ, {"ENV": "production"}):
            with self.assertRaises(HTTPException):
                decode_user_payload("default_user")

    def test_production_requires_credentials(self) -> None:
        with patch.dict(os.environ, {"ENV": "production", "AUTH_REQUIRED": "false"}), \
                patch.object(auth, "is_auth0_configured", return_value=False):
            with self.assertRaises(HTTPException) as ctx:
                auth.get_current_user(None)
        self.assertEqual(ctx.exception.status_code, 401)

    def test_forged_token_is_rejected_when_auth0_is_configured(self) -> None:
        forged = jwt.encode({"sub": "auth0|victim", "email": "v@example.com"}, "attacker-secret", algorithm="HS256")
        jwks = MagicMock()
        jwks.get_signing_key_from_jwt.side_effect = jwt.PyJWTError("no matching key")
        with patch.dict(os.environ, {"ENV": "production"}), \
                patch.object(auth, "is_auth0_configured", return_value=True), \
                patch.object(auth, "get_jwks_client", return_value=jwks):
            with self.assertRaises(HTTPException) as ctx:
                decode_user_payload(forged)
        self.assertEqual(ctx.exception.status_code, 401)

    def test_jwt_secret_is_never_the_old_hard_coded_value(self) -> None:
        self.assertNotEqual(auth.JWT_SECRET, "nexus_finance_super_secret_jwt_key_2026_xyz987")
        self.assertGreaterEqual(len(auth.JWT_SECRET), 32)


if __name__ == "__main__":
    unittest.main()
