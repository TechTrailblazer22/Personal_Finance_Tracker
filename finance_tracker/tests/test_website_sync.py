"""What the phone uploads has to be visible, correctly labelled and fresh on the website.

Acts as the Android app (a signed-in session token, SMS bulk upload, a payment notification) and then reads the
endpoints the website calls."""

from datetime import date, datetime, timedelta, timezone
from pathlib import Path
import tempfile
import time
import unittest
from unittest.mock import patch

from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

from src.api import _format_source_badge
from src.db import Base, Bill, Transaction
from src.insights import InsightsEngine
from tests.test_isolation_and_security import USER_A, USER_B, IsolationTestCase, _bearer

SMS_SPEND = "Rs.450.00 debited from A/c XX1234 on 25-10-26 to VPA swiggy@icici (UPI Ref 412345678901). Avl bal Rs.9,000"
SMS_CREDIT = "Your a/c XX9876 is credited with Rs.5,000.00 on 24-Oct-26 by Rahul Sharma UPI Ref 412345678902"
PAY_APP = "com.google.android.apps.nbu.paisa.user"


class PhoneUploadCase(IsolationTestCase):
    def phone_uploads(self, user: dict, *, notification: bool = True) -> None:
        now_ms = int(time.time() * 1000)
        res = self.client.post(
            "/api/sms/bulk",
            json={"messages": [
                {"sender": "VM-HDFCBK", "body": SMS_SPEND, "received_at": now_ms - 3_600_000},
                {"sender": "VM-SBIUPI", "body": SMS_CREDIT, "received_at": now_ms - 7_200_000},
            ]},
            headers=_bearer(user),
        )
        self.assertEqual(res.json()["imported"], 2, res.text)
        if notification:
            res = self.client.post(
                "/api/notifications",
                json={"package_name": PAY_APP, "title": "Paid ₹320 to Zomato", "text": "Paid ₹320 to Zomato",
                      "posted_at": now_ms, "notification_key": "k1", "device_id": "d1"},
                headers=_bearer(user),
            )
            self.assertEqual(res.json()["status"], "processed", res.text)

    def get(self, path: str, user: dict = USER_A):
        res = self.client.get(path, headers=_bearer(user))
        self.assertEqual(res.status_code, 200, res.text)
        return res.json()


class TestAppDataReachesTheWebsite(PhoneUploadCase):
    def test_uploaded_rows_are_listed_for_that_account_only(self) -> None:
        self.phone_uploads(USER_A)
        merchants = {t["merchant"] for t in self.get("/api/transactions")["items"]}
        self.assertTrue({"Zomato", "Rahul Sharma"} <= merchants, merchants)
        self.assertEqual(self.get("/api/transactions", USER_B)["total"], 0)

    def test_home_and_timeline_include_the_uploads(self) -> None:
        self.phone_uploads(USER_A)
        month = self.get("/api/dashboard")["month"]
        self.assertEqual(month["credit"], 5000.0)
        self.assertGreaterEqual(month["debit"], 770.0)  # 450 SMS + 320 notification
        self.assertEqual(self.get("/api/analytics/spending")["summary"]["all_time_income"], 5000.0)


class TestPhoneStatusIsPerAccount(PhoneUploadCase):
    def test_status_counts_sms_and_notifications_for_this_account(self) -> None:
        self.phone_uploads(USER_A)
        phone = self.get("/api/health")["listener"]
        self.assertEqual((phone["sms_count"], phone["notification_count"], phone["total_count"]), (2, 1, 3))
        self.assertEqual(phone["status"], "active")
        self.assertIn("Just now", phone["last_seen_str"])
        self.assertTrue(phone["last_seen_at"].startswith(str(datetime.now(timezone.utc).year)))

    def test_one_persons_phone_never_connects_another_persons_page(self) -> None:
        self.phone_uploads(USER_A)
        other = self.get("/api/health", USER_B)
        self.assertEqual(other["listener"]["status"], "pending")
        self.assertEqual(other["listener"]["total_count"], 0)
        self.assertEqual(other["stats"]["transactions"], 0)
        self.assertEqual(self.get("/api/listener/health", USER_B)["status"], "pending")

    def test_sms_only_phone_is_not_reported_as_waiting(self) -> None:
        self.phone_uploads(USER_A, notification=False)
        phone = self.get("/api/health")["listener"]
        self.assertEqual(phone["status"], "active")
        self.assertEqual(phone["notification_count"], 0)

    def test_a_phone_quiet_for_days_is_flagged(self) -> None:
        self.phone_uploads(USER_A, notification=False)
        with self.Session() as s:
            for t in s.query(Transaction).all():
                t.created_at = datetime.now(timezone.utc) - timedelta(days=9)
            s.commit()
        phone = self.get("/api/health")["listener"]
        self.assertEqual(phone["status"], "warning")
        self.assertIn("9d ago", phone["last_seen_str"])

    def test_anonymous_callers_only_learn_that_the_server_is_up(self) -> None:
        self.phone_uploads(USER_A)
        body = self.client.get("/api/health").json()
        self.assertTrue(body["instance_id"])  # the app needs this to notice a reset server
        self.assertIsNone(body["data_version"])
        self.assertEqual(body["stats"]["transactions"], 0)
        self.assertEqual(body["listener"]["total_count"], 0)
        self.assertEqual(self.client.get("/api/listener/health").json()["status"], "pending")


class TestDataVersion(PhoneUploadCase):
    def version(self, user: dict = USER_A) -> str:
        return self.get("/api/health", user)["data_version"]

    def test_it_is_stable_until_something_changes(self) -> None:
        self.phone_uploads(USER_A)
        self.assertEqual(self.version(), self.version())

    def test_a_new_transaction_changes_it(self) -> None:
        self.phone_uploads(USER_A)
        before = self.version()
        self.add_txn(USER_A["sub"], "Cafe", 90.0)
        self.assertNotEqual(self.version(), before)

    def test_a_bill_from_the_phone_changes_it_although_the_transaction_count_does_not(self) -> None:
        self.phone_uploads(USER_A)
        before = self.get("/api/health")
        with self.Session() as s:
            s.add(Bill(user_id=USER_A["sub"], biller_name="HDFC Card", amount_due=4200.0, due_date="2026-11-05",
                       status="pending", source_email_id="sms-bill-1"))
            s.commit()
        after = self.get("/api/health")
        self.assertEqual(after["stats"]["transactions"], before["stats"]["transactions"])
        self.assertNotEqual(after["data_version"], before["data_version"])

    def test_paying_a_bill_changes_it(self) -> None:
        with self.Session() as s:
            bill = Bill(user_id=USER_A["sub"], biller_name="HDFC Card", amount_due=4200.0, due_date="2026-11-05",
                        status="pending", source_email_id="sms-bill-2")
            s.add(bill)
            s.commit()
            bill_id = bill.id
        before = self.version()
        self.assertEqual(self.client.put(f"/api/bills/{bill_id}/pay", headers=_bearer(USER_A)).status_code, 200)
        self.assertNotEqual(self.version(), before)

    def test_other_accounts_changes_do_not_move_it(self) -> None:
        self.add_txn(USER_A["sub"], "Cafe", 90.0)
        before = self.version()
        self.add_txn(USER_B["sub"], "Elsewhere", 10.0)
        self.assertEqual(self.version(), before)


class TestSmsIsItsOwnChannel(PhoneUploadCase):
    def test_badge_names_the_channel(self) -> None:
        self.assertEqual(_format_source_badge("sms"), "💬 SMS")
        self.assertEqual(_format_source_badge("notification"), "📱 Mobile")
        self.assertEqual(_format_source_badge("sms, notification"), "📱 Mobile")
        self.assertEqual(_format_source_badge("email"), "✉️ Gmail")
        self.assertEqual(_format_source_badge("notification, email"), "⚡ Unified")
        self.assertEqual(_format_source_badge("sms, email"), "⚡ Unified")

    def test_listed_rows_carry_the_sms_badge(self) -> None:
        self.phone_uploads(USER_A)
        badges = {t["merchant"]: t["source_badge"] for t in self.get("/api/transactions")["items"]}
        self.assertEqual(badges["Rahul Sharma"], "💬 SMS")
        self.assertEqual(badges["Zomato"], "📱 Mobile")

    def test_channel_totals_split_sms_from_push(self) -> None:
        self.phone_uploads(USER_A)
        summary = self.get("/api/analytics/channels")["summary"]
        self.assertEqual(summary["sms_count"], 2)  # the SMS debit and the SMS credit
        self.assertEqual(summary["sms_spend"], 450.0)
        self.assertEqual(summary["notif_count"], 1)
        self.assertEqual(summary["notif_spend"], 320.0)
        self.assertEqual(summary["primary_channel"], "💬 SMS")

    def test_periods_carry_the_sms_figures(self) -> None:
        self.phone_uploads(USER_A)
        data = self.get("/api/analytics/channels")
        month = next(m for m in data["monthly_records"] if m["sms_count"])
        self.assertEqual(month["sms_spend"], 450.0)
        self.assertIn("sms_count", data["weekly_records"][0])

    def test_email_plus_sms_counts_as_unified(self) -> None:
        self.add_txn(USER_A["sub"], "Both", 200.0, source="both", sources="sms, email")
        summary = self.get("/api/analytics/channels")["summary"]
        self.assertEqual((summary["unified_count"], summary["sms_count"]), (1, 0))

    def test_the_sms_filter_still_finds_sms_rows(self) -> None:
        self.phone_uploads(USER_A)
        self.assertEqual(self.get("/api/transactions?source=sms")["total"], 2)


class TestWeeklyNarrativeIncludesToday(unittest.TestCase):
    def setUp(self) -> None:
        self.temp_dir = tempfile.TemporaryDirectory()
        self.engine = create_engine(f"sqlite:///{(Path(self.temp_dir.name) / 'n.db').as_posix()}")
        Base.metadata.create_all(bind=self.engine)
        self.session = sessionmaker(bind=self.engine)()

    def tearDown(self) -> None:
        self.session.close()
        self.engine.dispose()
        self.temp_dir.cleanup()

    def summary(self) -> str:
        return InsightsEngine(session=self.session).generate_weekly_summary(use_llm=False, reference_date=date(2026, 10, 27))

    def add(self, day: str, amount: float, kind: str = "debit", n: int = 0) -> None:
        self.session.add(Transaction(date=day, amount=amount, type=kind, merchant=f"M{n}", category="Food",
                                     source_email_id=f"e{n}", dedup_hash=f"h{n}"))
        self.session.commit()

    def test_a_payment_stamped_with_a_time_today_is_counted(self) -> None:
        self.add("2026-10-25", 450.0, n=1)
        self.add("2026-10-27T00:59:48", 320.0, n=2)  # what a payment notification stores
        self.assertIn("Rs. 770.00", self.summary())

    def test_the_count_is_payments_and_money_received_is_named(self) -> None:
        self.add("2026-10-25", 450.0, n=1)
        self.add("2026-10-24", 5000.0, kind="credit", n=2)
        text = self.summary()
        self.assertIn("across 1 payment.", text)
        self.assertIn("You received Rs. 5,000.00.", text)

    def test_without_a_reference_date_today_means_india_not_utc(self) -> None:
        # 01:13 on the 27th in India is still the 26th in UTC: the summary must use the Indian day
        self.add("2026-10-27T01:13:00", 320.0, n=1)
        with patch("src.insights.today_ist", return_value=date(2026, 10, 27)):
            text = InsightsEngine(session=self.session).generate_weekly_summary(use_llm=False)
        self.assertIn("Rs. 320.00", text)

    def test_the_month_being_compared_is_the_indian_month(self) -> None:
        self.add("2026-11-01T00:30:00", 800.0, n=1)
        with patch("src.insights.today_ist", return_value=date(2026, 11, 1)):
            spend = InsightsEngine(session=self.session).get_monthly_spend_by_category()
        self.assertEqual([(c.category, c.current_spend) for c in spend], [("Food", 800.0)])

    def test_tomorrow_is_not_part_of_the_week(self) -> None:
        self.add("2026-10-28", 999.0, n=1)
        self.assertNotIn("999", self.summary())


if __name__ == "__main__":
    unittest.main()
