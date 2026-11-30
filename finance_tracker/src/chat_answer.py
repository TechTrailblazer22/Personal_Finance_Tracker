"""Plain-language answer for the AI Assistant, written from the rows its SQL returned.

The model only writes the query; the answer is composed here, on this machine, so the user's transactions
are never sent to a hosted model just to be described back. It states the figure the question asked for
("Total amount: ₹4,250.00.") instead of only counting rows.
"""

from __future__ import annotations

from typing import Any, Optional

NO_RECORDS = "No matching financial records found for your query."

_COUNT_HINTS = ("count", "num", "number", "qty", "quantity")
_MONEY_HINTS = ("amount", "total", "sum", "spend", "spent", "balance", "due", "price", "income", "expense", "invested", "outflow", "inflow")
_NOT_SUMMABLE = ("avg", "average", "mean", "median", "max", "min", "ratio", "pct", "percent", "rate", "nav", "units")


def inr(value: float) -> str:
    """Rupees with Indian digit grouping: ₹12,34,567.50"""
    sign = "-" if value < 0 else ""
    whole, frac = f"{abs(value):.2f}".split(".")
    if len(whole) > 3:
        head, tail = whole[:-3], whole[-3:]
        groups: list[str] = []
        while len(head) > 2:
            groups.insert(0, head[-2:])
            head = head[:-2]
        if head:
            groups.insert(0, head)
        whole = ",".join(groups + [tail])
    return f"{sign}₹{whole}.{frac}"


def _is_count(col: str) -> bool:
    low = col.lower()
    return any(h in low for h in _COUNT_HINTS)


def _is_money(col: str) -> bool:
    low = col.lower()
    return not _is_count(col) and any(h in low for h in _MONEY_HINTS)


def _is_summable(col: str) -> bool:
    return _is_money(col) and not any(h in col.lower() for h in _NOT_SUMMABLE)


def _number(value: Any) -> Optional[float]:
    if isinstance(value, bool) or value is None:
        return None
    try:
        return float(value)
    except (TypeError, ValueError):
        return None


def _label(col: str) -> str:
    text = col.replace("_", " ").strip()
    return text[:1].upper() + text[1:]


def _fmt(col: str, value: Any) -> str:
    if value is None:
        return "none"
    num = _number(value)
    if num is not None and _is_money(col):
        return inr(num)
    if num is not None and num == int(num) and abs(num) < 1e15:
        return str(int(num))
    if num is not None and isinstance(value, float):
        return f"{num:,.2f}"
    return str(value)


def summarize_rows(columns: list[str], rows: list[dict[str, Any]], truncated: bool = False) -> str:
    """One or two sentences that answer the question from the query result."""
    if not rows:
        return NO_RECORDS

    if len(rows) == 1:
        row = rows[0]
        shown = [c for c in columns if row.get(c) is not None]
        if not shown or all(_number(row[c]) == 0 for c in shown):
            return NO_RECORDS
        if len(columns) == 1:
            return f"{_label(columns[0])}: {_fmt(columns[0], row[columns[0]])}."
        return "; ".join(f"{_label(c)}: {_fmt(c, row[c])}" for c in shown) + "."

    count = len(rows)
    more = "at least " if truncated else ""
    total_col = next(
        (c for c in columns if _is_summable(c) and all(r.get(c) is None or _number(r.get(c)) is not None for r in rows)),
        None,
    )
    if "type" in columns and len(columns) > 2:
        total_col = None  # debits and credits listed together would add up to a meaningless figure
    total = sum(_number(r.get(total_col)) or 0.0 for r in rows) if total_col else None

    text_cols = [c for c in columns if not _is_money(c) and not _is_count(c) and any(isinstance(r.get(c), str) for r in rows)]
    if len(columns) == 2 and total_col and len(text_cols) == 1:
        # One label and one figure per row (a GROUP BY): name the first few
        label_col = text_cols[0]
        first = ", ".join(f"{r.get(label_col)} ({_fmt(total_col, r.get(total_col))})" for r in rows[:3])
        return f"Found {more}{count} groups totalling {inr(total or 0.0)}. Listed first: {first}."

    sentence = f"Found {more}{count} matching records"
    if total_col and total is not None:
        sentence += f", totalling {inr(total)}" + (" in the rows shown" if truncated else "")
    return sentence + "."
