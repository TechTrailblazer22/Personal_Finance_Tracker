"""Unit tests for Phase 6 automation scheduler and notification dispatch."""

import unittest
from unittest.mock import MagicMock, patch

from src.models import TransactionRecord
from src.notifier import Notifier
from src.scheduler import SyncScheduler


class TestSchedulerAndNotifier(unittest.TestCase):
    """Test suite for Notifier and SyncScheduler."""

    def setUp(self) -> None:
        self.notifier = Notifier()

    def test_notify_transaction_formatting(self) -> None:
        """Verify transaction alert formatting and dispatch call."""
        rec = TransactionRecord(
            date="2026-10-10",
            amount=1450.00,
            currency="INR",
            type="debit",
            merchant="Swiggy",
            account_last4="4321",
            category="Food",
            source_email_id="mock_id_99",
            confidence="high",
        )

        with patch.object(self.notifier, "send_desktop_notification") as mock_desktop, \
             patch.object(self.notifier, "send_telegram_notification") as mock_tg:
            self.notifier.notify_transaction(rec)

            mock_desktop.assert_called_once()
            args, _ = mock_desktop.call_args
            self.assertIn("DEBIT Rs. 1,450.00", args[0])
            self.assertIn("Swiggy", args[1])
            self.assertIn("Food", args[1])

            mock_tg.assert_called_once()
            tg_msg, _ = mock_tg.call_args
            self.assertIn("Rs. 1,450.00", tg_msg[0])

    def test_notify_sync_summary(self) -> None:
        """Verify batch sync summary notification formatting."""
        with patch.object(self.notifier, "send_desktop_notification") as mock_desktop:
            self.notifier.notify_sync_summary(new_count=3, total_amount=2450.00)
            mock_desktop.assert_called_once()
            args, _ = mock_desktop.call_args
            self.assertIn("3 New Transaction(s)", args[0])
            self.assertIn("Rs. 2,450.00", args[1])

    def test_sync_scheduler_initialization(self) -> None:
        """Verify scheduler sets configured interval and notifier."""
        sched = SyncScheduler(interval_minutes=30, enable_notifications=True)
        self.assertEqual(sched.interval_minutes, 30)
        self.assertIsNotNone(sched.notifier)


if __name__ == "__main__":
    unittest.main()
