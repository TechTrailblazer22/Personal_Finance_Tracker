"""Interactive test utility to verify phone alerts via ntfy.sh and Telegram.

Usage:
  python scripts/test_alerts.py
  python scripts/test_alerts.py --scenario large
  python scripts/test_alerts.py --scenario merge
  python scripts/test_alerts.py --scenario budget
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

# Add project root to sys.path
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from src.models import TransactionRecord
from src.notifier import Notifier


def main() -> None:
    if hasattr(sys.stdout, "reconfigure"):
        try:
            sys.stdout.reconfigure(encoding="utf-8", errors="replace")
        except Exception:
            pass

    parser = argparse.ArgumentParser(description="Test Finance Tracker Phone Push Alerts")
    parser.add_argument(
        "--scenario",
        choices=["all", "normal", "large", "merge", "budget", "summary"],
        default="all",
        help="Alert scenario to trigger",
    )
    args = parser.parse_args()

    notifier = Notifier()

    print("\n" + "=" * 65)
    print("🔔 FINANCE TRACKER - PHONE PUSH ALERTS TEST HARNESS")
    print("=" * 65)
    print(f"ntfy.sh Server:   {notifier.ntfy_server}")
    print(f"ntfy.sh Topic:    {notifier.ntfy_topic}")
    print(f"Dashboard URL:    {notifier.dashboard_url}")
    print(f"Telegram Enabled: {notifier.telegram_enabled}")
    print(f"Desktop Toasts:   {notifier.enable_desktop}")
    print("-" * 65)
    print(f"👉 On your phone: open the 'ntfy' app and subscribe to: {notifier.ntfy_topic}")
    print("=" * 65 + "\n")

    scenarios = [args.scenario] if args.scenario != "all" else ["normal", "large", "merge", "budget", "summary"]

    for sc in scenarios:
        if sc == "normal":
            print("1. Sending Normal Transaction Alert (₹350 Swiggy)...")
            record = TransactionRecord(
                date="2026-10-11",
                amount=350.0,
                currency="INR",
                type="debit",
                merchant="Swiggy",
                account_last4="4321",
                category="Food & Dining",
                confidence="high",
            )
            notifier.notify_transaction(record, is_merged=False, source_name="Google Pay")
            print("   ✅ Dispatched: Normal debit alert.")

        elif sc == "large":
            print("\n2. Sending High-Value Alert (₹12,499 Croma Electronics)...")
            record = TransactionRecord(
                date="2026-10-11",
                amount=12499.0,
                currency="INR",
                type="debit",
                merchant="Croma Electronics",
                account_last4="9876",
                category="Electronics",
                confidence="high",
            )
            notifier.notify_transaction(record, is_merged=False, source_name="HDFC Bank")
            print("   ✅ Dispatched: High-priority large transaction alert.")

        elif sc == "merge":
            print("\n3. Sending Cross-Source Merged Alert (₹850 Uber)...")
            record = TransactionRecord(
                date="2026-10-11",
                amount=850.0,
                currency="INR",
                type="debit",
                merchant="Uber India",
                account_last4="1122",
                category="Travel",
                confidence="high",
            )
            notifier.notify_transaction(record, is_merged=True, source_name="Google Pay + Gmail")
            print("   ✅ Dispatched: Merged cross-source confirmation alert.")

        elif sc == "budget":
            print("\n4. Sending Daily Budget Warning Alert...")
            notifier.notify_budget_warning(current_spending=11500.0, limit=10000.0, period="Daily")
            print("   ✅ Dispatched: Budget limit overrun alert.")

        elif sc == "summary":
            print("\n5. Sending Sync Summary Alert...")
            notifier.notify_sync_summary(new_count=4, total_amount=14200.0)
            print("   ✅ Dispatched: Sync completion summary alert.")

    print("\n" + "=" * 65)
    print("🎉 All test alerts have been dispatched!")
    print("Check your Android phone's ntfy app or notification shade.")
    print("=" * 65 + "\n")


if __name__ == "__main__":
    main()
