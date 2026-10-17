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


class TestFutureDatesAreNeverUsed(unittest.TestCase):
    """A payment cannot happen after the SMS that reports it (the "15 December" bug)."""

    DELIVERED = ist_ms(2026, 10, 17)

    def date_of(self, body: str) -> str:
        return SmsVerifier().extract_date_from_body(body, fallback_ts=self.DELIVERED)

    def test_deadline_and_schedule_dates_are_ignored(self) -> None:
        for body in (
            "Rs 450 debited from A/c XX1234. Next EMI due on 15/12/2026. Avl Bal Rs 9,000",
            "Rs 450 debited from A/c XX1234. Offer valid till 15 Dec 2026. Avl Bal Rs 9,000",
            "Rs 450 debited from A/c XX1234. Auto-renews on 15-Dec-26",
            "Rs 450 debited from A/c XX1234. Mandate starts 15/12/2026",
        ):
            with self.subTest(body=body):
                self.assertEqual(self.date_of(body), "2026-10-17")

    def test_any_date_after_delivery_is_rejected_even_without_keywords(self) -> None:
        self.assertEqual(self.date_of("Rs 450 debited from A/c XX1234 on 15-Dec-26"), "2026-10-17")
        self.assertEqual(self.date_of("Rs 450 debited from A/c XX1234 on 15/12/2026"), "2026-10-17")

    def test_next_day_slack_and_past_dates_still_work(self) -> None:
        self.assertEqual(self.date_of("Rs 450 debited from A/c XX1234 on 18-Oct-26"), "2026-10-18")
        self.assertEqual(self.date_of("Rs 450 debited from A/c XX1234 on 02-Sep-26"), "2026-09-02")

    def test_a_later_valid_date_in_the_same_message_is_still_found(self) -> None:
        body = "Next EMI due 15/12/2026. Rs 450 debited from A/c XX1234 on 16-Oct-26."
        self.assertEqual(self.date_of(body), "2026-10-16")

    def test_without_a_delivery_time_today_is_the_ceiling(self) -> None:
        got = SmsVerifier().extract_date_from_body("Rs 450 debited on 15-Dec-2099")
        self.assertEqual(got, datetime.now(IST).strftime("%Y-%m-%d"))

    def test_mandate_with_a_future_start_date_is_dated_by_delivery(self) -> None:
        text = ("Dear Cardholder, your payment e-Mandate with your credit card ending 9619 has been registered. "
                "Merchant: Anthropic, e-Mandate Limit Amount (INR): 2399.00, Start date: 15/12/2026, End date: 15/12/2046.")
        res = SmsVerifier().classify_sms(text, received_at=self.DELIVERED)
        self.assertTrue(res.accepted)
        self.assertEqual(res.date, "2026-10-17")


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

    def test_no_stored_transaction_is_dated_after_its_sms(self) -> None:
        out = self._import([
            {"sender": "HDFCBK", "body": debit_sms("505.00") + " Next EMI due 15/12/2026", "received_at": ist_ms(2026, 10, 17)},
            {"sender": "HDFCBK", "body": debit_sms("606.00") + " on 15-Dec-26", "received_at": ist_ms(2026, 10, 17, 18, 0)},
        ])
        self.assertEqual(out["imported"], 2)
        with self.Session() as s:
            dates = {t.date for t in s.scalars(select(Transaction)).all()}
        self.assertEqual(dates, {"2026-10-17"})

    def test_reimporting_an_overlapping_window_adds_nothing(self) -> None:
        msgs = [{"sender": "HDFCBK", "body": debit_sms("404.00"), "received_at": ist_ms(2026, 10, 7)}]
        self.assertEqual(self._import(msgs)["imported"], 1)
        again = self._import(msgs)
        self.assertEqual((again["imported"], again["duplicates"]), (0, 1))


if __name__ == "__main__":
    unittest.main()
