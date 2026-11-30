"""Fast date handling for the places that touch thousands of rows.

`datetime.strptime` costs about 50 microseconds a call, which on a ledger of tens of thousands of rows is
seconds of pure parsing. Stored dates are 'YYYY-MM-DD' or 'YYYY-MM-DDTHH:MM:SS', so the day can be read
straight from fixed positions.
"""

from __future__ import annotations

from datetime import date, datetime
from typing import Optional

from src.parsers.sms_rules import IST


def today_ist() -> date:
    """Today's date in India. Every "today", "this month" and "past 7 days" in the app means this one, so the
    dashboard, the insights and the phone agree even in the hours when UTC is still on the previous day."""
    return datetime.now(IST).date()


def fast_day(raw: Optional[str]) -> Optional[date]:
    """The calendar day at the start of a stored date string, or None when it is not a real date."""
    if not raw or len(raw) < 10 or raw[4] != "-" or raw[7] != "-":
        return None
    try:
        return date(int(raw[0:4]), int(raw[5:7]), int(raw[8:10]))
    except ValueError:
        return None


def week_of_year_monday(d: date) -> int:
    """The same number as strftime('%W'): weeks start on Monday, days before the first Monday are week 0."""
    return (d.timetuple().tm_yday - 1 + 7 - d.weekday()) // 7
