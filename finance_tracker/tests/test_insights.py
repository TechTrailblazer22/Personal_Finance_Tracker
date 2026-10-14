"""Unit tests for Phase 4 Financial Insights Engine.

Validates:
1. Monthly category spend & 3-month average anomaly flagging (> +30%).
2. Recurring charge / subscription detection and price hike detection.
3. Upcoming bills due in the next 7 days.
4. Investment summary (SIP count, totals, missed SIPs, FD maturities).
5. Plain-language weekly narrative summary generation.
"""

from datetime import date, datetime, timedelta, timezone
from pathlib import Path
import tempfile
import unittest

from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

from src.db import Base, Bill, Investment, Transaction
from src.insights import InsightsEngine


class TestInsightsEngine(unittest.TestCase):
    """Test suite for InsightsEngine metrics, anomalies, and summaries."""

    def setUp(self) -> None:
        """Create temporary in-memory database with populated test records."""
        self.temp_dir = tempfile.TemporaryDirectory()
        self.db_path = Path(self.temp_dir.name) / "test_insights.db"
        self.engine = create_engine(f"sqlite:///{self.db_path.as_posix()}")
        Base.metadata.create_all(bind=self.engine)
        self.SessionLocal = sessionmaker(bind=self.engine)
        self.session = self.SessionLocal()
        self.engine_insights = InsightsEngine(session=self.session)

    def tearDown(self) -> None:
        """Close session and dispose engine to avoid Windows file locks."""
        self.session.close()
        self.engine.dispose()
        self.temp_dir.cleanup()

    def test_monthly_category_spend_and_anomaly_detection(self) -> None:
        """Verify 3-month rolling average calculation and > +30% anomaly flagging."""
        # Baseline: Food spend in past 3 months averaged Rs. 1,000/month
        # M-3 (July), M-2 (August), M-1 (September)
        self.session.add_all([
            Transaction(
                date="2026-07-15", amount=1000.0, type="debit", merchant="Swiggy",
                category="Food", source_email_id="e1", dedup_hash="h1",
            ),
            Transaction(
                date="2026-08-15", amount=1000.0, type="debit", merchant="Zomato",
                category="Food", source_email_id="e2", dedup_hash="h2",
            ),
            Transaction(
                date="2026-09-15", amount=1000.0, type="debit", merchant="Restaurant",
                category="Food", source_email_id="e3", dedup_hash="h3",
            ),
            # Current Month (October): Food jumped to Rs. 1,600 (+60% increase -> ANOMALY!)
            Transaction(
                date="2026-10-05", amount=1600.0, type="debit", merchant="Swiggy",
                category="Food", source_email_id="e4", dedup_hash="h4",
            ),
            # Normal category: Groceries = 1000 vs 1000 avg (0% change -> NOT anomaly)
            Transaction(
                date="2026-07-10", amount=1000.0, type="debit", merchant="Blinkit",
                category="Groceries", source_email_id="e5", dedup_hash="h5",
            ),
            Transaction(
                date="2026-08-10", amount=1000.0, type="debit", merchant="Blinkit",
                category="Groceries", source_email_id="e6", dedup_hash="h6",
            ),
            Transaction(
                date="2026-09-10", amount=1000.0, type="debit", merchant="Blinkit",
                category="Groceries", source_email_id="e7", dedup_hash="h7",
            ),
            Transaction(
                date="2026-10-02", amount=1050.0, type="debit", merchant="Blinkit",
                category="Groceries", source_email_id="e8", dedup_hash="h8",
            ),
        ])
        self.session.commit()

        spends = self.engine_insights.get_monthly_spend_by_category(target_month="2026-10")
        spend_map = {s.category: s for s in spends}

        # Food: Current = 1600, Avg = 1000, Pct Change = +60.0%
        food = spend_map.get("Food")
        self.assertIsNotNone(food)
        self.assertEqual(food.current_spend, 1600.0)
        self.assertEqual(food.avg_3m_spend, 1000.0)
        self.assertEqual(food.pct_change, 60.0)
        self.assertTrue(food.is_anomaly)
        self.assertIn("+60.0%", food.status_flag)

        # Groceries: Current = 1050, Avg = 1000, Pct Change = +5.0%
        groceries = spend_map.get("Groceries")
        self.assertIsNotNone(groceries)
        self.assertEqual(groceries.current_spend, 1050.0)
        self.assertEqual(groceries.pct_change, 5.0)
        self.assertFalse(groceries.is_anomaly)

    def test_detect_subscriptions_and_price_hike(self) -> None:
        """Verify detection of recurring monthly subscriptions and price increases."""
        self.session.add_all([
            # Netflix: Month 1 = 649, Month 2 = 799 (Price hike of Rs. 150!)
            Transaction(
                date="2026-08-10", amount=649.0, type="debit", merchant="Netflix",
                category="Entertainment", source_email_id="n1", dedup_hash="hn1",
            ),
            Transaction(
                date="2026-09-10", amount=799.0, type="debit", merchant="Netflix",
                category="Entertainment", source_email_id="n2", dedup_hash="hn2",
            ),
            # Spotify: Month 1 = 119, Month 2 = 119 (No price hike)
            Transaction(
                date="2026-08-15", amount=119.0, type="debit", merchant="Spotify",
                category="Entertainment", source_email_id="s1", dedup_hash="hs1",
            ),
            Transaction(
                date="2026-09-15", amount=119.0, type="debit", merchant="Spotify",
                category="Entertainment", source_email_id="s2", dedup_hash="hs2",
            ),
        ])
        self.session.commit()

        subs = self.engine_insights.detect_subscriptions()
        sub_map = {s.merchant: s for s in subs}

        # Verify Netflix detection and price increase
        netflix = sub_map.get("Netflix")
        self.assertIsNotNone(netflix)
        self.assertEqual(netflix.latest_amount, 799.0)
        self.assertEqual(netflix.previous_amount, 649.0)
        self.assertTrue(netflix.price_hike_detected)
        self.assertEqual(netflix.price_change, 150.0)

        # Verify Spotify detection with NO price hike
        spotify = sub_map.get("Spotify")
        self.assertIsNotNone(spotify)
        self.assertEqual(spotify.latest_amount, 119.0)
        self.assertFalse(spotify.price_hike_detected)

    def test_upcoming_bills_within_7_days(self) -> None:
        """Verify filtering of upcoming bills due in next 7 days and overdue bills."""
        today = date(2026, 10, 10)
        self.session.add_all([
            # Bill 1: Due in 3 days (within 7 days) -> Should be included
            Bill(
                biller_name="SBI Card Bill", amount_due=14500.0, due_date="2026-10-13",
                status="pending", source_email_id="b1",
            ),
            # Bill 2: Due in 20 days -> Should be excluded from 7-day query
            Bill(
                biller_name="Airtel Broadband", amount_due=1178.0, due_date="2026-10-30",
                status="pending", source_email_id="b2",
            ),
            # Bill 3: Overdue by 2 days -> Should be included and marked overdue
            Bill(
                biller_name="BESCOM Electricity", amount_due=1850.0, due_date="2026-10-08",
                status="pending", source_email_id="b3",
            ),
        ])
        self.session.commit()

        upcoming = self.engine_insights.get_upcoming_bills(days_ahead=7, reference_date=today)
        self.assertEqual(len(upcoming), 2)

        biller_names = [b.biller_name for b in upcoming]
        self.assertIn("SBI Card Bill", biller_names)
        self.assertIn("BESCOM Electricity", biller_names)
        self.assertNotIn("Airtel Broadband", biller_names)

        # Verify overdue flag
        overdue_bill = next(b for b in upcoming if b.biller_name == "BESCOM Electricity")
        self.assertTrue(overdue_bill.is_overdue)
        self.assertEqual(overdue_bill.days_until_due, -2)

    def test_investment_summary_metrics(self) -> None:
        """Verify SIP counts, total amounts, and FD activity tracking."""
        self.session.add_all([
            Investment(
                date="2026-10-01", institution="Zerodha", investment_type="SIP",
                amount=5000.0, status="success", source_email_id="inv1",
            ),
            Investment(
                date="2026-10-05", institution="Groww", investment_type="SIP",
                amount=2500.0, status="success", source_email_id="inv2",
            ),
            Investment(
                date="2026-10-08", institution="SBI MF", investment_type="SIP",
                amount=1000.0, status="failed", source_email_id="inv3",
            ),
            Investment(
                date="2026-10-20", institution="HDFC Bank", investment_type="FD",
                amount=50000.0, status="upcoming_maturity", source_email_id="inv4",
            ),
        ])
        self.session.commit()

        summary = self.engine_insights.get_investment_summary()
        self.assertEqual(summary.sip_count, 3)
        self.assertEqual(summary.sip_total_amount, 8500.0)
        self.assertEqual(summary.failed_sips, 1)
        self.assertEqual(summary.upcoming_fd_maturities, 1)
        self.assertIn("Zerodha", summary.active_institutions)
        self.assertIn("Groww", summary.active_institutions)

    def test_weekly_summary_generation(self) -> None:
        """Verify dynamic generation of weekly plain-language summary."""
        today = date(2026, 10, 10)
        self.session.add_all([
            Transaction(
                date="2026-10-06", amount=630.42, type="debit", merchant="BookMyShow",
                category="Entertainment", source_email_id="w1", dedup_hash="hw1",
            ),
            Transaction(
                date="2026-10-08", amount=450.0, type="debit", merchant="Swiggy",
                category="Food", source_email_id="w2", dedup_hash="hw2",
            ),
            Bill(
                biller_name="SBI Card Bill", amount_due=12000.0, due_date="2026-10-15",
                status="pending", source_email_id="wb1",
            ),
        ])
        self.session.commit()

        summary = self.engine_insights.generate_weekly_summary(use_llm=False, reference_date=today)
        self.assertIsInstance(summary, str)
        self.assertIn("Rs. 1,080.42", summary)
        self.assertIn("Entertainment", summary)
        self.assertIn("1 upcoming bill", summary)


if __name__ == "__main__":
    unittest.main()
