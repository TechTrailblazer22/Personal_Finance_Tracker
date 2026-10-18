"""Financial insights and anomaly detection engine.

Calculates:
1. Monthly spend by category & 3-month rolling average comparison (flags > +30% anomalies).
2. Recurring charge / subscription detection with price hike alerts.
3. Upcoming bills due in the next 7 days.
4. Investment summary (SIP count, amounts, failed/missed SIPs, FD maturities).
5. Plain-language weekly financial summary via template or local Ollama LLM.
"""

from __future__ import annotations

from collections import defaultdict
from dataclasses import asdict, dataclass
from datetime import date, datetime, timedelta, timezone
import json
import logging
from typing import Any, Optional

from sqlalchemy import func, select
from sqlalchemy.orm import Session

from src.cashflow import flow_kind
from src.db import Bill, Investment, Subscription, Transaction, get_engine, get_session_factory
from src.llm_fallback import OllamaFallbackParser

logger = logging.getLogger("finance_tracker.insights")


@dataclass
class CategorySpend:
    """Monthly spend metrics for a specific category."""
    category: str
    current_spend: float
    avg_3m_spend: float
    pct_change: float
    is_anomaly: bool
    status_flag: str


@dataclass
class SubscriptionInsight:
    """Detected recurring charge or subscription."""
    merchant: str
    latest_amount: float
    previous_amount: Optional[float]
    frequency: str
    interval_days: int
    last_charged_date: str
    next_expected_date: str
    price_hike_detected: bool
    price_change: float
    is_active: bool = True


@dataclass
class BillInsight:
    """Upcoming or overdue bill reminder."""
    biller_name: str
    amount_due: float
    minimum_due: Optional[float]
    due_date: str
    days_until_due: int
    is_overdue: bool
    account_last4: Optional[str]


@dataclass
class InvestmentSummary:
    """Summary of investment activities and portfolio movements."""
    total_invested: float
    sip_count: int
    sip_total_amount: float
    active_institutions: list[str]
    failed_sips: int
    upcoming_fd_maturities: int
    recent_activities: list[dict[str, Any]]


class InsightsEngine:
    """Computes financial analytics, anomaly detection, and periodic summaries."""

    def __init__(
        self,
        session: Optional[Session] = None,
        user_ids: Optional[list[str]] = None,
    ) -> None:
        """Initialize Insights Engine with database session.

        Args:
            session: Optional SQLAlchemy Session. If None, session is created on-demand.
            user_ids: Optional user identifiers to scope every query to. None means all users
                (used by the CLI and the legacy Streamlit dashboard).
        """
        self._external_session = session
        self.user_ids = list(user_ids) if user_ids is not None else None
        self.engine = get_engine()
        self.SessionLocal = get_session_factory(self.engine)

    def _scope(self, stmt: Any, model: Any) -> Any:
        """Restrict a select statement to the configured users, if any."""
        if self.user_ids is None:
            return stmt
        return stmt.where(model.user_id.in_(self.user_ids))

    def _get_session(self) -> Session:
        """Return active or new session."""
        if self._external_session:
            return self._external_session
        return self.SessionLocal()

    # --------------------------------------------------------------------------
    # 1. Monthly Category Spend & Anomaly Detection (> +30% vs 3-Month Average)
    # --------------------------------------------------------------------------

    def get_monthly_spend_by_category(
        self,
        target_month: Optional[str] = None,
        anomaly_threshold_pct: float = 30.0,
    ) -> list[CategorySpend]:
        """Compute monthly spend by category and compare against prior 3-month average.

        Args:
            target_month: Target month formatted as 'YYYY-MM'. Defaults to current month.
            anomaly_threshold_pct: Percentage increase threshold to trigger anomaly flag (default +30%).

        Returns:
            List of CategorySpend objects with anomaly flags.
        """
        if not target_month:
            target_month = datetime.now(timezone.utc).strftime("%Y-%m")

        target_year, target_m = map(int, target_month.split("-"))

        # Determine the 3 preceding months: M-1, M-2, M-3
        prior_months: list[str] = []
        for i in range(1, 4):
            dt = (datetime(target_year, target_m, 1) - timedelta(days=i * 28)).replace(day=1)
            prior_months.append(dt.strftime("%Y-%m"))

        session = self._get_session()
        try:
            # Query all outflow transactions (debits and bills)
            stmt = select(
                Transaction.date,
                Transaction.category,
                Transaction.amount,
            ).where(Transaction.type.in_(["debit", "bill"]))
            stmt = self._scope(stmt, Transaction)

            rows = session.execute(stmt).all()

            # Aggregate spend by month and category
            # Structure: {month: {category: total_amount}}
            monthly_category_spend: dict[str, dict[str, float]] = defaultdict(lambda: defaultdict(float))

            for txn_date, cat, amt in rows:
                if not txn_date or len(txn_date) < 7:
                    continue
                month_key = txn_date[:7]
                monthly_category_spend[month_key][cat] += float(amt)

            current_categories = monthly_category_spend.get(target_month, {})
            all_known_categories = set(current_categories.keys())
            for pm in prior_months:
                all_known_categories.update(monthly_category_spend.get(pm, {}).keys())

            results: list[CategorySpend] = []

            for cat in sorted(all_known_categories):
                current_amt = current_categories.get(cat, 0.0)

                # Calculate average across the 3 prior months
                prior_amounts = [
                    monthly_category_spend.get(pm, {}).get(cat, 0.0)
                    for pm in prior_months
                ]
                active_prior = [a for a in prior_amounts if a > 0]
                avg_3m = (sum(prior_amounts) / 3.0) if any(prior_amounts) else 0.0

                pct_change = 0.0
                is_anomaly = False
                status_flag = "Normal"

                if avg_3m > 0:
                    pct_change = ((current_amt - avg_3m) / avg_3m) * 100.0
                    if pct_change >= anomaly_threshold_pct and current_amt > 200.0:
                        is_anomaly = True
                        status_flag = f"ALERT: +{pct_change:.1f}% vs 3-month avg"
                    elif pct_change <= -25.0:
                        status_flag = f"-{abs(pct_change):.1f}% reduction"
                elif current_amt > 500.0:
                    # New category spending not present in prior 3 months
                    status_flag = "New spend category"

                results.append(
                    CategorySpend(
                        category=cat,
                        current_spend=round(current_amt, 2),
                        avg_3m_spend=round(avg_3m, 2),
                        pct_change=round(pct_change, 1),
                        is_anomaly=is_anomaly,
                        status_flag=status_flag,
                    )
                )

            # Sort highest spending first
            results.sort(key=lambda x: x.current_spend, reverse=True)
            return results

        finally:
            if not self._external_session:
                session.close()

    # --------------------------------------------------------------------------
    # 2. Recurring Charge & Subscription Detection + Price Hike Tracking
    # --------------------------------------------------------------------------

    # A subscription charges about the same amount at a steady rhythm. These bounds keep ordinary repeat
    # spending (food delivery, fuel, groceries) from being mistaken for one.
    _MONTHLY_AVG = (25, 38)  # average days between charges
    _MONTHLY_EACH = (20, 45)  # no single gap outside this (rules out several orders in one month)
    _YEARLY_AVG = (350, 380)
    _MAX_PRICE_RATIO = 1.5  # dearest / cheapest charge; allows a price rise, not variable bills
    # Two charges a month apart are enough evidence only for things that are usually recurring; for
    # anything else (a restaurant visited twice) it takes three
    _RECURRING_CATEGORIES = {"Subscriptions", "Entertainment", "Bills", "Rent"}

    def detect_subscriptions(
        self,
        min_occurrences: int = 2,
        reference_date: Optional[date] = None,
    ) -> list[SubscriptionInsight]:
        """Identify recurring subscriptions from transactions and detect price increases.

        A merchant counts when its debits repeat at a steady monthly (or yearly) rhythm for roughly the
        same amount. Detected subscriptions are saved to the subscriptions table (one row per user and
        merchant); a saved one that no longer qualifies, or has stopped charging, is marked inactive.

        Returns:
            List of SubscriptionInsight objects.
        """
        today = reference_date or datetime.now(timezone.utc).date()
        session = self._get_session()
        try:
            # Only real charges: statements ("bill"), investments, transfers and card payments are not subscriptions
            stmt = select(Transaction).where(Transaction.type == "debit").order_by(Transaction.merchant, Transaction.date.asc())
            stmt = self._scope(stmt, Transaction)

            txns = list(session.scalars(stmt).all())

            # Grouped per owner so one user's charges never become another user's subscription
            by_merchant: dict[tuple[str, str], list[Transaction]] = defaultdict(list)
            for t in txns:
                if flow_kind(t.merchant, t.category) is not None:
                    continue
                norm_m = t.merchant.strip().title()
                by_merchant[(t.user_id or "default_user", norm_m)].append(t)

            insights: list[SubscriptionInsight] = []
            seen: set[tuple[str, str]] = set()

            for (owner_id, merchant_name), m_txns in by_merchant.items():
                categories = [t.category for t in m_txns if t.category]
                usual = bool(categories) and categories[-1] in self._RECURRING_CATEGORIES
                if len(m_txns) < (min_occurrences if usual else max(min_occurrences, 3)):
                    continue

                parsed_records = []
                for t in m_txns:
                    try:
                        d = datetime.strptime(t.date[:10], "%Y-%m-%d").date()
                        parsed_records.append((d, float(t.amount)))
                    except Exception:
                        continue
                parsed_records.sort(key=lambda x: x[0])
                if len(parsed_records) < 2:
                    continue

                intervals = [
                    (parsed_records[i][0] - parsed_records[i - 1][0]).days
                    for i in range(1, len(parsed_records))
                ]
                avg_interval = sum(intervals) / len(intervals)
                amounts = [a for _, a in parsed_records]
                if min(amounts) <= 0 or max(amounts) / min(amounts) > self._MAX_PRICE_RATIO:
                    continue  # amounts vary too much to be one plan

                monthly = (
                    self._MONTHLY_AVG[0] <= avg_interval <= self._MONTHLY_AVG[1]
                    and all(self._MONTHLY_EACH[0] <= gap <= self._MONTHLY_EACH[1] for gap in intervals)
                )
                yearly = self._YEARLY_AVG[0] <= avg_interval <= self._YEARLY_AVG[1]
                if not (monthly or yearly):
                    continue

                frequency = "monthly" if monthly else "yearly"
                latest_date, latest_amount = parsed_records[-1]
                prev_amount = parsed_records[-2][1]
                price_change = round(latest_amount - prev_amount, 2)
                next_date = latest_date + timedelta(days=int(avg_interval or 30))
                # Still running unless it has missed two cycles
                active = (today - latest_date).days <= avg_interval * 2

                sub_insight = SubscriptionInsight(
                    merchant=merchant_name,
                    latest_amount=latest_amount,
                    previous_amount=prev_amount,
                    frequency=frequency,
                    interval_days=int(avg_interval),
                    last_charged_date=latest_date.isoformat(),
                    next_expected_date=next_date.isoformat(),
                    price_hike_detected=price_change > 0.05,  # up by more than 5 paise
                    price_change=price_change,
                    is_active=active,
                )
                insights.append(sub_insight)
                seen.add((owner_id, merchant_name))
                self._sync_subscription_to_db(session, sub_insight, owner_id)

            # Saved subscriptions that no longer qualify (older, looser detection; a cancelled plan)
            saved = self._scope(select(Subscription).where(Subscription.is_active.is_(True)), Subscription)
            for row in session.scalars(saved).all():
                if (row.user_id, row.merchant) not in seen:
                    row.is_active = False

            if not self._external_session:
                session.commit()
            else:
                session.flush()

            return insights

        finally:
            if not self._external_session:
                session.close()

    def _sync_subscription_to_db(
        self,
        session: Session,
        sub: SubscriptionInsight,
        owner_id: str = "default_user",
    ) -> None:
        """Upsert detected subscription into subscriptions table for one owner."""
        stmt = select(Subscription).where(
            Subscription.merchant == sub.merchant,
            Subscription.user_id == owner_id,
        )
        existing = session.scalar(stmt)
        if existing:
            existing.amount = sub.latest_amount
            existing.previous_amount = sub.previous_amount
            existing.price_hike_detected = sub.price_hike_detected
            existing.last_charge_date = sub.last_charged_date
            existing.next_expected_date = sub.next_expected_date
            existing.frequency = sub.frequency
            existing.is_active = sub.is_active
        else:
            new_sub = Subscription(
                user_id=owner_id,
                merchant=sub.merchant,
                amount=sub.latest_amount,
                previous_amount=sub.previous_amount,
                price_hike_detected=sub.price_hike_detected,
                frequency=sub.frequency,
                last_charge_date=sub.last_charged_date,
                next_expected_date=sub.next_expected_date,
                category="Subscriptions",
                is_active=sub.is_active,
            )
            session.add(new_sub)

    # --------------------------------------------------------------------------
    # 3. Upcoming Bills in the Next 7 Days
    # --------------------------------------------------------------------------

    def get_upcoming_bills(
        self,
        days_ahead: int = 7,
        reference_date: Optional[date] = None,
    ) -> list[BillInsight]:
        """Fetch bills due in the upcoming N days or currently overdue.

        Args:
            days_ahead: Number of days forward to search (default 7).
            reference_date: Reference current date (defaults to today).

        Returns:
            List of BillInsight objects sorted by earliest due date.
        """
        ref_dt = reference_date or datetime.now(timezone.utc).date()
        cutoff_dt = ref_dt + timedelta(days=days_ahead)

        session = self._get_session()
        try:
            stmt = self._scope(
                select(Bill).where(Bill.status == "pending").order_by(Bill.due_date.asc()),
                Bill,
            )
            bills = list(session.scalars(stmt).all())

            upcoming_list: list[BillInsight] = []

            for b in bills:
                try:
                    due_d = datetime.strptime(b.due_date[:10], "%Y-%m-%d").date()
                except Exception:
                    continue

                days_until = (due_d - ref_dt).days
                is_overdue = days_until < 0

                # Include if overdue or due within next `days_ahead` days
                if is_overdue or (0 <= days_until <= days_ahead):
                    upcoming_list.append(
                        BillInsight(
                            biller_name=b.biller_name,
                            amount_due=b.amount_due,
                            minimum_due=b.minimum_due,
                            due_date=due_d.isoformat(),
                            days_until_due=days_until,
                            is_overdue=is_overdue,
                            account_last4=b.account_last4,
                        )
                    )

            upcoming_list.sort(key=lambda x: x.days_until_due)
            return upcoming_list

        finally:
            if not self._external_session:
                session.close()

    # --------------------------------------------------------------------------
    # 4. Investment Summary
    # --------------------------------------------------------------------------

    def get_investment_summary(self) -> InvestmentSummary:
        """Calculate investment summary: SIP counts, totals, institutions, and FD status.

        Returns:
            InvestmentSummary object.
        """
        session = self._get_session()
        try:
            # Query investments table
            inv_stmt = self._scope(select(Investment).order_by(Investment.date.desc()), Investment)
            inv_rows = list(session.scalars(inv_stmt).all())

            # Also query transactions table for investment-type records
            txn_stmt = self._scope(
                select(Transaction).where(Transaction.type == "investment"), Transaction
            )
            inv_txns = list(session.scalars(txn_stmt).all())

            total_invested = sum(r.amount for r in inv_txns if r.amount)

            sip_count = 0
            sip_total = 0.0
            failed_sips = 0
            upcoming_fds = 0
            institutions: set[str] = set()
            recent_activities: list[dict[str, Any]] = []

            for inv in inv_rows:
                institutions.add(inv.institution)
                amt = inv.amount or 0.0

                if inv.investment_type.upper() == "SIP":
                    sip_count += 1
                    sip_total += amt

                if inv.status.lower() in ("failed", "missed"):
                    failed_sips += 1

                if inv.investment_type.upper() == "FD" and inv.status.lower() == "upcoming_maturity":
                    upcoming_fds += 1

                recent_activities.append({
                    "date": inv.date,
                    "institution": inv.institution,
                    "type": inv.investment_type,
                    "amount": amt,
                    "status": inv.status,
                })

            for t in inv_txns:
                institutions.add(t.merchant)
                if not inv_rows:
                    # Fallback if only transactions table populated
                    sip_count += 1
                    sip_total += t.amount
                    recent_activities.append({
                        "date": t.date,
                        "institution": t.merchant,
                        "type": "SIP",
                        "amount": t.amount,
                        "status": "success",
                    })

            return InvestmentSummary(
                total_invested=round(total_invested or sip_total, 2),
                sip_count=sip_count,
                sip_total_amount=round(sip_total, 2),
                active_institutions=sorted(institutions),
                failed_sips=failed_sips,
                upcoming_fd_maturities=upcoming_fds,
                recent_activities=recent_activities[:10],
            )

        finally:
            if not self._external_session:
                session.close()

    # --------------------------------------------------------------------------
    # 5. Plain-Language Weekly Summary
    # --------------------------------------------------------------------------

    def generate_weekly_summary(
        self,
        use_llm: bool = True,
        reference_date: Optional[date] = None,
    ) -> str:
        """Generate a concise plain-language summary of recent financial activity.

        Uses local Ollama LLM if available; otherwise falls back to dynamic templates.

        Args:
            use_llm: Whether to attempt local LLM synthesis.
            reference_date: End date for the 7-day window (defaults to today).

        Returns:
            A clean multi-sentence narrative summary of financial health.
        """
        ref_dt = reference_date or datetime.now(timezone.utc).date()
        week_ago_dt = ref_dt - timedelta(days=7)
        week_ago_str = week_ago_dt.isoformat()
        ref_str = ref_dt.isoformat()

        session = self._get_session()
        try:
            # Query transactions in the last 7 days
            stmt = select(Transaction).where(
                Transaction.date >= week_ago_str,
                Transaction.date <= ref_str,
            )
            stmt = self._scope(stmt, Transaction)
            weekly_txns = list(session.scalars(stmt).all())

            total_outflow = sum(t.amount for t in weekly_txns if t.type in ("debit", "bill"))
            total_inflow = sum(t.amount for t in weekly_txns if t.type == "credit")

            # Spend by category this week
            cat_totals: dict[str, float] = defaultdict(float)
            for t in weekly_txns:
                if t.type in ("debit", "bill"):
                    cat_totals[t.category] += t.amount

            top_cat = max(cat_totals.items(), key=lambda x: x[1]) if cat_totals else ("None", 0.0)

            # Upcoming bills in next 7 days
            upcoming_bills = self.get_upcoming_bills(days_ahead=7, reference_date=ref_dt)
            total_bills_due = sum(b.amount_due for b in upcoming_bills)

            # Subscriptions with price hikes
            subs = self.detect_subscriptions()
            hike_subs = [s for s in subs if s.price_hike_detected and s.is_active]

            # 1. Try Local Ollama LLM if requested
            if use_llm:
                llm = OllamaFallbackParser()
                if llm.is_available():
                    prompt = (
                        "You are an expert personal financial advisor in India. "
                        "Summarize the user's weekly financial activity in 3-4 concise, helpful sentences. "
                        "Use INR (Rs.) format. Mention total outflow, highest spending category, and any upcoming bills.\n\n"
                        f"Weekly Metrics:\n"
                        f"- Total Expenses: Rs. {total_outflow:,.2f}\n"
                        f"- Total Income: Rs. {total_inflow:,.2f}\n"
                        f"- Transaction Count: {len(weekly_txns)}\n"
                        f"- Top Expense Category: {top_cat[0]} (Rs. {top_cat[1]:,.2f})\n"
                        f"- Upcoming Bills in next 7 days: {len(upcoming_bills)} bills totaling Rs. {total_bills_due:,.2f}\n"
                        f"- Price Hikes Detected: {len(hike_subs)}\n\n"
                        "Provide a natural, polished summary without preamble."
                    )
                    try:
                        import requests
                        resp = requests.post(
                            f"{llm.base_url}/api/generate",
                            json={"model": llm.model, "prompt": prompt, "stream": False},
                            timeout=25,
                        )
                        if resp.status_code == 200:
                            summary_text = resp.json().get("response", "").strip()
                            if summary_text:
                                return summary_text
                    except Exception as e:
                        logger.debug("Ollama weekly summary generation skipped: %s", e)

            # 2. Template-based Synthesis (Deterministic & Instant)
            parts: list[str] = []

            if weekly_txns:
                parts.append(
                    f"Over the past 7 days, you spent a total of Rs. {total_outflow:,.2f} across "
                    f"{len(weekly_txns)} transactions."
                )
                if top_cat[1] > 0:
                    parts.append(f"Your highest spending category was {top_cat[0]} at Rs. {top_cat[1]:,.2f}.")
            else:
                parts.append("No debit transactions were recorded in the past 7 days.")

            if upcoming_bills:
                parts.append(
                    f"You have {len(upcoming_bills)} upcoming bill(s) totaling Rs. {total_bills_due:,.2f} "
                    f"due within the next 7 days."
                )
            else:
                parts.append("You have no pending bills due in the upcoming week.")

            if hike_subs:
                hike_names = ", ".join(s.merchant for s in hike_subs)
                parts.append(f"Price increases were detected on {hike_names}.")

            return " ".join(parts)

        finally:
            if not self._external_session:
                session.close()

    def get_full_report(self) -> dict[str, Any]:
        """Aggregate all financial metrics into a single dictionary."""
        return {
            "generated_at": datetime.now(timezone.utc).isoformat(),
            "monthly_category_spend": [asdict(c) for c in self.get_monthly_spend_by_category()],
            "subscriptions": [asdict(s) for s in self.detect_subscriptions()],
            "upcoming_bills_7d": [asdict(b) for b in self.get_upcoming_bills(days_ahead=7)],
            "investments": asdict(self.get_investment_summary()),
            "weekly_summary": self.generate_weekly_summary(),
        }


def main() -> None:
    """CLI runner to print financial insights and anomaly reports."""
    import argparse
    import sys

    parser = argparse.ArgumentParser(
        description="Personal Finance Tracker - Insights Engine",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument(
        "--all",
        action="store_true",
        help="Display comprehensive financial insights report",
    )
    parser.add_argument(
        "--anomalies",
        action="store_true",
        help="Display monthly category spend and flagged anomalies (> +30%)",
    )
    parser.add_argument(
        "--subscriptions",
        action="store_true",
        help="Display detected recurring subscriptions and price hike alerts",
    )
    parser.add_argument(
        "--bills",
        action="store_true",
        help="Display upcoming bills due in the next 7 days",
    )
    parser.add_argument(
        "--investments",
        action="store_true",
        help="Display investment summary (SIPs, FDs, brokers)",
    )
    parser.add_argument(
        "--summary",
        action="store_true",
        help="Print plain-language weekly summary narrative",
    )

    args = parser.parse_args()
    engine = InsightsEngine()

    if hasattr(sys.stdout, "reconfigure"):
        try:
            sys.stdout.reconfigure(encoding="utf-8", errors="replace")
        except Exception:
            pass

    # Default to --all if no specific flag passed
    show_all = args.all or not any([args.anomalies, args.subscriptions, args.bills, args.investments, args.summary])

    print("\n" + "=" * 95)
    print("                      PERSONAL FINANCE INSIGHTS REPORT")
    print("=" * 95)

    if show_all or args.summary:
        print("\n--- WEEKLY SUMMARY NARRATIVE ---")
        summary_text = engine.generate_weekly_summary()
        print(f"\n{summary_text}\n")

    if show_all or args.anomalies:
        print("\n--- MONTHLY CATEGORY SPEND & ANOMALY DETECTION (> +30%) ---")
        spends = engine.get_monthly_spend_by_category()
        if spends:
            print(f"{'CATEGORY':<16} | {'CURRENT':<14} | {'3-MO AVG':<14} | {'CHANGE':<8} | {'STATUS'}")
            print("-" * 95)
            for s in spends:
                flag = f" [!] {s.status_flag}" if s.is_anomaly else f" {s.status_flag}"
                print(f"{s.category:<16} | Rs.{s.current_spend:>9.2f}  | Rs.{s.avg_3m_spend:>9.2f}  | {s.pct_change:>+6.1f}% |{flag}")
        else:
            print("No category spend records available for analysis.")

    if show_all or args.subscriptions:
        print("\n--- RECURRING SUBSCRIPTIONS & PRICE HIKE ALERTS ---")
        subs = engine.detect_subscriptions()
        if subs:
            print(f"{'MERCHANT':<20} | {'AMOUNT':<12} | {'FREQUENCY':<10} | {'INTERVAL':<10} | {'PRICE HIKE'}")
            print("-" * 95)
            for sub in subs:
                hike_info = f"YES (+Rs.{sub.price_change:.2f})" if sub.price_hike_detected else "No"
                print(f"{sub.merchant:<20} | Rs.{sub.latest_amount:>8.2f} | {sub.frequency:<10} | {sub.interval_days} days   | {hike_info}")
        else:
            print("No recurring subscriptions identified yet (requires >=2 recurring transactions).")

    if show_all or args.bills:
        print("\n--- UPCOMING BILLS (NEXT 7 DAYS & OVERDUE) ---")
        bills = engine.get_upcoming_bills(days_ahead=7)
        if bills:
            print(f"{'BILLER':<24} | {'AMOUNT DUE':<12} | {'DUE DATE':<12} | {'STATUS'}")
            print("-" * 95)
            for b in bills:
                status = "OVERDUE" if b.is_overdue else f"Due in {b.days_until_due} days"
                print(f"{b.biller_name:<24} | Rs.{b.amount_due:>8.2f} | {b.due_date:<12} | {status}")
        else:
            print("No pending bills due in the next 7 days.")

    if show_all or args.investments:
        print("\n--- INVESTMENT SUMMARY ---")
        inv = engine.get_investment_summary()
        print(f"Total Invested:         Rs.{inv.total_invested:,.2f}")
        print(f"SIP Count:              {inv.sip_count} (Total: Rs.{inv.sip_total_amount:,.2f})")
        print(f"Failed / Missed SIPs:   {inv.failed_sips}")
        print(f"Upcoming FD Maturities: {inv.upcoming_fd_maturities}")
        print(f"Active Institutions:    {', '.join(inv.active_institutions) if inv.active_institutions else 'None recorded'}")

    print("\n" + "=" * 95 + "\n")


if __name__ == "__main__":
    main()
