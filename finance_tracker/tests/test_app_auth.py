"""Mobile-app authentication: session-token ingestion and the app password for Google-only accounts."""

from datetime import timedelta
import os
from unittest.mock import patch

import jwt
from sqlalchemy import select

from src import auth
from src.auth import create_access_token
from src.db import Transaction, User
from tests.test_isolation_and_security import USER_A, USER_B, IsolationTestCase

ICICI_ALERT = {
    "package_name": "com.csam.icici.bank.imobile",
    "title": "ICICI Bank Update",
    "text": "Acct XX3210 debited with INR 3,200.00 on 10-Oct-26. Info: UPI-SWIGGY-429102. Available Bal: INR 12,000.",
    "posted_at": 1773000000000,
    "notification_key": "k-app-auth",
}
DEBIT_SMS = "Rs 300.00 debited from A/c XX1234 to Swiggy. UPI Ref 412345678901. Avl Bal Rs 9,000."


def bearer(token: str) -> dict:
    return {"Authorization": f"Bearer {token}"}


class TestSessionTokenIngestion(IsolationTestCase):
    def _sms(self, token: str, spoofed_user: str = "default_user"):
        return self.client.post(
            "/api/sms/bulk",
            json={"messages": [{"sender": "VM-HDFCBK-S", "body": DEBIT_SMS, "received_at": 1790000000000}], "user_id": spoofed_user},
            headers=bearer(token),
        )

    def test_sms_import_is_stored_under_the_token_owner(self):
        res = self._sms(create_access_token(USER_A))
        self.assertEqual(res.status_code, 200, res.text)
        self.assertEqual(res.json()["imported"], 1)
        with self.Session() as s:
            self.assertEqual(s.scalar(select(Transaction.user_id)), USER_A["sub"])

    def test_naming_someone_elses_email_cannot_redirect_the_data(self):
        with self.Session() as s:
            s.add(User(auth0_id=USER_B["sub"], email=USER_B["email"], name="B", provider="local"))
            s.commit()
        self._sms(create_access_token(USER_A), spoofed_user=USER_B["email"])
        with self.Session() as s:
            self.assertEqual(s.scalar(select(Transaction.user_id)), USER_A["sub"])

    def test_live_notification_uses_the_token_owner_too(self):
        res = self.client.post(
            "/notifications",
            json={**ICICI_ALERT, "user_id": USER_B["email"]},
            headers=bearer(create_access_token(USER_A)),
        )
        self.assertEqual(res.json()["status"], "processed")
        with self.Session() as s:
            self.assertEqual(s.scalar(select(Transaction.user_id)), USER_A["sub"])

    def test_legacy_shared_token_still_works_and_uses_the_payload_user(self):
        res = self.client.post("/notifications", json=ICICI_ALERT, headers=bearer("iso_test_token"))
        self.assertEqual(res.json()["status"], "processed")
        with self.Session() as s:
            self.assertEqual(s.scalar(select(Transaction.user_id)), "default_user")

    def test_every_kind_of_bad_credential_is_refused(self):
        expired = create_access_token(USER_A, expires_delta=timedelta(seconds=-5))
        forged = jwt.encode({"sub": "local|victim", "exp": 4102444800}, "attacker-secret", algorithm="HS256")
        for name, token in {
            "random string": "not-a-token",
            "demo token": "demo-token-google",
            "internal id": "default_user",
            "expired": expired,
            "forged signature": forged,
            "dotted garbage": "aaa.bbb.ccc",
        }.items():
            with self.subTest(name):
                self.assertEqual(self._sms(token).status_code, 401)
        self.assertEqual(self.client.post("/api/sms/bulk", json={"messages": []}).status_code, 401)
        self.assertEqual(self.client.post("/api/sms/bulk", json={"messages": []}, headers={"Authorization": "Basic abc"}).status_code, 401)

    def test_nothing_is_stored_for_a_refused_upload(self):
        self._sms("demo-token-google")
        with self.Session() as s:
            self.assertEqual(len(s.scalars(select(Transaction)).all()), 0)

    def test_a_dev_environment_does_not_turn_a_wrong_token_into_success(self):
        with patch.dict(os.environ, {"ENV": "development"}):
            self.assertEqual(self._sms("anything-at-all").status_code, 401)


class TestAppPassword(IsolationTestCase):
    GOOGLE = {"sub": "google-oauth2|abc123", "email": "g.user@example.com", "name": "G User"}

    def _google_user(self):
        with self.Session() as s:
            s.add(User(auth0_id=self.GOOGLE["sub"], email=self.GOOGLE["email"], name="G User", provider="google-oauth2"))
            s.commit()

    def _login(self, email, password):
        return self.client.post("/api/auth/login", json={"email": email, "password": password})

    def test_google_user_sets_a_password_then_signs_in_to_the_app(self):
        self._google_user()
        self.assertEqual(self._login(self.GOOGLE["email"], "secret-one1").status_code, 401)  # no password yet

        res = self.client.put("/api/auth/password", json={"new_password": "secret-one1"}, headers=bearer(create_access_token(self.GOOGLE)))
        self.assertEqual(res.status_code, 200, res.text)

        login = self._login(self.GOOGLE["email"], "secret-one1")
        self.assertEqual(login.status_code, 200)
        self.assertEqual(login.json()["user"]["sub"], self.GOOGLE["sub"])  # same account, same data

    def test_changing_an_existing_password_needs_the_current_one(self):
        self._google_user()
        h = bearer(create_access_token(self.GOOGLE))
        self.client.put("/api/auth/password", json={"new_password": "secret-one1"}, headers=h)

        wrong = self.client.put("/api/auth/password", json={"new_password": "secret-two2", "current_password": "nope"}, headers=h)
        self.assertEqual(wrong.status_code, 401)
        missing = self.client.put("/api/auth/password", json={"new_password": "secret-two2"}, headers=h)
        self.assertEqual(missing.status_code, 401)
        ok = self.client.put("/api/auth/password", json={"new_password": "secret-two2", "current_password": "secret-one1"}, headers=h)
        self.assertEqual(ok.status_code, 200)
        self.assertEqual(self._login(self.GOOGLE["email"], "secret-two2").status_code, 200)
        self.assertEqual(self._login(self.GOOGLE["email"], "secret-one1").status_code, 401)

    def test_short_passwords_and_anonymous_calls_are_refused(self):
        self._google_user()
        h = bearer(create_access_token(self.GOOGLE))
        self.assertEqual(self.client.put("/api/auth/password", json={"new_password": "abc"}, headers=h).status_code, 400)
        with patch.dict(os.environ, {"ENV": "production"}), patch.object(auth, "is_auth0_configured", return_value=False):
            anon = self.client.put("/api/auth/password", json={"new_password": "secret-one1"})
        self.assertEqual(anon.status_code, 401)

    def test_a_password_cannot_be_set_for_an_account_that_is_not_yours(self):
        self._google_user()
        res = self.client.put("/api/auth/password", json={"new_password": "hijack-pass1"}, headers=bearer(create_access_token(USER_A)))
        self.assertEqual(res.status_code, 200)  # it sets USER_A's own password, nobody else's
        self.assertEqual(self._login(self.GOOGLE["email"], "hijack-pass1").status_code, 401)
        self.assertEqual(self._login(USER_A["email"], "hijack-pass1").status_code, 200)
