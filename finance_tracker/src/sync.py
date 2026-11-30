"""Sync script connecting Gmail fetching, parsing pipeline, and SQLite storage.

Fetches financial emails from Gmail, passes them through the modular parser registry
and LLM fallback, applies keyword categorization and deduplication, and stores
the extracted financial transaction records into local SQLite tables.

PRIVACY:
Never stores raw email bodies. Keeps only sender, email ID, and structured transaction data.
"""

from __future__ import annotations

import argparse
import logging
import sys
from typing import Optional

from src.db import (
    get_engine,
    get_session_factory,
    init_db,
    is_email_processed,
    record_processed_email,
    save_bill_from_record,
    save_investment_from_record,
    save_transaction,
)
from src.gmail_client import GmailClient, setup_cli_logging
from src.models import TransactionRecord
from src.pipeline import ParsingPipeline

logger = logging.getLogger("finance_tracker.sync")


def run_sync(
    max_emails: Optional[int] = 20,
    dry_run: bool = False,
    enable_llm_fallback: bool = True,
    ollama_model: Optional[str] = None,
    reset_state: bool = False,
    user_id: str = "default_user",
    interactive: bool = True,
) -> list[TransactionRecord]:
    """Execute the fetch, parse, and database storage pipeline.

    Args:
        max_emails: Max emails to fetch from Gmail.
        dry_run: If True, does not update Gmail sync state or commit DB changes.
        enable_llm_fallback: Whether to use the LLM fallback (Groq or Ollama) for unmatched emails.
        ollama_model: Specific Ollama model name.
        reset_state: If True, resets sync state to force fresh backfill.
        user_id: Account the extracted records are attached to.
        interactive: False when called from the web API, so an expired Gmail token raises
            GmailConnectionError instead of opening a sign-in window on the server.

    Returns:
        List of parsed TransactionRecords.
    """
    logger.info("Starting Finance Tracker Sync...")

    # Initialize Database
    engine = get_engine()
    init_db(engine)
    SessionLocal = get_session_factory(engine)

    # 1. Fetch emails using GmailClient
    client = GmailClient(interactive=interactive)
    if reset_state:
        client.reset_sync_state()

    emails = client.fetch_emails(max_results=max_emails, dry_run=dry_run)

    if not emails:
        logger.info("No new financial emails found to process.")
        return []

    logger.info("Processing %d fetched emails...", len(emails))

    # 2. Run through parsing pipeline
    pipeline = ParsingPipeline(
        enable_llm_fallback=enable_llm_fallback,
        ollama_model=ollama_model,
    )

    extracted_records: list[TransactionRecord] = []
    saved_to_db_count = 0

    with SessionLocal() as session:
        for email in emails:
            # Check database for previous processing
            if is_email_processed(session, email.id):
                logger.debug("Email id=%s already logged in processed_emails table. Skipping.", email.id)
                continue

            # Parse email
            record = pipeline.parse_message(email)

            if record:
                extracted_records.append(record)
                if not dry_run:
                    # Save to transactions table
                    txn = save_transaction(session, record, user_id=user_id)
                    if txn:
                        saved_to_db_count += 1

                    # Save to bills table if bill
                    if record.type == "bill":
                        save_bill_from_record(session, record, user_id=user_id)

                    # Save to investments table if investment
                    if record.type == "investment":
                        save_investment_from_record(session, record, user_id=user_id)

                    # Record in processed_emails audit table
                    record_processed_email(
                        session=session,
                        email_id=email.id,
                        thread_id=email.thread_id,
                        internal_date_ms=email.internal_date_ms,
                        received_date=email.date_iso,
                        sender_email=email.sender_email,
                        subject=email.subject,
                        status="parsed",
                        parser_used=record.confidence,
                    )
            else:
                if not dry_run:
                    # Log as non-financial/unmatched
                    record_processed_email(
                        session=session,
                        email_id=email.id,
                        thread_id=email.thread_id,
                        internal_date_ms=email.internal_date_ms,
                        received_date=email.date_iso,
                        sender_email=email.sender_email,
                        subject=email.subject,
                        status="skipped_non_financial",
                        parser_used=None,
                    )

        if not dry_run:
            session.commit()
            logger.info("Committed %d new transactions to SQLite database.", saved_to_db_count)
            if saved_to_db_count > 0:
                total_outflow = sum(r.amount for r in extracted_records if r.type == "debit")
                try:
                    from src.notifier import Notifier
                    Notifier().notify_sync_summary(saved_to_db_count, total_outflow)
                except Exception as e:
                    logger.warning("Could not dispatch sync summary alert: %s", e)
        else:
            logger.info("[Dry Run] Database writes skipped.")

    return extracted_records


def print_records_table(records: list[TransactionRecord]) -> None:
    """Format and print extracted records in a clean tabular view."""
    if not records:
        print("\n[No financial transaction records extracted from emails]\n")
        return

    print("\n" + "=" * 115)
    print(f"{'DATE':<12} | {'TYPE':<7} | {'AMOUNT (INR)':<14} | {'CATEGORY':<14} | {'CONF':<6} | {'ACCOUNT':<7} | {'MERCHANT'}")
    print("-" * 115)

    total_debit = 0.0
    total_credit = 0.0

    if hasattr(sys.stdout, "reconfigure"):
        try:
            sys.stdout.reconfigure(encoding="utf-8", errors="replace")
        except Exception:
            pass

    for r in records:
        acc = r.account_last4 or "----"
        print(
            f"{r.date:<12} | {r.type.upper():<7} | Rs.{r.amount:>10.2f}  | {r.category:<14} | {r.confidence:<6} | {acc:<7} | {r.merchant[:35]}"
        )
        if r.type in ("debit", "bill"):
            total_debit += r.amount
        elif r.type == "credit":
            total_credit += r.amount

    print("=" * 115)
    print(f"Total Transactions Extracted: {len(records)} | Total Outflows: Rs.{total_debit:,.2f} | Total Inflows: Rs.{total_credit:,.2f}\n")


def main() -> None:
    """CLI entrypoint for sync script."""
    parser = argparse.ArgumentParser(
        description="Personal Finance Tracker - Sync & Parse Pipeline",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument(
        "--max-emails",
        type=int,
        default=20,
        help="Max candidate emails to retrieve",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Fetch and parse without advancing sync state watermark or writing to DB",
    )
    parser.add_argument(
        "--no-llm",
        action="store_true",
        help="Disable the LLM fallback",
    )
    parser.add_argument(
        "--ollama-model",
        type=str,
        default="llama3.1",
        help="Local Ollama model name for fallback parsing",
    )
    parser.add_argument(
        "--reset-state",
        action="store_true",
        help="Reset sync watermark to force a fresh backfill",
    )
    parser.add_argument(
        "--verbose",
        action="store_true",
        help="Enable debug logging",
    )

    args = parser.parse_args()
    setup_cli_logging(verbose=args.verbose)

    try:
        records = run_sync(
            max_emails=args.max_emails,
            dry_run=args.dry_run,
            enable_llm_fallback=not args.no_llm,
            ollama_model=args.ollama_model,
            reset_state=args.reset_state,
        )
        print_records_table(records)
    except FileNotFoundError as e:
        logger.error("\n[CONFIGURATION ERROR] %s\n", e)
        sys.exit(1)
    except Exception as e:
        logger.exception("An error occurred during sync: %s", e)
        sys.exit(1)


if __name__ == "__main__":
    main()
