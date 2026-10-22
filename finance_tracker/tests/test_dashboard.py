"""Dashboard KPIs: definitions, date boundaries, exclusions, and the extra transaction search filters."""

from datetime import date
from unittest.mock import patch

from src.cashflow import flow_kind, investment_kind, own_names
from src.db import Bill, Subscription
from tests.test_isolation_and_security import USER_B, IsolationTestCase, _bearer

TODAY = date(2026, 10, 18)  # a Sunday; September has 30 days, so "first 18 days" is well defined
ME = {"sub": "local|aditya@example.com", "email": "aditya@example.com", "name": "Aditya Bansal"}


class TestClassification(IsolationTestCase):
    def test_own_account_transfers_card_payments_and_wallet_topups_are_not_spending(self):
        names = own_names("Aditya Bansal")
        self.assertEqual(flow_kind("ADITYA BANSAL", "Other", names), "transfer")
        self.assertEqual(flow_kind("  aditya   bansal ", "Other", names), "transfer")
        self.assertEqual(flow_kind("Self Transfer", "Other", names), "transfer")
        self.assertEqual(flow_kind("Added to Paytm Wallet", "Other", names), "transfer")
        self.assertEqual(flow_kind("Anything", "Transfers", names), "transfer")
        self.assertEqual(flow_kind("HDFC Credit Card Bill", "Bills", names), "card_payment")
        self.assertEqual(flow_kind("CRED", "Other", names), "card_payment")
        self.assertEqual(flow_kind("CC Payment", "Other", names), "card_payment")

    def test_ordinary_merchants_and_other_people_are_real_spending(self):
        names = own_names("Aditya Bansal")
        for merchant in ("Swiggy", "Rahul Sharma", "Aditya Verma", "Bansal Traders", "Accredited Foods", "Scredit Co"):
            self.assertIsNone(flow_kind(merchant, "Other", names), merchant)

    def test_a_single_word_name_never_matches_so_a_friend_is_not_you(self):
        self.assertEqual(own_names("Rahul"), set())
        self.assertIsNone(flow_kind("Rahul", "Other", own_names("Rahul")))

    def test_investment_kinds(self):
        self.assertEqual(investment_kind("IPO - ESDS Software Solution Limited"), "ipo")
        self.assertEqual(investment_kind("ipo-something"), "ipo")
        self.assertEqual(investment_kind("Mutual Fund SIP"), "sip")
        self.assertEqual(investment_kind("Axis Bluechip Fund"), "sip")
        self.assertEqual(investment_kind("Nippon India ETF"), "sip")
        self.assertEqual(investment_kind("Zerodha"), "other")
        self.assertEqual(investment_kind("Iporia Foods"), "other")  # starts with 'ipo' letters but is not an IPO


class DashboardCase(IsolationTestCase):
    def setUp(self):
        super().setUp()
        self.h = _bearer(ME)
        me = ME["sub"]
        # --- October 2026 (current month) ---
        self.add_txn(me, "Salary Co", 50000, type="credit", date="2026-10-01", category="Other", n=1)
        self.add_txn(me, "Landlord", 20000, date="2026-10-02", category="Rent", n=2)
        self.add_txn(me, "Aditya Bansal", 5000, date="2026-10-03", n=3)  # paying myself
        self.add_txn(me, "CRED", 8000, date="2026-10-04", n=4)  # credit-card bill payment
        self.add_txn(me, "Swiggy", 300, date="2026-10-05", category="Food", n=5)
        self.add_txn(me, "Zomato", 450, date="2026-10-06", category="Food", n=6)
        self.add_txn(me, "Wallet", 1000, date="2026-10-07", category="Transfers", n=7)  # marked by the user
        self.add_txn(me, "Added to Paytm Wallet", 500, date="2026-10-09", n=8)
        self.add_txn(me, "HDFC Card statement", 12345, type="bill", date="2026-10-08", n=9)  # a statement, not cash
        self.add_txn(me, "IPO - ESDS Software Solution Limited", 14586, type="investment", date="2026-10-10", n=10)
        self.add_txn(me, "Axis Bluechip Fund", 5000, type="investment", date="2026-10-12", n=11)
        self.add_txn(me, "Dec payment", 777, date="2026-12-15", n=12)  # future-dated: must never count
        # --- September 2026 ---
        self.add_txn(me, "Salary Co", 45000, type="credit", date="2026-09-01", n=13)
        self.add_txn(me, "Landlord", 20000, date="2026-09-02", category="Rent", n=14)
        self.add_txn(me, "Swiggy", 250, date="2026-09-05", category="Food", n=15)
        self.add_txn(me, "Big purchase", 999, date="2026-09-25", n=16)  # after the 18th: outside the like-for-like window
        self.add_txn(me, "Axis Bluechip Fund", 5000, type="investment", date="2026-09-12", n=17)
        # --- earlier ---
        self.add_txn(me, "Zerodha", 2000, type="investment", date="2026-08-05", n=18)
        self.add_txn(me, "Old shop", 111, date="2025-12-30", n=19)  # last year: in the 12-month trend, not in year-to-date
        # --- someone else's data ---
        self.add_txn(USER_B["sub"], "Swiggy", 99999, date="2026-10-05", n=20)

    def get(self, user_headers=None):
        with patch("src.dashboard.today_ist", return_value=TODAY):
            res = self.client.get("/api/dashboard", headers=user_headers or self.h)
        self.assertEqual(res.status_code, 200, res.text)
        return res.json()


class TestCashFlow(DashboardCase):
    def test_month_excludes_transfers_card_payments_statements_investments_and_future_rows(self):
        m = self.get()["month"]
        self.assertEqual((m["credit"], m["debit"], m["net"]), (50000.0, 20750.0, 29250.0))
        self.assertEqual((m["credit_count"], m["debit_count"]), (1, 3))  # rent, swiggy, zomato
        self.assertEqual((m["key"], m["label"]), ("2026-10", "October 2026"))

    def test_year_to_date_covers_january_to_today_only(self):
        y = self.get()["ytd"]
        self.assertEqual(y["credit"], 95000.0)  # 50,000 + 45,000
        self.assertEqual(y["debit"], 41999.0)  # Oct 20,750 + Sep 21,249; not last year's 111, not December's 777
        self.assertEqual(y["net"], 53001.0)
        self.assertEqual(y["label"], "Jan – Oct 2026")

    def test_savings_rate_is_the_share_of_income_kept(self):
        d = self.get()
        self.assertEqual(d["month"]["savings_rate"], 58.5)  # 29,250 of 50,000
        self.assertEqual(d["ytd"]["savings_rate"], round(53001 / 95000 * 100, 1))

    def test_excluded_money_is_reported_not_silently_dropped(self):
        e = self.get()["excluded"]
        self.assertEqual((e["transfers"], e["transfers_count"]), (6500.0, 3))  # myself + wallet top-up + marked row
        self.assertEqual((e["card_payments"], e["card_payments_count"]), (8000.0, 1))
        self.assertEqual(e["total"], 14500.0)

    def test_marking_a_row_as_transfers_removes_it_from_spending(self):
        before = self.get()["month"]["debit"]
        self.add_txn(ME["sub"], "Mystery payee", 1234, date="2026-10-11", n=99)
        self.assertEqual(self.get()["month"]["debit"], before + 1234)
        self.add_txn(ME["sub"], "Another payee", 777, date="2026-10-11", category="Transfers", n=98)
        self.assertEqual(self.get()["month"]["debit"], before + 1234)  # unchanged: it is a transfer

    def test_compares_like_for_like_days_with_last_month(self):
        v = self.get()["month"]["vs_last_month"]
        # Oct 1-18 vs Sep 1-18: debit 20,750 vs 20,250 (the 999 on Sep 25 is outside the window); credit 50,000 vs 45,000
        self.assertEqual(v["debit_pct"], 2.5)
        self.assertEqual(v["credit_pct"], 11.1)
        self.assertEqual(v["net_change"], 29250.0 - (45000.0 - 20250.0))
        self.assertTrue(v["previous_has_data"])
        self.assertIn("first 18 days of September", v["basis"])

    def test_no_percentage_when_there_is_nothing_to_compare_with(self):
        self.get()  # warm
        with patch("src.dashboard.today_ist", return_value=date(2026, 9, 18)):
            d = self.client.get("/api/dashboard", headers=self.h).json()
        # August has only an investment: no August cash flow to compare September with
        self.assertIsNone(d["month"]["vs_last_month"]["debit_pct"])
        self.assertFalse(d["month"]["vs_last_month"]["previous_has_data"])

    def test_current_month_boundary_on_the_first_day(self):
        with patch("src.dashboard.today_ist", return_value=date(2026, 10, 1)):
            d = self.client.get("/api/dashboard", headers=self.h).json()
        self.assertEqual((d["month"]["credit"], d["month"]["debit"]), (50000.0, 0.0))  # the 2nd onwards is still the future
        self.assertEqual(d["month"]["vs_last_month"]["basis"], "first 1 day of September")

    def test_new_year_boundary(self):
        with patch("src.dashboard.today_ist", return_value=date(2026, 1, 5)):
            d = self.client.get("/api/dashboard", headers=self.h).json()
        self.assertEqual(d["ytd"]["label"], "January 2026")
        self.assertEqual((d["ytd"]["credit"], d["ytd"]["debit"]), (0.0, 0.0))


class TestInvestments(DashboardCase):
    def test_sips_and_ipos_are_separate_and_never_part_of_cash_flow(self):
        i = self.get()["investments"]
        self.assertEqual((i["ytd"]["sip"], i["ytd"]["ipo"], i["ytd"]["other"], i["ytd"]["total"]), (10000.0, 14586.0, 2000.0, 26586.0))
        self.assertEqual((i["month"]["sip"], i["month"]["ipo"], i["month"]["other"]), (5000.0, 14586.0, 0.0))
        self.assertEqual((i["ytd"]["sip_count"], i["ytd"]["ipo_count"]), (2, 1))

    def test_allocation_percentages_add_up_and_skip_empty_kinds(self):
        a = self.get()["investments"]["allocation"]
        self.assertEqual([x["kind"] for x in a], ["sip", "ipo", "other"])
        self.assertAlmostEqual(sum(x["percentage"] for x in a), 100.0, delta=0.2)
        self.assertEqual(a[0]["label"], "SIPs & mutual funds")


class TestInsights(DashboardCase):
    def test_categories_are_this_months_spending_with_shares_that_sum_to_the_whole(self):
        cats = self.get()["categories"]
        self.assertEqual([c["category"] for c in cats], ["Rent", "Food"])
        self.assertEqual(cats[0]["amount"], 20000.0)
        self.assertAlmostEqual(sum(c["percentage"] for c in cats), 100.0, delta=0.2)

    def test_small_categories_roll_up_into_one_row(self):
        for i in range(8):
            self.add_txn(ME["sub"], f"Shop {i}", 10 + i, date="2026-10-14", category=["Travel", "Shopping", "Bills", "Entertainment", "Groceries", "Subscriptions", "Investments", "Other"][i], n=200 + i)
        cats = self.get()["categories"]
        self.assertEqual(len(cats), 7)  # six named + "Other categories"
        self.assertEqual(cats[-1]["category"], "Other categories")

    def test_largest_transactions_are_this_months_real_ones_only(self):
        largest = self.get()["largest"]
        self.assertEqual([t["merchant"] for t in largest["debits"]], ["Landlord", "Zomato", "Swiggy"])  # no CRED, no self
        self.assertEqual([t["merchant"] for t in largest["credits"]], ["Salary Co"])

    def test_twelve_month_trend_with_gaps_marked(self):
        trend = self.get()["trend"]
        self.assertEqual(len(trend), 12)
        self.assertEqual((trend[0]["month_key"], trend[-1]["month_key"]), ("2025-11", "2026-10"))
        by = {t["month_key"]: t for t in trend}
        self.assertEqual((by["2026-09"]["credit"], by["2026-09"]["debit"]), (45000.0, 21249.0))
        self.assertEqual((by["2026-10"]["credit"], by["2026-10"]["debit"], by["2026-10"]["net"]), (50000.0, 20750.0, 29250.0))
        self.assertFalse(by["2026-07"]["has_data"])
        self.assertEqual(by["2026-07"]["debit"], 0.0)
        self.assertEqual(by["2026-10"]["label"], "Oct 26")

    def test_last_years_december_row_is_in_the_trend_window_but_not_year_to_date(self):
        by = {t["month_key"]: t for t in self.get()["trend"]}
        self.assertEqual(by["2025-12"]["debit"], 111.0)

    def test_recent_activity_is_newest_first(self):
        recent = self.get()["recent"]
        self.assertEqual(len(recent), 6)
        dates = [r["date"] for r in recent]
        self.assertEqual(dates, sorted(dates, reverse=True))

    def test_the_dashboard_says_what_it_cannot_know(self):
        keys = {u["key"] for u in self.get()["unavailable"]}
        self.assertEqual(keys, {"balance", "budget", "investment_performance"})


class TestCommitmentsAndAlerts(DashboardCase):
    def setUp(self):
        super().setUp()
        with self.Session() as s:
            me = ME["sub"]
            s.add(Bill(user_id=me, biller_name="HDFC Card", amount_due=4200, due_date="2026-10-15", source_email_id="b1", status="pending"))
            s.add(Bill(user_id=me, biller_name="Electricity", amount_due=800, due_date="2026-10-22", source_email_id="b2", status="pending"))
            s.add(Bill(user_id=me, biller_name="Far away", amount_due=1, due_date="2026-12-30", source_email_id="b3", status="pending"))
            s.add(Bill(user_id=me, biller_name="Paid already", amount_due=5, due_date="2026-10-16", source_email_id="b4", status="paid"))
            s.commit()
        # Subscriptions are detected from the charges themselves, not typed in
        for i, (day, amount) in enumerate([("2026-07-20", 499), ("2026-08-20", 499), ("2026-09-20", 649)]):
            self.add_txn(me, "Netflix", amount, date=day, category="Entertainment", n=500 + i)
        for i, day in enumerate(["2025-01-01", "2026-01-01"]):
            self.add_txn(me, "Cloud storage", 1200, date=day, category="Subscriptions", n=510 + i)
        for i, day in enumerate(["2026-01-05", "2026-02-05", "2026-03-05"]):
            self.add_txn(me, "Cancelled", 999, date=day, n=520 + i)  # stopped months ago: not active

    def test_bills_within_30_days_are_listed_with_their_state(self):
        bills = self.get()["commitments"]["bills"]
        self.assertEqual([(b["name"], b["state"], b["days_left"]) for b in bills], [("HDFC Card", "overdue", -3), ("Electricity", "soon", 4)])

    def test_recurring_total_is_monthly_equivalent_of_active_subscriptions_only(self):
        r = self.get()["recurring"]
        # Rent repeats monthly too; "Cancelled" stopped charging months ago
        self.assertEqual(r["count"], 3)
        self.assertEqual(r["monthly_total"], 20000.0 + 649.0 + 100.0)  # the yearly 1,200 counts as 100 a month
        self.assertEqual(r["items"][0]["name"], "Landlord")

    def test_upcoming_subscription_charges_within_two_weeks(self):
        subs = self.get()["commitments"]["subscriptions"]
        self.assertEqual([(s["name"], s["days_left"]) for s in subs], [("Landlord", 14), ("Netflix", 3)])

    def test_alerts_rank_overdue_first_and_include_price_rises(self):
        alerts = self.get()["alerts"]
        kinds = [a["kind"] for a in alerts]
        self.assertEqual(kinds[0], "bill_overdue")
        self.assertIn("bill_due", kinds)
        self.assertIn("price_hike", kinds)
        self.assertEqual(alerts[0]["severity"], "high")
        self.assertIn("3 days ago", alerts[0]["detail"])


class TestEmptyAndIsolation(DashboardCase):
    def test_a_brand_new_account_gets_honest_zeros_not_invented_numbers(self):
        newbie = {"sub": "local|new@example.com", "email": "new@example.com", "name": "New User"}
        d = self.get(_bearer(newbie))
        self.assertFalse(d["data"]["has_transactions"])
        self.assertFalse(d["data"]["has_month_data"])
        self.assertEqual((d["ytd"]["credit"], d["ytd"]["debit"], d["ytd"]["net"]), (0.0, 0.0, 0.0))
        self.assertIsNone(d["ytd"]["savings_rate"])
        self.assertIsNone(d["month"]["savings_rate"])
        self.assertEqual(d["categories"], [])
        self.assertEqual(d["recent"], [])
        self.assertEqual(len(d["trend"]), 12)
        self.assertTrue(all(not t["has_data"] for t in d["trend"]))
        self.assertEqual(d["investments"]["ytd"]["total"], 0.0)

    def test_savings_rate_is_blank_when_there_was_spending_but_no_income(self):
        only_spender = {"sub": "local|s@example.com", "email": "s@example.com", "name": "Only Spender"}
        self.add_txn(only_spender["sub"], "Cafe", 100, date="2026-10-10", n=300)
        d = self.get(_bearer(only_spender))
        self.assertEqual(d["month"]["debit"], 100.0)
        self.assertIsNone(d["month"]["savings_rate"])

    def test_savings_rate_goes_negative_when_spending_exceeds_income(self):
        over = {"sub": "local|o@example.com", "email": "o@example.com", "name": "Over Spender"}
        self.add_txn(over["sub"], "Pay", 1000, type="credit", date="2026-10-01", n=301)
        self.add_txn(over["sub"], "Shop", 1500, date="2026-10-02", n=302)
        self.assertEqual(self.get(_bearer(over))["month"]["savings_rate"], -50.0)

    def test_other_users_data_never_appears(self):
        theirs = self.get(_bearer(USER_B))
        self.assertEqual(theirs["month"]["debit"], 99999.0)
        self.assertNotEqual(self.get()["month"]["debit"], 20750.0 + 99999.0)

    def test_requires_sign_in_in_production(self):
        import os

        from src import auth

        with patch.dict(os.environ, {"ENV": "production"}), patch.object(auth, "is_auth0_configured", return_value=False):
            self.assertEqual(self.client.get("/api/dashboard").status_code, 401)

    def test_dashboard_and_list_agree_on_what_a_month_is(self):
        # The list's raw totals include the excluded rows; the dashboard's cash flow does not. Both are correct for
        # what they say, so the list's total must be exactly dashboard cash flow + the excluded debits + the bill row.
        listing = self.client.get("/api/transactions?month=2026-10&limit=1", headers=self.h).json()["period_summary"]
        month = self.get()["month"]
        excluded_oct = 5000 + 8000 + 1000 + 500
        self.assertEqual(listing["total_debit"], month["debit"] + excluded_oct + 12345 + 777 * 0)  # statement counts as a bill there
        self.assertEqual(listing["total_credit"], month["credit"])


class TestSearchFilters(IsolationTestCase):
    def setUp(self):
        super().setUp()
        self.h = _bearer(ME)
        me = ME["sub"]
        self.add_txn(me, "Swiggy", 300, date="2026-09-05", account_last4="1234", n=1)
        self.add_txn(me, "Swiggy Instamart", 700, date="2026-10-10", account_last4="1234", n=2)
        self.add_txn(me, "Zomato", 450, date="2026-10-06", account_last4="5678", n=3)
        self.add_txn(me, "SWIGGY GENIE", 120, date="2026-10-15", account_last4="5678", type="credit", n=4)

    def total(self, query):
        res = self.client.get(f"/api/transactions?{query}", headers=self.h)
        self.assertEqual(res.status_code, 200, res.text)
        return res.json()["total"]

    def test_merchant_matches_part_of_a_name_ignoring_case(self):
        self.assertEqual(self.total("merchant=swig"), 3)
        self.assertEqual(self.total("merchant=INSTA"), 1)
        self.assertEqual(self.total("merchant=%25"), 0)  # wildcards are literal

    def test_merchant_and_dates_combine_rather_than_override_each_other(self):
        self.assertEqual(self.total("merchant=swiggy&start_date=2026-10-01&end_date=2026-10-31"), 2)
        self.assertEqual(self.total("merchant=swiggy&month=2026-09"), 1)
        self.assertEqual(self.total("merchant=zomato&month=2026-09"), 0)

    def test_amount_range_is_inclusive(self):
        self.assertEqual(self.total("min_amount=300&max_amount=450"), 2)
        self.assertEqual(self.total("min_amount=500"), 1)
        self.assertEqual(self.total("max_amount=120"), 1)

    def test_account_filter_uses_the_last_four_digits(self):
        self.assertEqual(self.total("account=1234"), 2)
        self.assertEqual(self.total("account=XX5678"), 2)

    def test_everything_together(self):
        self.assertEqual(self.total("merchant=swiggy&type=debit&min_amount=200&account=1234&start_date=2026-10-01"), 1)

    def test_summary_follows_the_combined_filters(self):
        s = self.client.get("/api/transactions?merchant=swiggy&start_date=2026-10-01", headers=self.h).json()["period_summary"]
        self.assertEqual((s["total_debit"], s["total_credit"], s["net"]), (700.0, 120.0, -580.0))

    def test_inverted_amount_range_is_rejected(self):
        res = self.client.get("/api/transactions?min_amount=500&max_amount=100", headers=self.h)
        self.assertEqual(res.status_code, 400)
        self.assertIn("max_amount", res.json()["detail"])

    def test_negative_amounts_are_rejected(self):
        self.assertEqual(self.client.get("/api/transactions?min_amount=-1", headers=self.h).status_code, 422)


class TestReconciliationWithTheTransactionList(DashboardCase):
    def test_the_list_says_how_much_of_its_total_home_leaves_out(self):
        r = self.client.get("/api/transactions?month=2026-10&limit=5", headers=self.h).json()["period_summary"]
        out = r["excluded_from_home"]
        # paying myself 5,000 + CRED 8,000 + wallet 1,000 ("Transfers") + wallet top-up 500
        self.assertEqual((out["debit"], out["credit"], out["count"]), (14500.0, 0.0, 4))

    def test_list_total_minus_excluded_equals_the_home_figure(self):
        with patch("src.dashboard.today_ist", return_value=TODAY):
            home = self.client.get("/api/dashboard", headers=self.h).json()["month"]
        # the list also includes the statement row ("bill", 12,345), which Home does not count as money leaving
        listed = self.client.get("/api/transactions?month=2026-10&limit=5", headers=self.h).json()["period_summary"]
        reconciled = listed["total_debit"] - listed["excluded_from_home"]["debit"] - 12345
        self.assertEqual(round(reconciled, 2), home["debit"])

    def test_a_search_with_nothing_excluded_reports_zero(self):
        r = self.client.get("/api/transactions?merchant=swiggy", headers=self.h).json()["period_summary"]
        self.assertEqual(r["excluded_from_home"], {"debit": 0.0, "credit": 0.0, "count": 0})


class TestDatabaseInstanceId(DashboardCase):
    def test_is_stable_and_exposed_on_health_and_dashboard(self):
        a = self.client.get("/api/health", headers=self.h).json()["instance_id"]
        b = self.client.get("/api/health").json()["instance_id"]
        with patch("src.dashboard.today_ist", return_value=TODAY):
            c = self.client.get("/api/dashboard", headers=self.h).json()["instance_id"]
        self.assertTrue(a)
        self.assertEqual({a, b, c}, {a})

    def test_a_recreated_database_has_a_different_id(self):
        from sqlalchemy import delete
        from src.db import AppMeta

        before = self.client.get("/api/health").json()["instance_id"]
        with self.Session() as s:
            s.execute(delete(AppMeta))  # what a wiped-and-recreated database looks like
            s.commit()
        self.assertNotEqual(before, self.client.get("/api/health").json()["instance_id"])
