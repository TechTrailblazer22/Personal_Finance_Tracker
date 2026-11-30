"""A payment shortly after midnight in India belongs to that Indian day, in every total and filter."""

from datetime import datetime, timezone

from sqlalchemy import select, text

from src.db import AppMeta, Transaction, migrate_dates_to_ist
from src.parsers.notifications.base import BaseNotificationParser
from tests.test_isolation_and_security import IsolationTestCase, _bearer

ME = {"sub": "local|tz@example.com", "email": "tz@example.com", "name": "Tia Zed"}


def epoch_ms(y, mo, d, h, mi, tz=timezone.utc):
    return int(datetime(y, mo, d, h, mi, tzinfo=tz).timestamp() * 1000)


class TestIndianTime(IsolationTestCase):
    def test_a_notification_just_after_midnight_in_india_is_stored_on_the_indian_day(self):
        # 19:00 UTC on 31 Oct is 00:30 on 1 Nov in India
        iso = BaseNotificationParser.epoch_ms_to_iso(epoch_ms(2026, 10, 31, 19, 0))
        self.assertEqual(iso, "2026-11-01T00:30:00")

    def test_filters_totals_and_display_agree_on_that_day(self):
        self.add_txn(ME["sub"], "Night Chai", 40.0, date="2026-11-01T00:30:00", n=1)
        h = _bearer(ME)
        nov = self.client.get("/api/transactions?month=2026-11", headers=h).json()
        octo = self.client.get("/api/transactions?month=2026-10", headers=h).json()
        self.assertEqual((nov["total"], octo["total"]), (1, 0))
        item = nov["items"][0]
        self.assertEqual((item["display_date"], item["time"], item["month_key"]), ("2026-11-01", "00:30", "2026-11"))

    def test_rows_saved_in_utc_by_an_older_version_are_converted_once(self):
        self.add_txn(ME["sub"], "Old Night Chai", 40.0, date="2026-10-31T19:00:00", n=1)
        self.add_txn(ME["sub"], "Dated Only", 10.0, date="2026-10-31", n=2)
        with self.Session() as s:
            s.execute(text("DELETE FROM app_meta WHERE key = 'dates_in_ist'"))
            s.commit()
        self.assertEqual(migrate_dates_to_ist(self.engine), 1)
        with self.Session() as s:
            dates = {t.merchant: t.date for t in s.scalars(select(Transaction))}
        self.assertEqual(dates["Old Night Chai"], "2026-11-01T00:30:00")
        self.assertEqual(dates["Dated Only"], "2026-10-31")  # a plain date has no time to convert
        self.assertEqual(migrate_dates_to_ist(self.engine), 0)  # never twice
        with self.Session() as s:
            self.assertIsNotNone(s.get(AppMeta, "dates_in_ist"))
            self.assertEqual(s.scalar(select(Transaction.date).where(Transaction.merchant == "Old Night Chai")), "2026-11-01T00:30:00")
