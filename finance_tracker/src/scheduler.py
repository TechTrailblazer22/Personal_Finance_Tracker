"""Background scheduler for periodic Gmail sync and real-time transaction notifications.

Uses APScheduler to execute the Gmail fetch and parse pipeline every 15 minutes,
updating SQLite tables and firing desktop / Telegram alerts whenever new transactions appear.
"""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
import logging
import os
import signal
import sys
import time
from typing import Optional

from apscheduler.schedulers.blocking import BlockingScheduler
from apscheduler.triggers.interval import IntervalTrigger
from dotenv import load_dotenv

from src.notifier import Notifier
from src.sync import run_sync

load_dotenv()
logger = logging.getLogger("finance_tracker.scheduler")


class SyncScheduler:
    """Manages scheduled background synchronization cycles."""

    def __init__(
        self,
        interval_minutes: int = 15,
        enable_notifications: bool = True,
    ) -> None:
        """Initialize scheduler parameters.

        Args:
            interval_minutes: Minutes between sync runs (default 15).
            enable_notifications: Whether to fire desktop/Telegram alerts.
        """
        self.interval_minutes = interval_minutes
        self.enable_notifications = enable_notifications
        self.notifier = Notifier() if enable_notifications else None
        self.scheduler = BlockingScheduler()

    def sync_job(self) -> None:
        """Execute a single sync pass and dispatch notifications for new records."""
        now_str = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC")
        logger.info("Executing scheduled sync cycle at %s...", now_str)

        try:
            # Run fetch & parse pipeline
            extracted_records = run_sync(
                max_emails=50,
                dry_run=False,
                enable_llm_fallback=True,
            )

            if extracted_records:
                total_outflow = sum(
                    r.amount for r in extracted_records if r.type in ("debit", "bill")
                )
                logger.info(
                    "Scheduled sync detected %d new transaction(s) totaling Rs. %.2f.",
                    len(extracted_records),
                    total_outflow,
                )

                if self.notifier:
                    # Individual transaction alerts
                    for rec in extracted_records[:3]:  # Notify first 3 transactions directly
                        self.notifier.notify_transaction(rec)

                    # Summary alert if more than 3
                    if len(extracted_records) > 3:
                        self.notifier.notify_sync_summary(len(extracted_records), total_outflow)
            else:
                logger.info("Scheduled sync complete: No new financial transactions found.")

        except Exception as e:
            logger.error("Error occurred during scheduled sync: %s", e, exc_info=True)

    def start(self) -> None:
        """Start the blocking scheduler daemon."""
        logger.info(
            "Starting Background Finance Scheduler (interval = every %d minutes)...",
            self.interval_minutes,
        )

        # Trigger immediately on startup, then every N minutes
        self.sync_job()

        trigger = IntervalTrigger(minutes=self.interval_minutes)
        self.scheduler.add_job(
            self.sync_job,
            trigger=trigger,
            id="gmail_sync_job",
            name="Gmail Financial Sync",
            replace_existing=True,
        )

        try:
            self.scheduler.start()
        except (KeyboardInterrupt, SystemExit):
            logger.info("Scheduler received termination signal. Shutting down gracefully.")
            self.scheduler.shutdown(wait=False)


def setup_scheduler_logging(verbose: bool = False) -> None:
    """Configure terminal logging."""
    level = logging.DEBUG if verbose else logging.INFO
    formatter = logging.Formatter(
        fmt="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
        datefmt="%Y-%m-%d %H:%M:%S",
    )
    handler = logging.StreamHandler(sys.stdout)
    handler.setFormatter(formatter)

    root = logging.getLogger()
    root.setLevel(level)
    root.handlers = [handler]


def main() -> None:
    """CLI entrypoint for the background scheduler."""
    parser = argparse.ArgumentParser(
        description="Personal Finance Tracker - Background Automation Scheduler",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument(
        "--interval",
        type=int,
        default=int(os.getenv("SYNC_INTERVAL_MINUTES", "15")),
        help="Sync interval in minutes",
    )
    parser.add_argument(
        "--run-once",
        action="store_true",
        help="Run a single sync cycle immediately and exit (useful for Windows Task Scheduler or cron)",
    )
    parser.add_argument(
        "--test-notification",
        action="store_true",
        help="Send a test desktop notification immediately to verify alerts",
    )
    parser.add_argument(
        "--no-notifications",
        action="store_true",
        help="Disable desktop and Telegram notifications",
    )
    parser.add_argument(
        "--verbose",
        action="store_true",
        help="Enable detailed debug logs",
    )

    args = parser.parse_args()
    setup_scheduler_logging(verbose=args.verbose)

    notifier = Notifier()

    if args.test_notification:
        print("Sending test desktop notification...")
        notifier.send_desktop_notification(
            title="Finance Tracker Alert Test",
            message="Desktop notifications are working perfectly! You will receive alerts for new debits and bills.",
        )
        print("Test notification sent.")
        return

    scheduler = SyncScheduler(
        interval_minutes=args.interval,
        enable_notifications=not args.no_notifications,
    )

    if args.run_once:
        scheduler.sync_job()
        print("Single sync pass finished.")
        return

    # Start continuous scheduler
    scheduler.start()


if __name__ == "__main__":
    main()
