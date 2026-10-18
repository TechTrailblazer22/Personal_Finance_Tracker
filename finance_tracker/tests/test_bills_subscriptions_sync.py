"""Bills & Subscriptions were empty for SMS-only users, and search-triggered sync.

Root causes covered here:
* subscriptions were only ever detected as a side effect of opening the AI Insights page;
* bills were only ever created from statement emails (Gmail, mailbox owner only), while SMS due-date
  reminders were thrown away.
"""

import os
from datetime import date, datetime, timedelta
from unittest.mock import patch

from src.bills import ParsedBill, bill_key, parse_due_reminder
from src.db import Bill, Subscription
from src.parsers.sms_rules import IST
from tests.test_isolation_and_security import USER_B, IsolationTestCase, _bearer

ME = {"sub": "local|aditya@example.com", "email": "aditya@example.com", "name": "Aditya Bansal"}
TODAY = date(2026, 10, 18)

SBI = (
    "E-statement of SBI Credit Card ending XX19 dated 05/10/2026 has been mailed. If not received, SMS ENRS to 5676791. "
    "Total Amt Due Rs 430; Min Amt Due Rs 200; Payable by 25/10/2026. Click https://sbicard.com/quickpaynet to pay your bill"
)


class TestReminderParsing(IsolationTestCase):
    def test_card_statement_reminder(self):
        bill = parse_due_reminder(SBI, "VM-SBICRD", today=TODAY)
        self.assertEqual(
            bill, ParsedBill(biller="SBI Credit Card", amount_due=430.0, minimum_due=200.0, due_date="2026-10-25", account_last4="19")
        )

    def test_other_wordings_and_date_formats(self):
        a = parse_due_reminder("Your HDFC Bank Credit Card ending 1234 statement is ready. Total Due Rs.12,345.50, Min Due Rs.617. Due Date: 25-Oct-2026", today=TODAY)
        self.assertEqual((a.amount_due, a.minimum_due, a.due_date, a.account_last4), (12345.5, 617.0, "2026-10-25", "1234"))
        b = parse_due_reminder("Dear customer, your electricity bill of Rs 1,234 is due on 25-10-2026. Pay now to avoid late fee.", "AD-BESCOM", today=TODAY)
        self.assertEqual((b.biller, b.amount_due, b.due_date), ("Electricity bill", 1234.0, "2026-10-25"))
        c = parse_due_reminder("Amount due Rs 500 payable by 3 Nov 26", "Airtel", today=TODAY)
        self.assertEqual(c.due_date, "2026-11-03")

    def test_needs_an_amount_that_is_due_and_a_due_date(self):
        self.assertIsNone(parse_due_reminder("Your bill is due soon. Pay now.", today=TODAY))
        self.assertIsNone(parse_due_reminder("Total Amt Due Rs 430. Pay your bill today.", today=TODAY))
        self.assertIsNone(parse_due_reminder("Payable by 25/10/2026. Please pay.", today=TODAY))
        self.assertIsNone(parse_due_reminder("Use 250 Bonus points on Rs. 1000 Bill @store till 27 Sep. TnC", today=TODAY))
        self.assertIsNone(parse_due_reminder("", today=TODAY))
        self.assertIsNone(parse_due_reminder("Total Amt Due Rs 430; Payable by 31/02/2026", today=TODAY))  # no such day

    def test_old_reminders_are_history_not_bills(self):
        self.assertIsNotNone(parse_due_reminder(SBI, today=date(2026, 11, 20)))  # 26 days overdue: still actionable
        self.assertIsNone(parse_due_reminder(SBI, today=date(2027, 1, 1)))  # long past

    def test_identity_is_stable_per_user_card_and_due_date(self):
        bill = parse_due_reminder(SBI, today=TODAY)
        self.assertEqual(bill_key("u1", bill), bill_key("u1", bill))
        self.assertNotEqual(bill_key("u1", bill), bill_key("u2", bill))
        later = ParsedBill(bill.biller, 999.0, None, "2026-11-25", bill.account_last4)
        self.assertNotEqual(bill_key("u1", bill), bill_key("u1", later))
        self.assertLessEqual(len(bill_key("u1", bill)), 64)  # fits the column


def _reminder(days_from_now: int, amount: int = 4200) -> str:
    due = (datetime.now(IST).date() + timedelta(days=days_from_now)).strftime("%d/%m/%Y")
    return f"HDFC Bank Credit Card ending 1234 statement: Total Amt Due Rs {amount}; Min Amt Due Rs 210; Payable by {due}."


class TestBillsFromSms(IsolationTestCase):
    def setUp(self):
        super().setUp()
        self.h = _bearer(ME)

    def upload(self, *bodies, headers=None):
        payload = {"messages": [{"sender": "VM-HDFCBK", "body": b, "received_at": 0} for b in bodies]}
        res = self.client.post("/api/sms/bulk", json=payload, headers=headers or self.h)
        self.assertEqual(res.status_code, 200, res.text)
        return res.json()

    def bills(self, headers=None):
        res = self.client.get("/api/bills", headers=headers or self.h)
        self.assertEqual(res.status_code, 200, res.text)
        return res.json()

    def test_a_reminder_becomes_a_pending_bill_and_not_a_transaction(self):
        out = self.upload(_reminder(7))
        self.assertEqual(out["bills"], {"found": 1, "new": 1})
        self.assertEqual(out["imported"], 0)
        data = self.bills()
        self.assertEqual((data["total"], data["pending_count"], data["pending_amount"]), (1, 1, 4200.0))
        item = data["items"][0]
        self.assertEqual((item["biller_name"], item["amount_due"], item["minimum_due"], item["status"], item["account_last4"]),
                         ("HDFC Bank Credit Card", 4200.0, 210.0, "pending", "1234"))
        txns = self.client.get("/api/transactions", headers=self.h).json()
        self.assertEqual(txns["total"], 0)  # no money moved

    def test_importing_the_same_reminder_again_never_duplicates_it(self):
        self.upload(_reminder(7))
        again = self.upload(_reminder(7), _reminder(7))
        self.assertEqual(again["bills"]["new"], 0)
        self.assertEqual(self.bills()["total"], 1)

    def test_a_re_sent_reminder_refreshes_the_amount_but_keeps_a_paid_bill_paid(self):
        self.upload(_reminder(7, amount=4200))
        self.upload(_reminder(7, amount=4300))
        self.assertEqual(self.bills()["items"][0]["amount_due"], 4300.0)

        bill_id = self.bills()["items"][0]["id"]
        self.assertEqual(self.client.put(f"/api/bills/{bill_id}/pay", headers=self.h).status_code, 200)
        self.upload(_reminder(7, amount=4400))
        item = self.bills()["items"][0]
        self.assertEqual((item["status"], item["amount_due"]), ("paid", 4300.0))

    def test_a_new_cycle_is_a_new_bill(self):
        self.upload(_reminder(7), _reminder(37))
        self.assertEqual(self.bills()["total"], 2)

    def test_stale_reminders_are_ignored(self):
        out = self.upload(_reminder(-120))
        self.assertEqual(out["bills"]["found"], 0)
        self.assertEqual(self.bills()["total"], 0)

    def test_ads_and_payments_are_not_bills(self):
        out = self.upload(
            "Pay your bill on our app and win a coupon! Offer valid till 30 Oct.",
            "Rs 450.00 debited from A/c XX1234 on 05-10-26 to Zomato. UPI Ref 123456789012.",
        )
        self.assertEqual(out["bills"]["found"], 0)
        self.assertEqual(out["imported"], 1)  # the real payment still imports
        self.assertEqual(self.bills()["total"], 0)

    def test_bills_belong_to_the_user_who_imported_them(self):
        self.upload(_reminder(7))
        self.assertEqual(self.bills(_bearer(USER_B))["total"], 0)

    def test_the_dashboard_picks_the_bill_up_as_a_commitment(self):
        self.upload(_reminder(3))
        d = self.client.get("/api/dashboard", headers=self.h).json()
        self.assertEqual([(b["name"], b["amount"], b["state"]) for b in d["commitments"]["bills"]], [("HDFC Bank Credit Card", 4200.0, "soon")])


class TestSubscriptionsAreDetectedOnRead(IsolationTestCase):
    def setUp(self):
        super().setUp()
        self.h = _bearer(ME)
        self.me = ME["sub"]

    def charges(self, merchant, amounts_and_days, **kw):
        for i, (amount, day) in enumerate(amounts_and_days):
            self.add_txn(self.me, merchant, amount, date=day, n=f"{merchant}{i}", **kw)

    def subs(self, headers=None):
        res = self.client.get("/api/subscriptions", headers=headers or self.h)
        self.assertEqual(res.status_code, 200, res.text)
        return res.json()

    def test_monthly_charges_show_up_without_visiting_ai_insights(self):
        # This was the bug: the table stayed empty until /api/insights ran
        self.charges("Netflix", [(499, "2026-07-20"), (499, "2026-08-20"), (649, "2026-09-20")], category="Entertainment")
        data = self.subs()
        self.assertEqual([s["merchant"] for s in data["items"]], ["Netflix"])
        s = data["items"][0]
        self.assertEqual((s["amount"], s["previous_amount"], s["price_hike_detected"], s["frequency"], s["is_active"]), (649.0, 499.0, True, "monthly", True))
        self.assertEqual(data["total_monthly"], 649.0)

    def test_detection_is_idempotent(self):
        self.charges("Spotify", [(119, "2026-08-15"), (119, "2026-09-15")], category="Entertainment")
        self.subs()
        self.subs()
        with self.Session() as s:
            self.assertEqual(s.query(Subscription).filter_by(merchant="Spotify").count(), 1)

    def test_ordinary_repeat_spending_is_not_a_subscription(self):
        # Three orders from the same place, at irregular intervals and amounts
        self.charges("Swiggy", [(250, "2026-09-02"), (410, "2026-09-05"), (180, "2026-09-29"), (330, "2026-10-08")], category="Food")
        # Two visits a month apart: too little evidence for a restaurant
        self.charges("Cafe Coffee", [(300, "2026-08-10"), (300, "2026-09-10")], category="Food")
        self.assertEqual(self.subs()["items"], [])

    def test_amounts_that_vary_a_lot_are_a_utility_not_a_subscription(self):
        self.charges("Power Co", [(900, "2026-07-10"), (2400, "2026-08-10"), (1300, "2026-09-10")], category="Bills")
        self.assertEqual(self.subs()["items"], [])

    def test_yearly_plans_are_found_and_cost_a_twelfth_per_month(self):
        self.charges("Cloud Storage", [(1200, "2025-01-01"), (1200, "2026-01-01")], category="Subscriptions")
        self.charges("Netflix", [(600, "2026-07-20"), (600, "2026-08-20"), (600, "2026-09-20")], category="Entertainment")
        data = self.subs()
        self.assertEqual({s["merchant"]: s["frequency"] for s in data["items"]}, {"Cloud Storage": "yearly", "Netflix": "monthly"})
        self.assertEqual(data["total_monthly"], 600.0 + 100.0)

    def test_a_plan_that_stopped_charging_is_marked_inactive_and_not_counted(self):
        self.charges("Old Gym", [(1000, "2025-01-05"), (1000, "2025-02-05"), (1000, "2025-03-05")], category="Subscriptions")
        data = self.subs()
        self.assertEqual([(s["merchant"], s["is_active"]) for s in data["items"]], [("Old Gym", False)])
        self.assertEqual(data["total_monthly"], 0.0)

    def test_a_wrongly_saved_row_from_the_old_loose_detection_is_cleaned_up(self):
        with self.Session() as s:
            s.add(Subscription(user_id=self.me, merchant="Swiggy", amount=300, frequency="recurring",
                               last_charge_date="2026-10-08", is_active=True))
            s.commit()
        data = self.subs()
        self.assertEqual([(s["merchant"], s["is_active"]) for s in data["items"]], [("Swiggy", False)])

    def test_transfers_and_card_payments_are_never_subscriptions(self):
        self.charges("CRED", [(5000, "2026-07-10"), (5000, "2026-08-10"), (5000, "2026-09-10")], category="Bills")
        self.charges("Wallet top up", [(1000, "2026-07-12"), (1000, "2026-08-12"), (1000, "2026-09-12")], category="Transfers")
        self.assertEqual(self.subs()["items"], [])

    def test_statements_and_investments_are_not_subscriptions(self):
        self.charges("HDFC Card", [(4000, "2026-07-25"), (4100, "2026-08-25"), (4000, "2026-09-25")], type="bill", category="Bills")
        self.charges("Axis Bluechip Fund", [(5000, "2026-07-12"), (5000, "2026-08-12"), (5000, "2026-09-12")], type="investment")
        self.assertEqual(self.subs()["items"], [])

    def test_one_users_charges_never_become_anothers_subscription(self):
        self.charges("Netflix", [(499, "2026-07-20"), (499, "2026-08-20"), (499, "2026-09-20")], category="Entertainment")
        self.assertEqual(self.subs(_bearer(USER_B))["items"], [])
        self.assertEqual(len(self.subs()["items"]), 1)

    def test_empty_account_gets_an_empty_list_not_an_error(self):
        data = self.subs()
        self.assertEqual((data["total"], data["total_monthly"], data["items"]), (0, 0.0, []))

    def test_a_detection_failure_falls_back_to_what_is_saved(self):
        with self.Session() as s:
            s.add(Subscription(user_id=self.me, merchant="Saved", amount=100, frequency="monthly", last_charge_date="2026-09-01", is_active=True))
            s.commit()
        with patch("src.insights.InsightsEngine.detect_subscriptions", side_effect=RuntimeError("boom")):
            data = self.subs()
        self.assertEqual([s["merchant"] for s in data["items"]], ["Saved"])


class TestSearchTriggeredSync(IsolationTestCase):
    def setUp(self):
        super().setUp()
        self.h = _bearer(ME)
        import src.api as api

        api._last_sync_at.clear()
        self.addCleanup(api._last_sync_at.clear)

    def post(self, headers=None):
        return self.client.post("/api/sync/transactions", headers=headers or self.h)

    def test_requires_sign_in(self):
        from src import auth

        with patch.dict(os.environ, {"ENV": "production"}), patch.object(auth, "is_auth0_configured", return_value=False):
            self.assertEqual(self.client.post("/api/sync/transactions").status_code, 401)

    def test_without_a_connected_mailbox_it_says_so_without_failing(self):
        with patch("src.gmail_client.GmailClient.is_connected", return_value=False), patch("src.sync.run_sync") as run:
            res = self.post()
        self.assertEqual(res.status_code, 200)
        self.assertEqual((res.json()["status"], res.json()["reason"]), ("unavailable", "gmail_not_connected"))
        run.assert_not_called()

    def test_accounts_that_do_not_own_the_mailbox_have_nothing_to_pull(self):
        with patch.dict(os.environ, {"OWNER_EMAIL": "someone.else@example.com"}), patch("src.sync.run_sync") as run:
            res = self.post()
        self.assertEqual((res.json()["status"], res.json()["reason"]), ("unavailable", "no_source"))
        run.assert_not_called()

    def test_a_connected_mailbox_is_synced_and_the_count_reported(self):
        with patch("src.gmail_client.GmailClient.is_connected", return_value=True), \
                patch("src.sync.run_sync", return_value=[object(), object()]) as run:
            res = self.post()
        self.assertEqual((res.status_code, res.json()["status"], res.json()["new_records_count"]), (200, "synced", 2))
        self.assertFalse(run.call_args.kwargs["interactive"])  # never opens a sign-in window on the server
        self.assertEqual(run.call_args.kwargs["user_id"], ME["sub"])

    def test_repeated_searches_do_not_re_run_the_sync(self):
        with patch("src.gmail_client.GmailClient.is_connected", return_value=True), \
                patch("src.sync.run_sync", return_value=[]) as run:
            first = self.post().json()
            second = self.post().json()
        self.assertEqual(first["status"], "synced")
        self.assertEqual((second["status"], second["reason"]), ("skipped", "recently_synced"))
        self.assertEqual(run.call_count, 1)

    def test_a_sync_already_running_is_not_started_twice(self):
        import src.api as api

        with patch("src.gmail_client.GmailClient.is_connected", return_value=True), \
                patch("src.sync.run_sync") as run:
            self.assertTrue(api._sync_lock.acquire(blocking=False))
            try:
                res = self.post().json()
            finally:
                api._sync_lock.release()
        self.assertEqual((res["status"], res["reason"]), ("skipped", "already_running"))
        run.assert_not_called()

    def test_an_expired_connection_is_reported_not_crashed(self):
        from src.gmail_client import GmailConnectionError

        with patch("src.gmail_client.GmailClient.is_connected", return_value=True), \
                patch("src.sync.run_sync", side_effect=GmailConnectionError("token expired")):
            res = self.post()
        self.assertEqual((res.status_code, res.json()["reason"]), (200, "gmail_expired"))

    def test_a_failure_is_a_generic_502_that_leaks_nothing(self):
        with patch("src.gmail_client.GmailClient.is_connected", return_value=True), \
                patch("src.sync.run_sync", side_effect=RuntimeError("secret-token-abc and aditya@example.com")):
            res = self.post()
        self.assertEqual(res.status_code, 502)
        self.assertNotIn("secret", res.text)
        self.assertNotIn("aditya@example.com", res.text)
        # and a failed attempt does not start the quiet period, so the next search can retry
        with patch("src.gmail_client.GmailClient.is_connected", return_value=True), patch("src.sync.run_sync", return_value=[]):
            self.assertEqual(self.post().json()["status"], "synced")

    def test_the_lock_is_released_after_a_failure(self):
        import src.api as api

        with patch("src.gmail_client.GmailClient.is_connected", return_value=True), \
                patch("src.sync.run_sync", side_effect=RuntimeError("x")):
            self.post()
        self.assertTrue(api._sync_lock.acquire(blocking=False))
        api._sync_lock.release()


class TestGmailNeverStartsABrowserFlowFromTheApi(IsolationTestCase):
    def test_non_interactive_client_refuses_instead_of_prompting(self):
        import tempfile
        from pathlib import Path

        from src.gmail_client import GmailClient, GmailConnectionError

        with tempfile.TemporaryDirectory() as tmp:
            creds = Path(tmp) / "credentials.json"
            creds.write_text("{}")  # present, so the interactive path *would* open a browser
            client = GmailClient(credentials_path=creds, token_path=Path(tmp) / "token.json", interactive=False)
            self.assertFalse(client.is_connected())
            with patch("src.gmail_client.InstalledAppFlow") as flow:
                with self.assertRaises(GmailConnectionError):
                    client.authenticate()
            flow.from_client_secrets_file.assert_not_called()
