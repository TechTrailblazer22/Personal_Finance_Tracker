"""Check the dashboard against a deliberately naive recomputation over random ledgers.

The ledger is generated with every row's role known up front (spending, income, own-account transfer,
card-bill payment, investment, statement, future-dated), so the expected figures come from that knowledge
and a plain loop, not from the code under test.
"""

import random
from collections import defaultdict
from datetime import date, timedelta
from unittest.mock import patch

from tests.test_isolation_and_security import IsolationTestCase, _bearer

TODAY = date(2026, 10, 20)
ME = {"sub": "local|ref@example.com", "email": "ref@example.com", "name": "Rhea Verma"}

SPEND = ["Swiggy", "Zomato", "Big Bazaar", "Uber", "Rent Co", "Pharmacy One", "Amazon"]
CATS = ["Food", "Shopping", "Travel", "Bills", "Other"]


def month_key(d):
    return f"{d.year}-{d.month:02d}"


class TestDashboardAgainstAReference(IsolationTestCase):
    def build(self, seed):
        rnd = random.Random(seed)
        expected = {"ytd": [0.0, 0.0], "month": [0.0, 0.0], "trend": defaultdict(lambda: [0.0, 0.0]), "cats": defaultdict(float),
                    "inv_ytd": 0.0, "inv_month": 0.0, "month_counts": [0, 0], "ytd_counts": [0, 0]}
        n = 0
        for _ in range(rnd.randint(150, 350)):
            n += 1
            d = TODAY - timedelta(days=rnd.randint(-20, 430))  # includes future-dated rows
            amount = round(rnd.uniform(5, 9000), 2)
            role = rnd.choices(["spend", "income", "self", "card", "invest", "statement"], [60, 8, 5, 5, 6, 4])[0]
            iso = d.isoformat() if rnd.random() < 0.8 else f"{d.isoformat()}T{rnd.randint(0, 23):02d}:{rnd.randint(0, 59):02d}:00"
            cat = rnd.choice(CATS)
            if role == "spend":
                self.add_txn(ME["sub"], rnd.choice(SPEND), amount, date=iso, type="debit", category=cat, n=n)
            elif role == "income":
                self.add_txn(ME["sub"], "Employer Pvt Ltd", amount, date=iso, type="credit", category="Other", n=n)
            elif role == "self":
                self.add_txn(ME["sub"], "RHEA  verma", amount, date=iso, type=rnd.choice(["debit", "credit"]), category="Other", n=n)
            elif role == "card":
                self.add_txn(ME["sub"], rnd.choice(["CRED", "HDFC Credit Card Bill"]), amount, date=iso, type="debit", category="Bills", n=n)
            elif role == "invest":
                self.add_txn(ME["sub"], rnd.choice(["IPO - Acme Ltd", "Axis Bluechip Fund"]), amount, date=iso, type="investment", category="Investments", n=n)
            else:
                self.add_txn(ME["sub"], "SBI Card statement", amount, date=iso, type="bill", category="Bills", n=n)

            if d > TODAY:
                continue
            if role in ("spend", "income"):
                i = 1 if role == "spend" else 0
                if d.year == TODAY.year:
                    expected["ytd"][i] += amount
                    expected["ytd_counts"][i] += 1
                if month_key(d) == month_key(TODAY):
                    expected["month"][i] += amount
                    expected["month_counts"][i] += 1
                    if role == "spend":
                        expected["cats"][cat] += amount
                if d >= date(TODAY.year - 1, TODAY.month, 1) + timedelta(days=31) - timedelta(days=0):
                    pass
                expected["trend"][month_key(d)][i] += amount
            elif role == "invest" and d.year == TODAY.year:
                expected["inv_ytd"] += amount
                if month_key(d) == month_key(TODAY):
                    expected["inv_month"] += amount
        return expected

    def check(self, seed):
        expected = self.build(seed)
        with patch("src.dashboard.today_ist", return_value=TODAY):
            d = self.client.get("/api/dashboard", headers=_bearer(ME)).json()
        r2 = lambda x: round(x, 2)
        self.assertAlmostEqual(d["ytd"]["credit"], r2(expected["ytd"][0]), 1, f"seed {seed} ytd credit")
        self.assertAlmostEqual(d["ytd"]["debit"], r2(expected["ytd"][1]), 1, f"seed {seed} ytd debit")
        self.assertAlmostEqual(d["month"]["credit"], r2(expected["month"][0]), 1, f"seed {seed} month credit")
        self.assertAlmostEqual(d["month"]["debit"], r2(expected["month"][1]), 1, f"seed {seed} month debit")
        self.assertEqual((d["month"]["credit_count"], d["month"]["debit_count"]), tuple(expected["month_counts"]), f"seed {seed} month counts")
        self.assertEqual((d["ytd"]["credit_count"], d["ytd"]["debit_count"]), tuple(expected["ytd_counts"]), f"seed {seed} ytd counts")
        self.assertAlmostEqual(d["month"]["net"], r2(expected["month"][0] - expected["month"][1]), 1)
        self.assertAlmostEqual(d["investments"]["ytd"]["total"], r2(expected["inv_ytd"]), 1, f"seed {seed} invested ytd")
        self.assertAlmostEqual(d["investments"]["month"]["total"], r2(expected["inv_month"]), 1, f"seed {seed} invested month")
        for t in d["trend"]:
            want = expected["trend"].get(t["month_key"], [0.0, 0.0])
            self.assertAlmostEqual(t["credit"], r2(want[0]), 1, f"seed {seed} trend credit {t['month_key']}")
            self.assertAlmostEqual(t["debit"], r2(want[1]), 1, f"seed {seed} trend debit {t['month_key']}")
        shown = {c["category"]: c["amount"] for c in d["categories"] if c["category"] != "Other categories"}
        for cat, amount in shown.items():
            self.assertAlmostEqual(amount, r2(expected["cats"][cat]), 1, f"seed {seed} category {cat}")
        self.assertAlmostEqual(sum(c["amount"] for c in d["categories"]), r2(expected["month"][1]), 1, f"seed {seed} categories add up")

    def test_random_ledgers_match_the_reference(self):
        for seed in range(1, 9):
            with self.subTest(seed=seed):
                self.check(seed)
                self.tearDown()
                self.setUp()
