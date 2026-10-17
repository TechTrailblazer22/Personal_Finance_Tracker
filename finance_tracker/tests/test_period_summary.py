"""Credit / debit / net totals for a chosen period (website month selector and app import window)."""

from datetime import datetime

from src.auth import create_access_token
from src.parsers.sms_rules import IST
from tests.test_isolation_and_security import USER_A, USER_B, IsolationTestCase, _bearer


def ist_ms(y, m, d, hh=12, mm=0) -> int:
    return int(datetime(y, m, d, hh, mm, tzinfo=IST).timestamp() * 1000)


class TestTransactionsPeriodSummary(IsolationTestCase):
    def setUp(self):
        super().setUp()
        self.h = _bearer(USER_A)
        # September 2026
        self.add_txn(USER_A["sub"], "Salary", 50000, type="credit", date="2026-09-01", n=1)
        self.add_txn(USER_A["sub"], "Refund", 250.5, type="credit", date="2026-09-20", n=2)
        self.add_txn(USER_A["sub"], "Swiggy", 300, type="debit", date="2026-09-05", category="Food", n=3)
        self.add_txn(USER_A["sub"], "Card bill", 200, type="bill", date="2026-09-15", n=4)
        self.add_txn(USER_A["sub"], "IPO", 14586, type="investment", date="2026-09-25", n=5)
        # other months / other user must not leak into September
        self.add_txn(USER_A["sub"], "Oct spend", 999, type="debit", date="2026-10-02", n=6)
        self.add_txn(USER_A["sub"], "Aug income", 777, type="credit", date="2026-08-31", n=7)
        self.add_txn(USER_B["sub"], "Someone else", 5000, type="credit", date="2026-09-10", n=8)

    def summary(self, query=""):
        res = self.client.get(f"/api/transactions{query}", headers=self.h)
        self.assertEqual(res.status_code, 200)
        return res.json()["period_summary"]

    def test_september_totals(self):
        s = self.summary("?month=2026-09")
        self.assertEqual(s["total_credit"], 50250.5)
        self.assertEqual(s["total_debit"], 500.0)  # debit + bill
        self.assertEqual(s["net"], 49750.5)
        self.assertEqual(s["total_invested"], 14586.0)
        self.assertEqual((s["credit_count"], s["debit_count"], s["invested_count"], s["count"]), (2, 2, 1, 5))

    def test_totals_cover_every_match_not_just_the_page(self):
        data = self.client.get("/api/transactions?month=2026-09&limit=1", headers=self.h).json()
        self.assertEqual(len(data["items"]), 1)
        self.assertEqual(data["total"], 5)
        self.assertEqual(data["period_summary"]["total_credit"], 50250.5)
        self.assertEqual(data["period_summary"]["count"], 5)

    def test_all_time_when_no_month(self):
        s = self.summary()
        self.assertEqual(s["total_credit"], 50250.5 + 777)
        self.assertEqual(s["total_debit"], 500 + 999)
        self.assertEqual(s["net"], round(50250.5 + 777 - 1499, 2))

    def test_other_filters_narrow_the_totals(self):
        s = self.summary("?month=2026-09&type=debit")
        self.assertEqual((s["total_debit"], s["total_credit"], s["net"]), (300.0, 0.0, -300.0))
        s = self.summary("?month=2026-09&q=swiggy")
        self.assertEqual(s["total_debit"], 300.0)

    def test_month_with_no_data_is_all_zero(self):
        s = self.summary("?month=2025-01")
        self.assertEqual((s["total_credit"], s["total_debit"], s["net"], s["count"]), (0.0, 0.0, 0.0, 0))

    def test_never_includes_another_users_rows(self):
        s = self.summary("?month=2026-09")
        self.assertNotEqual(s["total_credit"], 50250.5 + 5000)
        other = self.client.get("/api/transactions?month=2026-09", headers=_bearer(USER_B)).json()["period_summary"]
        self.assertEqual((other["total_credit"], other["count"]), (5000.0, 1))

    def test_week_filter_path_also_returns_totals(self):
        week = self.client.get("/api/transactions?month=2026-09&limit=1", headers=self.h).json()["items"][0]["week_key"]
        data = self.client.get(f"/api/transactions?week={week}", headers=self.h).json()
        self.assertEqual(data["period_summary"]["count"], data["total"])


class TestAppImportWindowSummary(IsolationTestCase):
    HEADERS = {"Authorization": "Bearer iso_test_token"}

    def _sms(self, body, y, m, d):
        return {"sender": "VM-HDFCBK-S", "body": body, "received_at": ist_ms(y, m, d)}

    def _import(self, messages):
        res = self.client.post("/api/sms/bulk", json={"messages": messages, "user_id": "default_user"}, headers=self.HEADERS)
        self.assertEqual(res.status_code, 200, res.text)
        return res.json()

    def _september(self):
        return [
            self._sms("Rs 300.00 debited from A/c XX1234 to Swiggy. UPI Ref 412345678901. Avl Bal Rs 9,000.", 2026, 9, 5),
            self._sms("Rs 450.00 debited from A/c XX1234 to Zomato. UPI Ref 412345678902. Avl Bal Rs 8,550.", 2026, 9, 6),
            self._sms("Rs 5,000.00 credited to A/c XX1234 by RAHUL SHARMA. UPI Ref 412345678903. Avl Bal Rs 13,550.", 2026, 9, 7),
            # not a payment: must not move any total
            self._sms("Get Rs 500 cashback on your first order. Use code WELCOME. T&C", 2026, 9, 8),
        ]

    def test_summary_gives_credit_debit_and_net_for_the_window(self):
        out = self._import(self._september())
        s = out["summary"]
        self.assertEqual((s["total_credit"], s["total_debit"], s["net"]), (5000.0, 750.0, 4250.0))
        self.assertEqual((s["credit_count"], s["debit_count"]), (1, 2))

    def test_reimporting_the_same_window_reports_the_same_totals(self):
        first = self._import(self._september())
        again = self._import(self._september())
        self.assertEqual(again["imported"], 0)
        self.assertEqual(again["summary"], first["summary"])

    def test_identical_message_sent_twice_in_one_request_is_counted_once(self):
        msg = self._sms("Rs 300.00 debited from A/c XX1234 to Swiggy. UPI Ref 412345678901. Avl Bal Rs 9,000.", 2026, 9, 5)
        s = self._import([msg, msg])["summary"]
        self.assertEqual((s["total_debit"], s["debit_count"]), (300.0, 1))

    def test_summary_matches_what_the_website_shows_for_that_month(self):
        app = self._import(self._september())["summary"]
        token = create_access_token({"sub": "default_user", "email": "o@example.com"})
        web = self.client.get(
            "/api/transactions?month=2026-09", headers={"Authorization": f"Bearer {token}"}
        ).json()["period_summary"]
        for key in ("total_credit", "total_debit", "net", "count"):
            self.assertEqual(app[key], web[key], key)

    def test_empty_window_is_all_zero(self):
        s = self._import([self._sms("Hello, see you tomorrow", 2026, 9, 5)])["summary"]
        self.assertEqual((s["total_credit"], s["total_debit"], s["net"], s["count"]), (0.0, 0.0, 0.0, 0))


class TestFreshnessHeaders(IsolationTestCase):
    def test_api_responses_are_never_cacheable(self):
        for path in ("/api/transactions", "/api/health", "/api/analytics/overview"):
            res = self.client.get(path, headers=_bearer(USER_A))
            self.assertEqual(res.headers.get("cache-control"), "no-store", path)


class TestImportThenSwitchMonth(IsolationTestCase):
    """October is imported first, then September: each month's view must show only its own rows."""

    HEADERS = {"Authorization": "Bearer iso_test_token"}

    def _import(self, body, y, m, d):
        res = self.client.post(
            "/api/sms/bulk",
            json={"messages": [{"sender": "VM-HDFCBK-S", "body": body, "received_at": ist_ms(y, m, d)}], "user_id": "default_user"},
            headers=self.HEADERS,
        )
        self.assertEqual(res.json()["imported"], 1)

    def test_each_month_shows_only_its_rows_and_totals(self):
        self._import("Rs 100.00 debited from A/c XX1234 to Oct Shop. UPI Ref 412345678901. Avl Bal Rs 9,000.", 2026, 10, 5)
        token = create_access_token({"sub": "default_user", "email": "o@example.com"})
        h = {"Authorization": f"Bearer {token}"}
        october = self.client.get("/api/transactions?month=2026-10", headers=h).json()
        self.assertEqual([i["merchant"] for i in october["items"]], ["Oct Shop"])

        self._import("Rs 250.00 debited from A/c XX1234 to Sep Shop. UPI Ref 412345678902. Avl Bal Rs 8,750.", 2026, 9, 5)
        september = self.client.get("/api/transactions?month=2026-09", headers=h).json()
        self.assertEqual([i["merchant"] for i in september["items"]], ["Sep Shop"])
        self.assertEqual(september["period_summary"]["total_debit"], 250.0)

        again_october = self.client.get("/api/transactions?month=2026-10", headers=h).json()
        self.assertEqual(again_october["period_summary"]["total_debit"], 100.0)
        everything = self.client.get("/api/transactions", headers=h).json()
        self.assertEqual(everything["total"], 2)
