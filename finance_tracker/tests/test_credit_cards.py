"""Credit cards: spotting a card purchase, and counting cards when the bill is paid instead of when swiped.

Default: a card purchase counts when it happens and the bill payment is left out (it would count the same money
twice). With "count cards at payment" switched on, it is the other way round: card purchases are left out and the
bank debit that pays the card's bill counts, in the month it happens. Nothing is moved between months by hand.
"""

from datetime import date
from unittest.mock import patch

from src.cashflow import flow_kind
from src.insights import InsightsEngine
from src.parsers import sms_rules
from tests.test_isolation_and_security import IsolationTestCase, _bearer

TODAY = date(2026, 10, 18)
ME = {"sub": "local|card.user@example.com", "email": "card.user@example.com", "name": "Card User"}


class TestSpottingCardMessages(IsolationTestCase):
    def accepted(self, text: str, sender: str = "VM-HDFCBK-S"):
        res = sms_rules.analyze(text, sender)
        self.assertEqual(res.verdict, "accept", f"{res.reason}: {text}")
        return res

    def test_a_purchase_on_a_credit_card_is_flagged(self):
        for text in (
            "Thank you for using your HDFC Bank Credit Card ending 4321 for INR 1,299.00 at AMAZON on 12-10-26.",
            "Rs 450.00 spent on your SBI Credit Card ending 1234 at SWIGGY on 12/10/26. Avl limit Rs 50000.",
        ):
            self.assertTrue(self.accepted(text).is_card, text)

    def test_a_card_only_sender_flags_a_message_that_never_says_credit(self):
        res = self.accepted("Rs 450.00 spent on your SBI Card ending 1234 at SWIGGY on 12/10/26.", "VM-SBICRD-S")
        self.assertTrue(res.is_card)

    def test_a_debit_card_or_a_bank_account_is_not_a_credit_card(self):
        for text in (
            "Rs 600.00 spent on your HDFC Bank Debit Card ending 1234 at DMART on 12-10-26.",
            "Rs 600.00 debited from A/c XX1234 on 12-10-26 to SWIGGY. UPI Ref 123456789012. Avl bal Rs 9000.",
        ):
            self.assertFalse(self.accepted(text).is_card, text)

    def test_paying_the_card_bill_from_the_bank_is_a_normal_debit_not_a_card_purchase(self):
        res = self.accepted(
            "Rs 5,000.00 debited from A/c XX1234 on 05-10-26 towards HDFC Credit Card payment. UPI Ref 123456789012."
        )
        self.assertFalse(res.is_card)
        self.assertTrue(sms_rules.is_paying_a_card_bill("Paid to ICICI Credit Card bill"))

    def test_investments_and_credits_that_are_not_on_a_card_are_never_flagged(self):
        res = self.accepted("Rs 5000 credited to your A/c XX1234 on 12-10-26 by NEFT from ACME. Avl bal Rs 9000.")
        self.assertFalse(res.is_card)


class TestHowCardsAreCounted(IsolationTestCase):
    def test_flow_kind_by_setting(self):
        # default: the purchase counts, the bill payment does not
        self.assertIsNone(flow_kind("Swiggy", "Food", is_card=True))
        self.assertEqual(flow_kind("HDFC Credit Card Bill", "Bills", is_card=False), "card_payment")
        # at payment: the purchase does not count, the bill payment does
        self.assertEqual(flow_kind("Swiggy", "Food", is_card=True, cards_at_payment=True), "card_purchase")
        self.assertIsNone(flow_kind("HDFC Credit Card Bill", "Bills", is_card=False, cards_at_payment=True))
        self.assertIsNone(flow_kind("CRED", "Other", cards_at_payment=True))
        # a bank purchase is unaffected, and an own-account transfer stays a transfer either way
        self.assertIsNone(flow_kind("Swiggy", "Food", is_card=False, cards_at_payment=True))
        self.assertEqual(flow_kind("Wallet", "Transfers", is_card=True, cards_at_payment=True), "transfer")


class TestCardSettingEndToEnd(IsolationTestCase):
    def setUp(self):
        super().setUp()
        self.h = _bearer(ME)
        me = ME["sub"]
        self.add_txn(me, "Salary Co", 50000, type="credit", date="2026-10-01", n=1)
        self.swiggy = self.add_txn(me, "Swiggy", 1000, date="2026-10-05", category="Food", is_card=True, n=2)
        self.add_txn(me, "HDFC Credit Card Bill", 4000, date="2026-10-06", category="Bills", n=3)
        self.add_txn(me, "Zomato", 500, date="2026-10-07", category="Food", n=4)

    def dashboard(self):
        with patch("src.dashboard.today_ist", return_value=TODAY):
            res = self.client.get("/api/dashboard", headers=self.h)
        self.assertEqual(res.status_code, 200, res.text)
        return res.json()

    def set_cards_at_payment(self, on: bool):
        res = self.client.put("/api/settings", json={"count_cards_at_payment": on}, headers=self.h)
        self.assertEqual(res.status_code, 200, res.text)
        self.assertEqual(res.json(), {"count_cards_at_payment": on})

    def test_default_counts_the_swipe_and_leaves_the_bill_payment_out(self):
        d = self.dashboard()
        self.assertEqual(d["cards_counted"], "at_purchase")
        self.assertEqual(d["month"]["debit"], 1500.0)  # swiggy (card) + zomato
        self.assertEqual((d["excluded"]["card_payments"], d["excluded"]["card_purchases"]), (4000.0, 0.0))

    def test_at_payment_leaves_the_swipe_out_and_counts_the_bill_payment(self):
        self.set_cards_at_payment(True)
        d = self.dashboard()
        self.assertEqual(d["cards_counted"], "at_payment")
        self.assertEqual(d["month"]["debit"], 4500.0)  # zomato + the 4,000 bank debit paying the card
        self.assertEqual((d["excluded"]["card_purchases"], d["excluded"]["card_purchases_count"]), (1000.0, 1))
        self.assertEqual(d["excluded"]["card_payments"], 0.0)
        # the swiped purchase is still listed, not deleted
        self.assertIn("Swiggy", [r["merchant"] for r in d["recent"]])

    def test_switching_back_restores_the_default(self):
        self.set_cards_at_payment(True)
        self.set_cards_at_payment(False)
        self.assertEqual(self.dashboard()["month"]["debit"], 1500.0)

    def test_the_setting_is_per_user(self):
        self.set_cards_at_payment(True)
        self.assertEqual(self.client.get("/api/settings", headers=self.h).json()["count_cards_at_payment"], True)
        other = _bearer({"sub": "local|someone.else@example.com", "email": "someone.else@example.com", "name": "Someone Else"})
        self.assertEqual(self.client.get("/api/settings", headers=other).json()["count_cards_at_payment"], False)

    def test_transactions_page_reports_what_home_leaves_out_under_the_same_rule(self):
        before = self.client.get("/api/transactions", headers=self.h).json()["period_summary"]
        self.assertEqual(before["excluded_from_home"]["debit"], 4000.0)
        self.set_cards_at_payment(True)
        after = self.client.get("/api/transactions", headers=self.h).json()["period_summary"]
        self.assertEqual(after["excluded_from_home"]["debit"], 1000.0)
        self.assertEqual(after["total_debit"], before["total_debit"])  # a search still totals every matching row

    def test_marking_a_row_as_a_card_purchase_moves_it_out_of_spend(self):
        self.set_cards_at_payment(True)
        zomato = next(r for r in self.client.get("/api/transactions", headers=self.h).json()["items"] if r["merchant"] == "Zomato")
        self.assertFalse(zomato["is_card"])
        res = self.client.put(f"/api/transactions/{zomato['id']}/card", json={"is_card": True}, headers=self.h)
        self.assertEqual(res.status_code, 200, res.text)
        self.assertEqual(self.dashboard()["month"]["debit"], 4000.0)  # only the bill payment now

    def test_nobody_can_flag_someone_elses_row(self):
        other = _bearer({"sub": "local|someone.else@example.com", "email": "someone.else@example.com", "name": "Someone Else"})
        res = self.client.put(f"/api/transactions/{self.swiggy}/card", json={"is_card": False}, headers=other)
        self.assertEqual(res.status_code, 404)


class TestEveryPageFollowsTheSetting(IsolationTestCase):
    """Overview, Spending Timeline, Channel Breakdown, AI Insights and the AI assistant count cards like Home does."""

    def setUp(self):
        super().setUp()
        self.h = _bearer(ME)
        me = ME["sub"]
        self.add_txn(me, "Salary Co", 50000, type="credit", date="2026-10-01", n=1)
        self.add_txn(me, "Swiggy", 1000, date="2026-10-05", category="Food", is_card=True, n=2)  # on a credit card
        self.add_txn(me, "HDFC Credit Card Bill", 4000, date="2026-10-06", category="Bills", n=3)  # pays the card
        self.add_txn(me, "Zomato", 500, date="2026-10-07", category="Food", n=4)

    def set_cards_at_payment(self, on: bool):
        res = self.client.put("/api/settings", json={"count_cards_at_payment": on}, headers=self.h)
        self.assertEqual(res.status_code, 200, res.text)

    def get(self, path: str):
        res = self.client.get(path, headers=self.h)
        self.assertEqual(res.status_code, 200, res.text)
        return res.json()

    def test_overview(self):
        before = self.get("/api/analytics/overview")
        self.assertEqual((before["cards_counted"], before["kpis"]["total_spend"]), ("at_purchase", 5500.0))
        self.set_cards_at_payment(True)
        after = self.get("/api/analytics/overview")
        self.assertEqual((after["cards_counted"], after["kpis"]["total_spend"]), ("at_payment", 4500.0))
        self.assertEqual(after["kpis"]["total_credits"], 50000.0)  # income is unaffected
        food = next(c for c in after["category_breakdown"] if c["category"] == "Food")
        self.assertEqual((food["amount"], food["count"]), (500.0, 1))  # the swiped Swiggy is gone, Zomato stays

    def test_spending_timeline(self):
        self.assertEqual(self.get("/api/analytics/spending")["summary"]["all_time_spend"], 5500.0)
        self.set_cards_at_payment(True)
        data = self.get("/api/analytics/spending")
        self.assertEqual((data["cards_counted"], data["summary"]["all_time_spend"]), ("at_payment", 4500.0))
        self.assertEqual(data["monthly"][-1]["spend"], 4500.0)

    def test_channel_breakdown(self):
        before = self.get("/api/analytics/channels")
        self.assertEqual((before["summary"]["notif_spend"], before["summary"]["total_records"]), (5500.0, 4))
        self.set_cards_at_payment(True)
        after = self.get("/api/analytics/channels")
        self.assertEqual((after["cards_counted"], after["summary"]["notif_spend"], after["summary"]["total_records"]), ("at_payment", 4500.0, 3))

    def test_insights_engine_leaves_card_purchases_out_of_categories_and_the_weekly_summary(self):
        me = [ME["sub"]]
        with self.Session() as s:
            default = {c.category: c.current_spend for c in InsightsEngine(s, user_ids=me).get_monthly_spend_by_category("2026-10")}
            cards_off = {
                c.category: c.current_spend
                for c in InsightsEngine(s, user_ids=me, exclude_cards=True).get_monthly_spend_by_category("2026-10")
            }
            text_default = InsightsEngine(s, user_ids=me).generate_weekly_summary(use_llm=False, reference_date=date(2026, 10, 8))
            text_cards_off = InsightsEngine(s, user_ids=me, exclude_cards=True).generate_weekly_summary(
                use_llm=False, reference_date=date(2026, 10, 8)
            )
        self.assertEqual((default["Food"], cards_off["Food"]), (1500.0, 500.0))
        self.assertEqual(default["Bills"], cards_off["Bills"])  # the bank debit that pays the card still counts
        self.assertIn("Rs. 5,500.00", text_default)
        self.assertIn("Rs. 4,500.00", text_cards_off)

    def test_insights_endpoint_reports_the_mode(self):
        self.assertEqual(self.get("/api/insights")["cards_counted"], "at_purchase")
        self.set_cards_at_payment(True)
        self.assertEqual(self.get("/api/insights")["cards_counted"], "at_payment")

    def test_subscriptions_still_see_card_charges(self):
        me = ME["sub"]
        for i, day in enumerate(("2026-09-20", "2026-10-20")):
            self.add_txn(me, "Netflix", 499, date=day, category="Entertainment", is_card=True, n=f"nf{i}")
        self.set_cards_at_payment(True)
        with patch("src.insights.today_ist", return_value=date(2026, 10, 25)):
            merchants = [s["merchant"] for s in self.get("/api/subscriptions")["items"]]
        self.assertIn("Netflix", merchants)  # a subscription billed to a card is still a subscription

    def test_the_assistant_is_told_how_cards_are_counted(self):
        from src.api import _chat_sql_prompt

        off = _chat_sql_prompt("how much did I spend?", date(2026, 10, 18))
        on = _chat_sql_prompt("how much did I spend?", date(2026, 10, 18), cards_at_payment=True)
        self.assertNotIn("is_card = 0", off)
        self.assertIn("is_card = 0", on)
        self.assertIn("is_card", off)  # the column is visible either way, so the model can answer "which were card purchases"

    def test_the_assistant_can_read_the_card_column_and_its_fallback_follows_the_setting(self):
        self.set_cards_at_payment(True)
        # the assistant opens the database file itself, so point it at this test's database
        with patch("src.api.get_db_path", return_value=self.db_path), patch("src.api.LlmFallbackParser.is_available", return_value=False):
            res = self.client.post("/api/chat", json={"query": "what is my total?"}, headers=self.h)
        self.assertEqual(res.status_code, 200, res.text)
        body = res.json()
        self.assertIn("is_card = 0", body["sql"])
        self.assertEqual(sum(r["total_amount"] for r in body["rows"]), 4500.0)
