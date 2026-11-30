"""The fast date helpers must give exactly what the slower strptime / strftime code did."""

import time
from datetime import date, datetime, timedelta

from src.api import _format_date_info
from src.dates import fast_day, week_of_year_monday


def test_week_number_matches_strftime_for_twelve_years():
    d = date(2015, 1, 1)
    while d < date(2027, 1, 1):
        assert f"{week_of_year_monday(d):02d}" == d.strftime("%W"), d
        d += timedelta(days=1)


def test_format_date_info_matches_the_old_strftime_output():
    samples = ["2026-10-12", "2026-10-12T18:30:43", "2026-10-12 18:30:43", "2026-10-12T18:30:43Z", "2026-10-12T18:30:43+00:00",
               "2024-02-29", "2026-01-01", "2026-12-31T23:59:59", "2025-01-05"]
    for raw in samples:
        got = _format_date_info(raw)
        clean = raw.replace("Z", "").split("+")[0]
        dt = datetime.strptime(clean[:19] if ("T" in clean or " " in clean) else clean[:10], "%Y-%m-%dT%H:%M:%S" if "T" in clean else ("%Y-%m-%d %H:%M:%S" if " " in clean else "%Y-%m-%d"))
        assert got == {
            "date": dt.strftime("%Y-%m-%d"), "datetime": dt.strftime("%Y-%m-%d %H:%M"), "month_key": dt.strftime("%Y-%m"),
            "month_label": dt.strftime("%B %Y"), "week_key": dt.strftime("%Y-W%W"),
            "week_label": f"Week {dt.strftime('%W')}, {dt.strftime('%Y')}",
        }, raw


def test_unreadable_dates_are_reported_as_unknown_not_guessed():
    for raw in ["", "garbage", "2026-13-40", "26-10-12", None]:
        assert _format_date_info(raw or "")["month_key"] == "Unknown", raw
    assert fast_day("2026-02-30") is None
    assert fast_day("2026/10/12") is None
    assert fast_day("2026-10-12T10:00:00").isoformat() == "2026-10-12"


def test_parsing_a_big_ledger_is_fast():
    rows = [f"2025-{(i % 12) + 1:02d}-{(i % 28) + 1:02d}T10:00:00" for i in range(60000)]
    start = time.perf_counter()
    for r in rows:
        fast_day(r)
    assert time.perf_counter() - start < 1.0  # strptime took about 3 s for this
