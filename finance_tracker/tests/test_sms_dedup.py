"""Two real payments must both be kept; the same message arriving again must not be counted twice."""

from sqlalchemy import select

from src.db import Transaction
from tests.test_isolation_and_security import IsolationTestCase, _bearer

ME = {"sub": "local|dedup@example.com", "email": "dedup@example.com", "name": "Dee Dup"}
T0 = 1_790_000_000_000  # an arbitrary delivery time, in milliseconds


def upi(amount, ref, to="Chai Point"):
    return f"Dear UPI user A/C X5424 debited by {amount} on date 17Oct26 trf to {to} Refno {ref}"


class TestSmsDeduplication(IsolationTestCase):
    def setUp(self):
        super().setUp()
        self.h = _bearer(ME)

    def send(self, *messages):
        msgs = [{"sender": "VM-UNIONB", "body": b, "received_at": t} for b, t in messages]
        r = self.client.post("/api/sms/bulk", json={"messages": msgs}, headers=self.h)
        self.assertEqual(r.status_code, 200, r.text)
        return r.json()

    def rows(self):
        with self.Session() as s:
            return s.scalars(select(Transaction).where(Transaction.user_id == ME["sub"])).all()

    def test_two_payments_of_the_same_amount_to_the_same_payee_on_the_same_day_are_both_kept(self):
        r = self.send((upi("50.00", "111111111111"), T0), (upi("50.00", "222222222222"), T0 + 600_000))
        self.assertEqual((r["imported"], r["duplicates"]), (2, 0))
        self.assertEqual(len(self.rows()), 2)
        self.assertEqual(r["summary"]["total_debit"], 100.0)

    def test_the_same_message_again_is_recognised(self):
        first = self.send((upi("50.00", "111111111111"), T0))
        again = self.send((upi("50.00", "111111111111"), T0))
        self.assertEqual((first["imported"], again["imported"], again["duplicates"]), (1, 0, 1))
        self.assertEqual(len(self.rows()), 1)

    def test_the_same_message_twice_in_one_upload_counts_once(self):
        r = self.send((upi("50.00", "111111111111"), T0), (upi("50.00", "111111111111"), T0))
        self.assertEqual((r["imported"], r["duplicates"]), (1, 1))
        self.assertEqual(r["summary"]["total_debit"], 50.0)

    def test_a_payment_is_not_lost_when_only_the_time_tells_it_apart(self):
        a = "Rs 20.00 debited from A/c XX1234 to Shop One. Avl bal Rs 900"
        r = self.send((a, T0), (a, T0 + 3_600_000))
        self.assertEqual(r["imported"], 2)

    def test_rows_saved_before_this_change_are_still_recognised_when_re_imported(self):
        import hashlib

        body = upi("75.00", "333333333333")
        self.send((body, T0))
        with self.Session() as s:  # rewrite the row as an older version would have stored it
            row = s.scalar(select(Transaction).where(Transaction.user_id == ME["sub"]))
            legacy = f"{ME['sub']}|{row.date[:10]}|{row.amount}|{row.merchant}|{row.type}|sms"
            row.dedup_hash = hashlib.sha256(legacy.encode()).hexdigest()
            s.commit()
        again = self.send((body, T0))
        self.assertEqual((again["imported"], again["duplicates"]), (0, 1))
        self.assertEqual(len(self.rows()), 1)

    def test_a_legacy_row_does_not_swallow_a_different_payment_with_another_reference(self):
        import hashlib

        self.send((upi("75.00", "333333333333"), T0))
        with self.Session() as s:
            row = s.scalar(select(Transaction).where(Transaction.user_id == ME["sub"]))
            legacy = f"{ME['sub']}|{row.date[:10]}|{row.amount}|{row.merchant}|{row.type}|sms"
            row.dedup_hash = hashlib.sha256(legacy.encode()).hexdigest()
            s.commit()
        other = self.send((upi("75.00", "444444444444"), T0 + 60_000))
        self.assertEqual(other["imported"], 1)
        self.assertEqual(len(self.rows()), 2)
