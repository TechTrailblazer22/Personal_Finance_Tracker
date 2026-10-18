"""Payee search (dropdown) and the payee / duration filters on the transaction list."""

from tests.test_isolation_and_security import USER_A, USER_B, IsolationTestCase, _bearer


class PayeeTestCase(IsolationTestCase):
    def setUp(self):
        super().setUp()
        self.h = _bearer(USER_A)
        a = USER_A["sub"]
        # Swiggy appears under three spellings across September and October
        self.add_txn(a, "Swiggy", 300, date="2026-09-05", n=1)
        self.add_txn(a, "SWIGGY", 200, date="2026-09-20", n=2)
        self.add_txn(a, "Swiggy", 100, date="2026-10-02", n=3)
        self.add_txn(a, "  swiggy  ", 50, date="2026-10-09", n=4)
        self.add_txn(a, "Swiggy Instamart", 700, date="2026-10-10", n=5)
        self.add_txn(a, "Rahul Sharma", 1000, type="credit", date="2026-09-15", n=6)
        self.add_txn(a, "Rahul Sharma", 250, date="2026-09-30", n=7)
        self.add_txn(a, "Rahul Sharma", 400, date="2026-10-01T09:30:00", n=8)
        self.add_txn(a, "Zomato", 450, date="2026-10-06", n=9)
        self.add_txn(a, "Rahul Verma", 90, date="2026-08-30", n=10)
        self.add_txn(USER_B["sub"], "Swiggy", 99999, date="2026-09-05", n=11)  # someone else's, must never show

    def payees(self, query=""):
        res = self.client.get(f"/api/payees{query}", headers=self.h)
        self.assertEqual(res.status_code, 200, res.text)
        return res.json()

    def txns(self, query):
        res = self.client.get(f"/api/transactions?{query}", headers=self.h)
        self.assertEqual(res.status_code, res.status_code)
        return res


class TestPayeeDropdown(PayeeTestCase):
    def test_spelling_variants_are_one_payee_with_combined_numbers(self):
        swiggy = next(p for p in self.payees("?q=swiggy")["items"] if p["name"].lower() == "swiggy")
        self.assertEqual(swiggy["count"], 4)
        self.assertEqual(swiggy["total_debit"], 650.0)
        self.assertEqual(swiggy["last_date"], "2026-10-09")

    def test_the_most_common_spelling_is_shown(self):
        names = [p["name"] for p in self.payees("?q=swiggy")["items"]]
        self.assertIn("Swiggy", names)  # 2 x "Swiggy" beats "SWIGGY" and "swiggy"
        self.assertNotIn("SWIGGY", names)

    def test_matches_anywhere_in_the_name_ignoring_case(self):
        self.assertEqual({p["name"] for p in self.payees("?q=SHARMA")["items"]}, {"Rahul Sharma"})
        self.assertEqual({p["name"] for p in self.payees("?q=rahul")["items"]}, {"Rahul Sharma", "Rahul Verma"})
        self.assertEqual({p["name"] for p in self.payees("?q=omat")["items"]}, {"Zomato"})

    def test_names_starting_with_the_text_come_first_then_busiest(self):
        names = [p["name"] for p in self.payees("?q=swi")["items"]]
        self.assertEqual(names[0], "Swiggy")  # 4 transactions
        self.assertEqual(names[1], "Swiggy Instamart")

    def test_without_a_query_the_busiest_payees_are_offered(self):
        names = [p["name"] for p in self.payees()["items"]]
        self.assertEqual(names[0], "Swiggy")
        self.assertEqual(names[1], "Rahul Sharma")

    def test_credit_and_debit_are_reported_separately(self):
        rahul = next(p for p in self.payees("?q=sharma")["items"])
        self.assertEqual((rahul["count"], rahul["total_credit"], rahul["total_debit"]), (3, 1000.0, 650.0))

    def test_limit_and_total(self):
        data = self.payees("?limit=2")
        self.assertEqual(len(data["items"]), 2)
        self.assertEqual(data["total"], 5)  # swiggy, swiggy instamart, rahul sharma, rahul verma, zomato

    def test_wildcard_characters_are_literal(self):
        self.assertEqual(self.payees("?q=%25")["items"], [])
        self.assertEqual(self.payees("?q=_")["items"], [])

    def test_never_includes_another_users_payees_or_amounts(self):
        swiggy = next(p for p in self.payees("?q=swiggy")["items"] if p["name"] == "Swiggy")
        self.assertNotEqual(swiggy["total_debit"], 650.0 + 99999)
        theirs = self.client.get("/api/payees?q=swiggy", headers=_bearer(USER_B)).json()["items"]
        self.assertEqual([(p["name"], p["total_debit"]) for p in theirs], [("Swiggy", 99999.0)])

    def test_requires_sign_in_in_production(self):
        import os
        from unittest.mock import patch

        from src import auth

        with patch.dict(os.environ, {"ENV": "production"}), patch.object(auth, "is_auth0_configured", return_value=False):
            self.assertEqual(self.client.get("/api/payees").status_code, 401)

    def test_blank_merchants_are_not_offered(self):
        self.add_txn(USER_A["sub"], "   ", 5, date="2026-10-11", n=99)
        self.assertNotIn("", [p["name"].strip() for p in self.payees()["items"]])


class TestPayeeFilter(PayeeTestCase):
    def test_payee_returns_every_spelling_and_exact_name_only(self):
        data = self.client.get("/api/transactions?payee=swiggy&limit=50", headers=self.h).json()
        self.assertEqual(data["total"], 4)  # not 'Swiggy Instamart', not the other user's row
        self.assertEqual(sorted(i["amount"] for i in data["items"]), [50.0, 100.0, 200.0, 300.0])

    def test_payee_matching_ignores_case_and_surrounding_spaces(self):
        for spelling in ("SWIGGY", "  Swiggy  ", "swiggy"):
            data = self.client.get("/api/transactions", params={"payee": spelling}, headers=self.h).json()
            self.assertEqual(data["total"], 4, spelling)

    def test_totals_are_for_that_payee_only(self):
        s = self.client.get("/api/transactions?payee=Rahul Sharma", headers=self.h).json()["period_summary"]
        self.assertEqual((s["total_credit"], s["total_debit"], s["net"]), (1000.0, 650.0, 350.0))
        self.assertEqual((s["credit_count"], s["debit_count"]), (1, 2))

    def test_payee_with_a_month(self):
        s = self.client.get("/api/transactions?payee=Rahul Sharma&month=2026-09", headers=self.h).json()["period_summary"]
        self.assertEqual((s["total_credit"], s["total_debit"], s["net"]), (1000.0, 250.0, 750.0))

    def test_payee_with_a_custom_duration_spanning_months_is_inclusive_at_both_ends(self):
        s = self.client.get(
            "/api/transactions?payee=Rahul Sharma&start_date=2026-09-30&end_date=2026-10-01", headers=self.h
        ).json()
        self.assertEqual(sorted(i["amount"] for i in s["items"]), [250.0, 400.0])  # the 30th and the 1st (with a time)
        self.assertEqual(s["period_summary"]["total_debit"], 650.0)

    def test_duration_alone_works_without_a_payee(self):
        data = self.client.get("/api/transactions?start_date=2026-10-01&end_date=2026-10-31&limit=50", headers=self.h).json()
        self.assertEqual(data["total"], 5)  # Oct 1 Rahul, 2 Swiggy, 6 Zomato, 9 swiggy, 10 Instamart

    def test_open_ended_durations(self):
        after = self.client.get("/api/transactions?start_date=2026-10-06", headers=self.h).json()["total"]
        before = self.client.get("/api/transactions?end_date=2026-09-05", headers=self.h).json()["total"]
        self.assertEqual(after, 3)  # Oct 6 Zomato, Oct 9 swiggy, Oct 10 instamart
        self.assertEqual(before, 2)  # Aug 30, Sep 5

    def test_single_day_duration(self):
        data = self.client.get("/api/transactions?start_date=2026-09-05&end_date=2026-09-05", headers=self.h).json()
        self.assertEqual([i["amount"] for i in data["items"]], [300.0])

    def test_payee_filter_combines_with_type(self):
        s = self.client.get("/api/transactions?payee=Rahul Sharma&type=credit", headers=self.h).json()["period_summary"]
        self.assertEqual((s["total_credit"], s["total_debit"]), (1000.0, 0.0))

    def test_unknown_payee_is_an_empty_result_with_zero_totals(self):
        data = self.client.get("/api/transactions?payee=Nobody", headers=self.h).json()
        self.assertEqual((data["total"], data["items"]), (0, []))
        self.assertEqual((data["period_summary"]["net"], data["period_summary"]["count"]), (0.0, 0))

    def test_bad_dates_are_rejected_with_a_clear_message(self):
        for query, fragment in [
            ("start_date=yesterday", "start_date"),
            ("end_date=31/12/2026", "end_date"),
            ("start_date=2026-10-10&end_date=2026-10-01", "before start_date"),
        ]:
            res = self.client.get(f"/api/transactions?{query}", headers=self.h)
            self.assertEqual(res.status_code, 400, query)
            self.assertIn(fragment, res.json()["detail"])

    def test_paging_through_a_payee_still_reports_whole_payee_totals(self):
        page = self.client.get("/api/transactions?payee=swiggy&limit=1&offset=1", headers=self.h).json()
        self.assertEqual(len(page["items"]), 1)
        self.assertEqual(page["total"], 4)
        self.assertEqual(page["period_summary"]["total_debit"], 650.0)

    def test_another_users_rows_never_leak_in_through_a_payee_filter(self):
        data = self.client.get("/api/transactions?payee=Swiggy", headers=_bearer(USER_B)).json()
        self.assertEqual(data["period_summary"]["total_debit"], 99999.0)
        self.assertEqual(data["total"], 1)
