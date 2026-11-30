"""Sign in with Google, forgot / reset password, sign-in hardening, and production safety of demo tokens."""

import hashlib
import os
import time
from datetime import datetime, timedelta, timezone
from unittest.mock import MagicMock, patch

import jwt
from cryptography.hazmat.primitives.asymmetric import rsa
from sqlalchemy import select

from src import google_auth, mailer, ratelimit
from src.db import PasswordReset, User
from tests.test_isolation_and_security import IsolationTestCase

CLIENT_ID = "web-client-id.apps.googleusercontent.com"
_KEY = rsa.generate_private_key(public_exponent=65537, key_size=2048)


def google_token(email="gina@gmail.com", sub="g-123", aud=CLIENT_ID, verified=True, iss="https://accounts.google.com", exp_in=600, name="Gina Google"):
    now = int(time.time())
    claims = {"iss": iss, "aud": aud, "sub": sub, "email": email, "email_verified": verified, "name": name,
              "picture": "https://lh3.googleusercontent.com/a/x", "iat": now, "exp": now + exp_in}
    return jwt.encode(claims, _KEY, algorithm="RS256", headers={"kid": "k1"})


class AuthCase(IsolationTestCase):
    def setUp(self):
        super().setUp()
        ratelimit.reset()
        self.env2 = patch.dict(os.environ, {"GOOGLE_CLIENT_ID": CLIENT_ID, "RATE_LIMIT_DISABLED": "0", "ENV": "development",
                                            "MAIL_FROM": "", "BREVO_API_KEY": "", "RESEND_API_KEY": "", "SMTP_HOST": ""})
        self.env2.start()
        fake = MagicMock()
        fake.get_signing_key_from_jwt.return_value = MagicMock(key=_KEY.public_key())
        self.jwks = patch.object(google_auth, "_jwks_client", return_value=fake)
        self.jwks.start()

    def tearDown(self):
        self.jwks.stop()
        self.env2.stop()
        ratelimit.reset()
        super().tearDown()

    def register(self, email="ravi@example.com", password="password-1"):
        r = self.client.post("/api/auth/register", json={"name": "Ravi", "email": email, "password": password})
        self.assertEqual(r.status_code, 200, r.text)
        return r.json()

    def login(self, email, password):
        return self.client.post("/api/auth/login", json={"email": email, "password": password})

    def google(self, **kw):
        return self.client.post("/api/auth/google", json={"id_token": google_token(**kw)})

    def user(self, email):
        with self.Session() as s:
            u = s.scalar(select(User).where(User.email == email))
            s.expunge(u)
            return u


class TestGoogleSignIn(AuthCase):
    def test_a_new_google_user_gets_an_account_and_a_working_session(self):
        r = self.google()
        self.assertEqual(r.status_code, 200, r.text)
        body = r.json()
        self.assertTrue(body["is_new_user"])
        self.assertEqual(body["user"]["email"], "gina@gmail.com")
        me = self.client.get("/api/auth/me", headers={"Authorization": f"Bearer {body['token']}"})
        self.assertEqual(me.status_code, 200)
        u = self.user("gina@gmail.com")
        self.assertTrue(u.email_verified)
        self.assertIsNone(u.password_hash)

    def test_signing_in_again_reuses_the_account(self):
        first = self.google().json()
        second = self.google().json()
        self.assertFalse(second["is_new_user"])
        self.assertEqual(first["user"]["sub"], second["user"]["sub"])

    def test_a_token_for_someone_elses_app_is_refused(self):
        self.assertEqual(self.google(aud="another-app.apps.googleusercontent.com").status_code, 401)

    def test_expired_unverified_wrong_issuer_and_garbage_tokens_are_refused(self):
        self.assertEqual(self.google(exp_in=-3600).status_code, 401)
        self.assertEqual(self.google(verified=False).status_code, 401)
        self.assertEqual(self.google(iss="https://evil.example.com").status_code, 401)
        self.assertEqual(self.client.post("/api/auth/google", json={"id_token": "not.a.jwt"}).status_code, 401)
        self.assertEqual(self.client.post("/api/auth/google", json={"id_token": ""}).status_code, 401)

    def test_a_token_signed_with_another_key_is_refused(self):
        other = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        now = int(time.time())
        forged = jwt.encode({"iss": "https://accounts.google.com", "aud": CLIENT_ID, "sub": "x", "email": "a@b.com",
                             "email_verified": True, "iat": now, "exp": now + 600}, other, algorithm="RS256")
        self.assertEqual(self.client.post("/api/auth/google", json={"id_token": forged}).status_code, 401)

    def test_unconfigured_server_says_so(self):
        with patch.dict(os.environ, {"GOOGLE_CLIENT_ID": ""}):
            self.assertEqual(self.google().status_code, 503)

    def test_it_keeps_the_data_of_an_account_that_already_exists_for_that_email(self):
        with self.Session() as s:  # the older Auth0 Google login
            s.add(User(auth0_id="google-oauth2|777", email="gina@gmail.com", name="Gina", provider="google-oauth2", email_verified=True))
            s.commit()
        body = self.google().json()
        self.assertEqual(body["user"]["sub"], "google-oauth2|777")  # same id, so same transactions
        self.assertFalse(body["is_new_user"])

    def test_a_squatted_unverified_password_account_loses_its_password_and_sessions(self):
        squatter = self.register("gina@gmail.com", "attackers-pass1")
        r = self.google().json()
        self.assertTrue(r["password_removed"])
        self.assertEqual(self.login("gina@gmail.com", "attackers-pass1").status_code, 401)
        old = self.client.get("/api/auth/me", headers={"Authorization": f"Bearer {squatter['token']}"})
        self.assertEqual(old.status_code, 401)
        new = self.client.get("/api/auth/me", headers={"Authorization": f"Bearer {r['token']}"})
        self.assertEqual(new.status_code, 200)

    def test_a_verified_password_account_keeps_its_password(self):
        self.register("gina@gmail.com", "genuine-pass1")
        with self.Session() as s:
            u = s.scalar(select(User).where(User.email == "gina@gmail.com"))
            u.email_verified = True
            s.commit()
        r = self.google().json()
        self.assertFalse(r["password_removed"])
        self.assertEqual(self.login("gina@gmail.com", "genuine-pass1").status_code, 200)


class TestForgotAndResetPassword(AuthCase):
    def request_reset(self, email="ravi@example.com"):
        sent = []
        with patch.object(mailer, "send_email", side_effect=lambda to, subj, text, html=None: sent.append((to, text)) or True):
            r = self.client.post("/api/auth/forgot-password", json={"email": email})
        return r, sent

    @staticmethod
    def secret(text):
        return text.split("#reset=")[1].split()[0].strip()

    def test_the_answer_is_identical_for_known_and_unknown_addresses(self):
        self.register()
        known, sent = self.request_reset("ravi@example.com")
        unknown, sent2 = self.request_reset("nobody@example.com")
        self.assertEqual(known.status_code, unknown.status_code)
        self.assertEqual(known.json()["message"], unknown.json()["message"])
        self.assertEqual(len(sent), 1)
        self.assertEqual(sent2, [])

    def test_the_emailed_link_sets_a_new_password_once(self):
        self.register()
        _, sent = self.request_reset()
        token = self.secret(sent[0][1])
        r = self.client.post("/api/auth/reset-password", json={"token": token, "new_password": "brand-new-pass"})
        self.assertEqual(r.status_code, 200, r.text)
        self.assertEqual(self.login("ravi@example.com", "brand-new-pass").status_code, 200)
        self.assertEqual(self.login("ravi@example.com", "password-1").status_code, 401)
        again = self.client.post("/api/auth/reset-password", json={"token": token, "new_password": "another-pass-9"})
        self.assertEqual(again.status_code, 400)

    def test_the_secret_is_stored_hashed_and_a_wrong_secret_fails(self):
        self.register()
        _, sent = self.request_reset()
        token = self.secret(sent[0][1])
        with self.Session() as s:
            row = s.scalar(select(PasswordReset))
            self.assertNotEqual(row.token_hash, token)
            self.assertEqual(row.token_hash, hashlib.sha256(token.encode()).hexdigest())
        bad = self.client.post("/api/auth/reset-password", json={"token": token[:-2] + "xx", "new_password": "brand-new-pass"})
        self.assertEqual(bad.status_code, 400)

    def test_an_expired_link_is_refused(self):
        self.register()
        _, sent = self.request_reset()
        token = self.secret(sent[0][1])
        with self.Session() as s:
            row = s.scalar(select(PasswordReset))
            row.expires_at = datetime.now(timezone.utc) - timedelta(minutes=1)
            s.commit()
        r = self.client.post("/api/auth/reset-password", json={"token": token, "new_password": "brand-new-pass"})
        self.assertEqual(r.status_code, 400)

    def test_only_the_newest_link_works(self):
        self.register()
        _, first = self.request_reset()
        _, second = self.request_reset()
        old, new = self.secret(first[0][1]), self.secret(second[0][1])
        self.assertEqual(self.client.post("/api/auth/reset-password", json={"token": old, "new_password": "brand-new-pass"}).status_code, 400)
        self.assertEqual(self.client.post("/api/auth/reset-password", json={"token": new, "new_password": "brand-new-pass"}).status_code, 200)

    def test_resetting_ends_every_earlier_session(self):
        reg = self.register()
        _, sent = self.request_reset()
        self.client.post("/api/auth/reset-password", json={"token": self.secret(sent[0][1]), "new_password": "brand-new-pass"})
        old = self.client.get("/api/auth/me", headers={"Authorization": f"Bearer {reg['token']}"})
        self.assertEqual(old.status_code, 401)

    def test_the_new_password_must_be_long_enough(self):
        self.register()
        _, sent = self.request_reset()
        r = self.client.post("/api/auth/reset-password", json={"token": self.secret(sent[0][1]), "new_password": "short"})
        self.assertEqual(r.status_code, 400)

    def test_a_google_only_account_can_use_it_to_get_a_password(self):
        self.google()
        _, sent = self.request_reset("gina@gmail.com")
        r = self.client.post("/api/auth/reset-password", json={"token": self.secret(sent[0][1]), "new_password": "app-password-1"})
        self.assertEqual(r.status_code, 200)
        self.assertEqual(self.login("gina@gmail.com", "app-password-1").status_code, 200)

    def test_requests_are_limited_per_address(self):
        self.register()
        for _ in range(3):
            self.assertEqual(self.request_reset()[0].status_code, 200)
        self.assertEqual(self.request_reset()[0].status_code, 429)

    def test_in_development_the_link_is_handed_back_when_nothing_can_be_emailed(self):
        self.register()
        r = self.client.post("/api/auth/forgot-password", json={"email": "ravi@example.com"})
        self.assertIn("#reset=", r.json().get("dev_reset_link", ""))

    def test_in_production_the_link_is_never_returned(self):
        self.register()
        with patch.dict(os.environ, {"ENV": "production"}):
            r = self.client.post("/api/auth/forgot-password", json={"email": "ravi@example.com"})
        self.assertEqual(r.status_code, 200)
        self.assertNotIn("dev_reset_link", r.json())


class TestSignInHardening(AuthCase):
    def test_wrong_password_and_unknown_account_look_the_same(self):
        self.register()
        a = self.login("ravi@example.com", "wrong-password")
        b = self.login("ghost@example.com", "wrong-password")
        self.assertEqual((a.status_code, a.json()["detail"]), (b.status_code, b.json()["detail"]))

    def test_repeated_wrong_passwords_lock_the_account_for_a_while(self):
        self.register()
        for _ in range(10):
            self.assertEqual(self.login("ravi@example.com", "nope-nope-1").status_code, 401)
        self.assertEqual(self.login("ravi@example.com", "nope-nope-1").status_code, 429)
        self.assertEqual(self.login("ravi@example.com", "password-1").status_code, 429)  # locked even for the right one

    def test_a_success_forgives_earlier_typos(self):
        self.register()
        for _ in range(5):
            self.login("ravi@example.com", "typo-typo-1")
        self.assertEqual(self.login("ravi@example.com", "password-1").status_code, 200)
        for _ in range(9):
            self.login("ravi@example.com", "typo-typo-1")
        self.assertEqual(self.login("ravi@example.com", "password-1").status_code, 200)

    def test_registration_is_limited_per_caller(self):
        for i in range(10):
            self.assertEqual(self.client.post("/api/auth/register", json={"email": f"u{i}@example.com", "password": "password-1"}).status_code, 200)
        self.assertEqual(self.client.post("/api/auth/register", json={"email": "u11@example.com", "password": "password-1"}).status_code, 429)

    def test_passwords_need_eight_characters(self):
        r = self.client.post("/api/auth/register", json={"email": "s@example.com", "password": "1234567"})
        self.assertEqual(r.status_code, 400)

    def test_an_old_weak_hash_still_works_and_is_upgraded(self):
        self.register()
        salt = os.urandom(16)
        legacy = f"{salt.hex()}:{hashlib.pbkdf2_hmac('sha256', b'password-1', salt, 100_000).hex()}"
        with self.Session() as s:
            u = s.scalar(select(User).where(User.email == "ravi@example.com"))
            u.password_hash = legacy
            s.commit()
        self.assertEqual(self.login("ravi@example.com", "password-1").status_code, 200)
        self.assertTrue(self.user("ravi@example.com").password_hash.startswith("pbkdf2_sha256$"))
        self.assertEqual(self.login("ravi@example.com", "password-1").status_code, 200)

    def test_demo_tokens_do_not_work_in_production(self):
        with patch.dict(os.environ, {"ENV": "production"}):
            for token in ("demo-token-google", "demo-anything"):
                r = self.client.get("/api/auth/me", headers={"Authorization": f"Bearer {token}"})
                self.assertEqual(r.status_code, 401, token)

    def test_config_says_what_is_available_without_leaking_secrets(self):
        c = self.client.get("/api/auth/config").json()
        self.assertEqual((c["googleEnabled"], c["googleClientId"]), (True, CLIENT_ID))
        self.assertEqual(c["minPasswordLength"], 8)
        with patch.dict(os.environ, {"GOOGLE_CLIENT_ID": "", "ENV": "production"}):
            c = self.client.get("/api/auth/config").json()
        self.assertEqual((c["googleEnabled"], c["demoModeAvailable"], c["passwordResetAvailable"]), (False, False, False))
