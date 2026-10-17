"""SMS import dating: an undated SMS must be stored on its delivery date (in IST), so
importing a past month/week lands the transactions in that period."""

from datetime import datetime
import unittest

from sqlalchemy import select

from src.auth import create_access_token
from src.db import Transaction
from src.parsers.sms_verifier import IST, SmsVerifier
from tests.test_isolation_and_security import IsolationTestCase


def ist_ms(year: int, month: int, day: int, hour: int = 12, minute: int = 0) -> int:
    return int(datetime(year, month, day, hour, minute, tzinfo=IST).timestamp() * 1000)


def debit_sms(amount: str, merchant: str = "Swiggy") -> str:
    return f"Rs {amount} debited from A/c XX1234 to {merchant}. UPI Ref 412345678901. Avl Bal Rs 9,999.00"


class TestDeliveryDateFallback(unittest.TestCase):
    def test_delivery_time_is_used_when_body_has_no_date(self) -> None:
        v = SmsVerifier()
        res = v.classify_sms(debit_sms("450.00"), sender="HDFCBK", use_llm=False, received_at=ist_ms(2026, 10, 5))
        self.assertTrue(res.accepted)
        self.assertEqual(res.date, "2026-10-05")

    def test_date_is_the_ist_calendar_day_not_utc(self) -> None:
        v = SmsVerifier()
        # 01:00 IST on 1 Nov is still 31 Oct in UTC; it must count as November
        self.assertEqual(v.extract_date_from_body("no date here", fallback_ts=ist_ms(2026, 11, 1, 1, 0)), "2026-11-01")
        # 23:30 IST on 31 Oct stays in October
        self.assertEqual(v.extract_date_from_body("no date here", fallback_ts=ist_ms(2026, 10, 31, 23, 30)), "2026-10-31")

    def test_seconds_and_millis_timestamps_both_work(self) -> None:
        v = SmsVerifier()
        ms = ist_ms(2026, 9, 12)
        self.assertEqual(v.extract_date_from_body("x", fallback_ts=ms), "2026-09-12")
        self.assertEqual(v.extract_date_from_body("x", fallback_ts=ms // 1000), "2026-09-12")

    def test_explicit_body_date_still_wins(self) -> None:
        v = SmsVerifier()
        text = debit_sms("450.00") + " on 02-Sep-26"
        res = v.classify_sms(text, sender="HDFCBK", use_llm=False, received_at=ist_ms(2026, 10, 5))
        self.assertEqual(res.date, "2026-09-02")


class TestBulkImportDates(IsolationTestCase):
    def _import(self, messages: list[dict]) -> dict:
        res = self.client.post(
            "/api/sms/bulk",
            json={"messages": messages, "user_id": "default_user"},
            headers={"Authorization": "Bearer iso_test_token"},
        )
        self.assertEqual(res.status_code, 200)
        return res.json()

    def test_past_months_are_stored_in_their_own_month(self) -> None:
        out = self._import([
            {"sender": "HDFCBK", "body": debit_sms("101.00"), "received_at": ist_ms(2026, 9, 20)},
            {"sender": "HDFCBK", "body": debit_sms("202.00"), "received_at": ist_ms(2026, 10, 5)},
            {"sender": "HDFCBK", "body": debit_sms("303.00"), "received_at": ist_ms(2026, 11, 1, 0, 30)},
        ])
        self.assertEqual(out["imported"], 3)
        with self.Session() as s:
            dates = dict(s.execute(select(Transaction.amount, Transaction.date)).all())
        self.assertEqual(dates, {101.0: "2026-09-20", 202.0: "2026-10-05", 303.0: "2026-11-01"})

        resp = self.client.get(
            "/api/transactions?month=2026-10",
            headers={"Authorization": "Bearer " + create_access_token({"sub": "default_user", "email": "x@example.com"})},
        ).json()
        self.assertEqual([i["amount"] for i in resp["items"]], [202.0])

    def test_reimporting_an_overlapping_window_adds_nothing(self) -> None:
        msgs = [{"sender": "HDFCBK", "body": debit_sms("404.00"), "received_at": ist_ms(2026, 10, 7)}]
        self.assertEqual(self._import(msgs)["imported"], 1)
        again = self._import(msgs)
        self.assertEqual((again["imported"], again["duplicates"]), (0, 1))


if __name__ == "__main__":
    unittest.main()
