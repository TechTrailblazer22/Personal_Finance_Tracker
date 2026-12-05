"""Website -> phone sync requests: the website asks, the phone polls, scans, reports; the website watches."""

from datetime import datetime, timedelta, timezone
from unittest.mock import patch

from sqlalchemy import select

from src.db import AppMeta, PhoneSyncRequest
from tests.test_isolation_and_security import USER_A, USER_B, IsolationTestCase, _bearer


class PhoneSyncCase(IsolationTestCase):
    ASK = "/api/phone/sync-requests"

    def setUp(self):
        super().setUp()
        self.web = _bearer(USER_A)
        self.phone = _bearer(USER_A)  # the app signs in as the same account

    def ask(self, start="2026-10-01", end="2026-10-18", headers=None):
        body = {k: v for k, v in (("start_date", start), ("end_date", end)) if v is not None}
        return self.client.post(self.ASK, json=body, headers=headers or self.web)

    def poll(self, headers=None):
        res = self.client.get(f"{self.ASK}/pending", headers=headers or self.phone)
        self.assertEqual(res.status_code, 200, res.text)
        return res.json()["requests"]

    def status(self, request_id, headers=None):
        res = self.client.get(f"{self.ASK}/{request_id}", headers=headers or self.web)
        self.assertEqual(res.status_code, 200, res.text)
        return res.json()

    def report(self, request_id, status="done", imported=0, message=None, headers=None):
        return self.client.post(
            f"{self.ASK}/{request_id}/complete",
            json={"status": status, "imported": imported, "message": message},
            headers=headers or self.phone,
        )

    def edit(self, request_id, **fields):
        with self.Session() as s:
            row = s.get(PhoneSyncRequest, request_id)
            for k, v in fields.items():
                setattr(row, k, v)
            s.commit()


class TestAskingThePhone(PhoneSyncCase):
    def test_an_account_whose_phone_never_connected_has_nobody_to_ask(self):
        res = self.ask()
        self.assertEqual(res.status_code, 200)
        self.assertEqual((res.json()["status"], res.json()["reason"]), ("unavailable", "no_phone"))
        with self.Session() as s:
            self.assertEqual(s.scalars(select(PhoneSyncRequest)).all(), [])  # nothing was queued

    def test_once_the_phone_has_polled_a_request_is_queued_and_the_phone_counts_as_online(self):
        self.poll()  # the app starts and asks for work
        body = self.ask().json()
        self.assertEqual((body["status"], body["start_date"], body["end_date"]), ("pending", "2026-10-01", "2026-10-18"))
        self.assertTrue(body["phone_online"])

    def test_a_phone_that_only_ever_sent_payments_is_asked_but_not_online(self):
        # an older app version: it uploaded transactions but never polls
        self.add_txn(USER_A["sub"], "Zomato", 300, source="sms", sources="sms")
        body = self.ask().json()
        self.assertEqual(body["status"], "pending")
        self.assertFalse(body["phone_online"])  # the website can say "open the app"

    def test_the_same_window_asked_twice_is_one_request(self):
        self.poll()
        first = self.ask().json()["id"]
        self.assertEqual(self.ask().json()["id"], first)
        self.assertNotEqual(self.ask(start="2026-09-01", end="2026-09-30").json()["id"], first)

    def test_open_ended_windows_are_allowed(self):
        self.poll()
        body = self.ask(start=None, end=None).json()
        self.assertEqual((body["start_date"], body["end_date"]), (None, None))

    def test_bad_dates_are_refused_with_a_reason(self):
        self.poll()
        self.assertEqual(self.ask(start="soon").status_code, 400)
        res = self.ask(start="2026-10-18", end="2026-10-01")
        self.assertEqual(res.status_code, 400)
        self.assertIn("end_date", res.json()["detail"])


class TestThePhoneDoingTheWork(PhoneSyncCase):
    def test_the_phone_gets_each_request_once_and_the_website_sees_it_claimed(self):
        self.poll()
        rid = self.ask().json()["id"]
        got = self.poll()
        self.assertEqual([(r["id"], r["start_date"], r["end_date"]) for r in got], [(rid, "2026-10-01", "2026-10-18")])
        self.assertEqual(self.poll(), [])  # already handed over
        self.assertEqual(self.status(rid)["status"], "claimed")

    def test_reporting_done_tells_the_website_how_many_came_in(self):
        self.poll()
        rid = self.ask().json()["id"]
        self.poll()
        res = self.report(rid, "done", imported=7)
        self.assertEqual(res.status_code, 200, res.text)
        done = self.status(rid)
        self.assertEqual((done["status"], done["imported"]), ("done", 7))

    def test_a_failure_carries_its_reason_to_the_website(self):
        self.poll()
        rid = self.ask().json()["id"]
        self.poll()
        self.report(rid, "failed", message="SMS access is off")
        failed = self.status(rid)
        self.assertEqual((failed["status"], failed["message"]), ("failed", "SMS access is off"))

    def test_a_repeated_report_changes_nothing(self):
        self.poll()
        rid = self.ask().json()["id"]
        self.poll()
        self.report(rid, "done", imported=3)
        self.report(rid, "failed", message="late duplicate", imported=0)
        again = self.status(rid)
        self.assertEqual((again["status"], again["imported"]), ("done", 3))

    def test_a_claim_the_phone_never_finished_is_offered_again(self):
        self.poll()
        rid = self.ask().json()["id"]
        self.poll()  # claimed, then the app is closed
        self.edit(rid, claimed_at=datetime.now(timezone.utc) - timedelta(minutes=5))
        self.assertEqual(self.status(rid)["status"], "pending")
        self.assertEqual([r["id"] for r in self.poll()], [rid])

    def test_an_old_request_expires_instead_of_running_long_after_the_search(self):
        self.poll()
        rid = self.ask().json()["id"]
        self.edit(rid, created_at=datetime.now(timezone.utc) - timedelta(minutes=31))
        self.assertEqual(self.status(rid)["status"], "expired")
        self.assertEqual(self.poll(), [])

    def test_the_phone_is_offline_when_it_stopped_polling(self):
        self.poll()
        rid = self.ask().json()["id"]
        self.assertTrue(self.status(rid)["phone_online"])
        with self.Session() as s:
            for row in s.scalars(select(AppMeta).where(AppMeta.key.like("phone_poll:%"))):
                row.value = (datetime.now(timezone.utc) - timedelta(minutes=2)).isoformat()
            s.commit()
        self.assertFalse(self.status(rid)["phone_online"])


class TestRequestsBelongToTheirOwner(PhoneSyncCase):
    def test_another_account_cannot_see_report_on_or_receive_a_request(self):
        self.poll()
        rid = self.ask().json()["id"]
        stranger = _bearer(USER_B)
        self.assertEqual(self.client.get(f"{self.ASK}/{rid}", headers=stranger).status_code, 404)
        self.assertEqual(self.report(rid, "done", imported=99, headers=stranger).status_code, 404)
        self.assertEqual(self.poll(headers=stranger), [])  # B's phone is not handed A's work
        self.assertEqual(self.status(rid)["status"], "pending")

    def test_one_accounts_phone_does_not_make_another_account_online(self):
        self.poll()  # A's phone
        self.assertEqual(self.ask(headers=_bearer(USER_B)).json()["reason"], "no_phone")

    def test_requests_need_a_signed_in_user(self):
        with patch.dict("os.environ", {"ENV": "production"}):
            res = self.client.post(self.ASK, json={})
        self.assertEqual(res.status_code, 401)
