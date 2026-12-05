"""Home-dashboard numbers, computed once on the server so every client shows the same figures.

Definitions (also surfaced to users in the dashboard's "How these numbers are calculated" note):

* **Debit / credit / net** use real cash movement only: type ``debit`` and ``credit``, excluding
  own-account transfers and credit-card bill payments (see ``cashflow``). Net = credit - debit.
* **Investments** (SIPs, IPOs) are money moved into assets: reported separately and never part of
  debit, credit, net or savings.
* **Bill statements** (type ``bill``) are liabilities, not money leaving: not cash flow.
* **Year to date** = 1 January of the current year up to today; **month** = the current calendar
  month up to today; all in Indian time. Rows dated in the future are ignored.
* **Versus last month** compares the same elapsed days (1..today's day-of-month) of both months, so
  the 3rd of the month is not compared with a whole previous month.
"""

from __future__ import annotations

import calendar
from collections import defaultdict
from dataclasses import dataclass, field
from datetime import date, datetime, timedelta
import logging
from typing import Any, Optional

from sqlalchemy import select
from sqlalchemy.orm import Session

from src.cashflow import INVESTMENT_LABELS, flow_kind, investment_kind, user_counts_cards_at_payment, user_own_names
from src.dates import fast_day
from src.db import Bill, Subscription, Transaction, get_instance_id
from src.parsers.sms_rules import IST

logger = logging.getLogger("finance_tracker.dashboard")

TOP_CATEGORIES = 6
LARGEST_COUNT = 5
RECENT_COUNT = 6
TREND_MONTHS = 12


def today_ist() -> date:
    return datetime.now(IST).date()


def _month_key(d: date) -> str:
    return f"{d.year}-{d.month:02d}"


def _add_months(first_of_month: date, months: int) -> date:
    total = first_of_month.year * 12 + (first_of_month.month - 1) + months
    return date(total // 12, total % 12 + 1, 1)


def _parse_day(raw: Optional[str]) -> Optional[date]:
    return fast_day(raw)


def _month_name(d: date) -> str:
    return d.strftime("%B %Y")


def _pct_change(current: float, previous: float) -> Optional[float]:
    """Percent change, or None when there is nothing to compare against."""
    if previous <= 0:
        return None
    return round((current - previous) / previous * 100, 1)


def _savings_rate(credit: float, debit: float) -> Optional[float]:
    """Share of income kept, in percent. None when there was no income to measure against."""
    if credit <= 0:
        return None
    return round((credit - debit) / credit * 100, 1)


@dataclass
class _Flow:
    credit: float = 0.0
    debit: float = 0.0
    credit_count: int = 0
    debit_count: int = 0

    def add(self, txn_type: str, amount: float) -> None:
        if txn_type == "credit":
            self.credit += amount
            self.credit_count += 1
        else:
            self.debit += amount
            self.debit_count += 1

    def as_dict(self) -> dict[str, Any]:
        return {
            "credit": round(self.credit, 2),
            "debit": round(self.debit, 2),
            "net": round(self.credit - self.debit, 2),
            "savings_rate": _savings_rate(self.credit, self.debit),
            "credit_count": self.credit_count,
            "debit_count": self.debit_count,
        }


@dataclass
class _Invest:
    amounts: dict[str, float] = field(default_factory=lambda: defaultdict(float))
    counts: dict[str, int] = field(default_factory=lambda: defaultdict(int))

    def add(self, kind: str, amount: float) -> None:
        self.amounts[kind] += amount
        self.counts[kind] += 1

    def as_dict(self) -> dict[str, Any]:
        total = sum(self.amounts.values())
        return {
            "sip": round(self.amounts["sip"], 2),
            "ipo": round(self.amounts["ipo"], 2),
            "other": round(self.amounts["other"], 2),
            "total": round(total, 2),
            "sip_count": self.counts["sip"],
            "ipo_count": self.counts["ipo"],
            "other_count": self.counts["other"],
        }


def _row_item(r: Any) -> dict[str, Any]:
    return {
        "id": r.id,
        "date": (r.date or "")[:10],
        "merchant": r.merchant,
        "amount": round(float(r.amount), 2),
        "type": r.type,
        "category": r.category or "Other",
    }


def compute_dashboard(session: Session, user: dict[str, Any], user_ids: list[str], today: Optional[date] = None) -> dict[str, Any]:
    today = today or today_ist()
    month_start = today.replace(day=1)
    year_start = date(today.year, 1, 1)
    prev_month_start = _add_months(month_start, -1)
    window_start = _add_months(month_start, -(TREND_MONTHS - 1))  # first month of the trend

    # Names that identify the user themself, so paying yourself is not "spending"
    names = user_own_names(session, user)
    cards_at_payment = user_counts_cards_at_payment(session, user)

    rows = session.execute(
        select(
            Transaction.id, Transaction.date, Transaction.type, Transaction.amount,
            Transaction.merchant, Transaction.category, Transaction.is_card,
        )
        .where(Transaction.user_id.in_(user_ids), Transaction.date >= window_start.isoformat())
        .order_by(Transaction.date.desc(), Transaction.id.desc())
    ).all()

    ytd, month = _Flow(), _Flow()
    inv_ytd, inv_month = _Invest(), _Invest()
    prev_mtd = _Flow()
    trend: dict[str, _Flow] = {_month_key(_add_months(window_start, i)): _Flow() for i in range(TREND_MONTHS)}
    categories: dict[str, list[float]] = defaultdict(lambda: [0.0, 0])
    excluded = {"transfer": [0.0, 0], "card_payment": [0.0, 0], "card_purchase": [0.0, 0]}
    month_debits: list[Any] = []
    month_credits: list[Any] = []
    recent: list[Any] = []
    months_seen: set[str] = set()

    prev_last_day = calendar.monthrange(prev_month_start.year, prev_month_start.month)[1]
    compare_day = min(today.day, prev_last_day)

    kinds: dict[tuple[Optional[str], Optional[str], bool], Optional[str]] = {}  # one answer per merchant + category + card

    def kind_of(merchant: Optional[str], category: Optional[str], is_card: bool) -> Optional[str]:
        key = (merchant, category, bool(is_card))
        if key not in kinds:
            kinds[key] = flow_kind(merchant, category, names, is_card=bool(is_card), cards_at_payment=cards_at_payment)
        return kinds[key]

    for r in rows:
        day = _parse_day(r.date)
        if day is None or day > today:
            continue  # unreadable or future-dated: never let it distort a total
        months_seen.add(_month_key(day))
        amount = float(r.amount)

        if r.type == "investment":
            kind = investment_kind(r.merchant)
            if day >= year_start:
                inv_ytd.add(kind, amount)
            if day >= month_start:
                inv_month.add(kind, amount)
            if len(recent) < RECENT_COUNT:
                recent.append(r)
            continue

        if r.type not in ("debit", "credit"):
            continue  # bill statements are not money moving

        kind = kind_of(r.merchant, r.category, r.is_card)
        if kind:
            if day >= year_start:
                excluded[kind][0] += amount
                excluded[kind][1] += 1
            if len(recent) < RECENT_COUNT:
                recent.append(r)
            continue

        trend[_month_key(day)].add(r.type, amount)
        if day >= year_start:
            ytd.add(r.type, amount)
        if day >= month_start:
            month.add(r.type, amount)
            if r.type == "debit":
                c = categories[r.category or "Other"]
                c[0] += amount
                c[1] += 1
                month_debits.append(r)
            else:
                month_credits.append(r)
        elif prev_month_start <= day < month_start and day.day <= compare_day:
            prev_mtd.add(r.type, amount)

        if len(recent) < RECENT_COUNT:
            recent.append(r)

    # ---- spending by category (this month) ------------------------------------------------------------
    month_debit_total = month.debit
    ranked = sorted(categories.items(), key=lambda kv: kv[1][0], reverse=True)
    top = [
        {
            "category": name,
            "amount": round(v[0], 2),
            "count": v[1],
            "percentage": round(v[0] / month_debit_total * 100, 1) if month_debit_total else 0.0,
        }
        for name, v in ranked[:TOP_CATEGORIES]
    ]
    rest = ranked[TOP_CATEGORIES:]
    if rest:
        rest_amount = sum(v[0] for _, v in rest)
        top.append({
            "category": "Other categories",
            "amount": round(rest_amount, 2),
            "count": sum(v[1] for _, v in rest),
            "percentage": round(rest_amount / month_debit_total * 100, 1) if month_debit_total else 0.0,
        })

    # ---- commitments, recurring, alerts -----------------------------------------------------------------
    bills_out: list[dict[str, Any]] = []
    for b in session.scalars(select(Bill).where(Bill.user_id.in_(user_ids), Bill.status == "pending")).all():
        due = _parse_day(b.due_date)
        if due is None:
            continue
        days = (due - today).days
        if days > 30:
            continue
        bills_out.append({
            "id": b.id, "name": b.biller_name, "amount": round(float(b.amount_due), 2), "due_date": due.isoformat(),
            "days_left": days, "state": "overdue" if days < 0 else ("soon" if days <= 7 else "later"),
        })
    bills_out.sort(key=lambda x: x["days_left"])

    # Subscriptions are derived from the transactions; make sure they are current before reading them
    from src.insights import refresh_subscriptions_if_needed

    refresh_subscriptions_if_needed(session, user_ids, today)

    subs = session.scalars(select(Subscription).where(Subscription.user_id.in_(user_ids), Subscription.is_active.is_(True))).all()

    def monthly_equivalent(s: Subscription) -> float:
        return float(s.amount) / 12 if (s.frequency or "").lower() == "yearly" else float(s.amount)

    recurring_items = sorted(
        (
            {"name": s.merchant, "amount": round(float(s.amount), 2), "frequency": s.frequency, "monthly": round(monthly_equivalent(s), 2),
             "next_date": s.next_expected_date if s.next_expected_date and s.next_expected_date != "----" else None,
             "price_hike": bool(s.price_hike_detected)}
            for s in subs
        ),
        key=lambda x: x["monthly"], reverse=True,
    )
    upcoming_subs = []
    for s in recurring_items:
        nd = _parse_day(s["next_date"])
        if nd and 0 <= (nd - today).days <= 14:
            upcoming_subs.append({**s, "days_left": (nd - today).days})

    alerts: list[dict[str, str]] = []
    for b in bills_out:
        if b["state"] == "overdue":
            alerts.append({"kind": "bill_overdue", "severity": "high", "title": f"{b['name']} is overdue",
                           "detail": f"₹{b['amount']:,.2f} was due {-b['days_left']} day{'s' if b['days_left'] != -1 else ''} ago."})
        elif b["state"] == "soon":
            alerts.append({"kind": "bill_due", "severity": "medium", "title": f"{b['name']} due soon",
                           "detail": f"₹{b['amount']:,.2f} due in {b['days_left']} day{'s' if b['days_left'] != 1 else ''}."})
    for s in recurring_items:
        if s["price_hike"]:
            alerts.append({"kind": "price_hike", "severity": "medium", "title": f"{s['name']} got more expensive",
                           "detail": f"Now ₹{s['amount']:,.2f} per {'year' if (s['frequency'] or '').lower() == 'yearly' else 'cycle'}."})
    try:
        from src.insights import InsightsEngine

        for a in InsightsEngine(session, user_ids=user_ids, exclude_cards=cards_at_payment).get_monthly_spend_by_category(_month_key(today)):
            if a.is_anomaly and len(alerts) < 8:
                alerts.append({"kind": "spend_spike", "severity": "medium", "title": f"{a.category} spending is up {a.pct_change:.0f}%",
                               "detail": f"₹{a.current_spend:,.2f} so far versus a ₹{a.avg_3m_spend:,.2f} 3-month average."})
    except Exception as exc:  # an insight failing must never take the dashboard down, but it should be visible
        logger.warning("Spending alerts skipped: %s", type(exc).__name__)
    order = {"high": 0, "medium": 1}
    alerts.sort(key=lambda a: order.get(a["severity"], 2))

    # ---- assemble ---------------------------------------------------------------------------------------------
    allocation_total = inv_ytd.as_dict()["total"]
    allocation = [
        {"kind": k, "label": INVESTMENT_LABELS[k], "amount": round(inv_ytd.amounts[k], 2),
         "percentage": round(inv_ytd.amounts[k] / allocation_total * 100, 1) if allocation_total else 0.0}
        for k in ("sip", "ipo", "other") if inv_ytd.amounts[k] > 0
    ]
    excluded_total = sum(v[0] for v in excluded.values())

    return {
        "instance_id": get_instance_id(session),
        "as_of": today.isoformat(),
        "currency": "INR",
        "ytd": {**ytd.as_dict(), "label": f"Jan – {today.strftime('%b %Y')}" if today.month > 1 else f"January {today.year}"},
        "month": {
            **month.as_dict(),
            "key": _month_key(today),
            "label": _month_name(today),
            "vs_last_month": {
                "basis": f"first {today.day} day{'s' if today.day != 1 else ''} of {prev_month_start.strftime('%B')}",
                "debit_pct": _pct_change(month.debit, prev_mtd.debit),
                "credit_pct": _pct_change(month.credit, prev_mtd.credit),
                "net_change": round((month.credit - month.debit) - (prev_mtd.credit - prev_mtd.debit), 2),
                "previous_has_data": (prev_mtd.credit_count + prev_mtd.debit_count) > 0,
            },
        },
        "investments": {
            "ytd": inv_ytd.as_dict(),
            "month": inv_month.as_dict(),
            "allocation": allocation,
        },
        "trend": [
            {"month_key": k, "label": datetime.strptime(k, "%Y-%m").strftime("%b %y"), **f.as_dict(),
             "has_data": (f.credit_count + f.debit_count) > 0}
            for k, f in trend.items()
        ],
        "categories": top,
        "largest": {
            "debits": [_row_item(r) for r in sorted(month_debits, key=lambda r: float(r.amount), reverse=True)[:LARGEST_COUNT]],
            "credits": [_row_item(r) for r in sorted(month_credits, key=lambda r: float(r.amount), reverse=True)[:LARGEST_COUNT]],
        },
        "recurring": {
            "monthly_total": round(sum(i["monthly"] for i in recurring_items), 2),
            "count": len(recurring_items),
            "items": recurring_items[:5],
        },
        "commitments": {"bills": bills_out, "subscriptions": upcoming_subs},
        "alerts": alerts[:6],
        "recent": [_row_item(r) for r in recent],
        "excluded": {
            "total": round(excluded_total, 2),
            "transfers": round(excluded["transfer"][0], 2),
            "transfers_count": excluded["transfer"][1],
            "card_payments": round(excluded["card_payment"][0], 2),
            "card_payments_count": excluded["card_payment"][1],
            "card_purchases": round(excluded["card_purchase"][0], 2),
            "card_purchases_count": excluded["card_purchase"][1],
        },
        # How credit cards are counted for this user, so the clients can say so next to the numbers
        "cards_counted": "at_payment" if cards_at_payment else "at_purchase",
        "data": {
            "has_transactions": bool(rows),
            "months_with_data": len(months_seen),
            "has_month_data": (month.credit_count + month.debit_count) > 0,
        },
        # Things the user may expect but the app cannot know: stated, not guessed
        "unavailable": [
            {"key": "balance", "title": "Account balance",
             "reason": "Bank balances are not tracked, so a total balance would be a guess."},
            {"key": "budget", "title": "Budget utilisation", "reason": "No budgets have been set up."},
            {"key": "investment_performance", "title": "Investment returns",
             "reason": "Only amounts invested are known; there is no reliable current value."},
        ],
    }
