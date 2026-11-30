"""SMS classifier: the labeled corpus, look-alike edge cases, the LLM gray zone, blocking and times."""

from datetime import datetime
import json
from pathlib import Path
import unittest
from unittest.mock import patch

from sqlalchemy import select

from src.auth import create_access_token
from src.db import SmsBlockedTemplate, SqlVerdictStore, Transaction
from src.parsers import sms_rules
from src.parsers.sms_judge import JudgeVerdict, SmsJudge, build_user_prompt, parse_and_validate
from src.parsers.sms_rules import IST
from src.parsers.sms_verifier import SmsVerifier
from tests.test_isolation_and_security import IsolationTestCase

CORPUS = json.loads((Path(__file__).parent / "data" / "sms_labeled.json").read_text(encoding="utf-8"))


class NoJudge(SmsJudge):
    """Fails loudly if the rules ever need the LLM for a message that should be decided locally."""

    def judge(self, text, sender=""):  # pragma: no cover - only reached on a bug
        raise AssertionError(f"LLM consulted for: {text[:60]}")


class StubJudge(SmsJudge):
    def __init__(self, verdict):
        super().__init__(anthropic_key="", gemini_key="")
        self.verdict = verdict
        self.calls: list[str] = []

    def judge(self, text, sender=""):
        self.calls.append(text)
        return self.verdict


class DictStore:
    def __init__(self):
        self.blocked: dict[str, str] = {}

    def blocked_by(self, h):
        return self.blocked.get(h)

    def block(self, h, source, reason=None):
        self.blocked[h] = source


def ist_ms(y, m, d, hh=12, mm=0, ss=0) -> int:
    return int(datetime(y, m, d, hh, mm, ss, tzinfo=IST).timestamp() * 1000)


class TestLabeledCorpus(unittest.TestCase):
    """The labeled messages supplied by the user; every one must be decided without any LLM."""

    def setUp(self):
        self.v = SmsVerifier(judge=NoJudge())

    def test_every_message_is_classified_correctly(self):
        for m in CORPUS:
            with self.subTest(id=m["id"]):
                res = self.v.classify_sms(m["text"], use_llm=True)
                self.assertEqual(res.accepted, m["is_transaction"], f"#{m['id']} reason={res.rejection_reason}")

    def test_extracted_fields_of_real_transactions(self):
        for m in CORPUS:
            exp = m["expected"]
            if not exp:
                continue
            with self.subTest(id=m["id"]):
                res = self.v.classify_sms(m["text"], received_at=ist_ms(2026, 10, 17, 14, 32, 5))
                self.assertEqual(res.txn_type, exp["type"])
                self.assertAlmostEqual(res.amount, exp["amount"], places=2)
                self.assertIn(exp["merchant"], res.merchant.lower())
                if "account_last4" in exp:
                    self.assertEqual(res.account_last4, exp["account_last4"])
                if "upi_ref" in exp:
                    self.assertEqual(res.upi_ref, exp["upi_ref"])
                if "kind" in exp:
                    self.assertEqual(res.kind, exp["kind"])
                if "date" in exp:
                    self.assertEqual(res.date, exp["date"])
                self.assertEqual(res.time, "14:32:05")

    def test_rejections_carry_a_meaningful_reason(self):
        expected = {1: "promotional_offer", 13: "plan_expiry_notice", 21: "statement_or_due_reminder",
                    25: "loan_or_card_offer", 23: "market_tips"}
        for m in CORPUS:
            if m["id"] in expected:
                with self.subTest(id=m["id"]):
                    self.assertEqual(self.v.classify_sms(m["text"]).rejection_reason, expected[m["id"]])


class TestLookAlikes(unittest.TestCase):
    """Formats beyond the sample, plus nasty ad/real near-twins."""

    ACCEPT = [
        ("Rs.450.00 spent on HDFC Bank Card x1234 at SWIGGY on 2026-10-14:12:30:11. Avl Lmt Rs 50,000.", "debit", 450.0),
        ("ICICI Bank Acct XX3210 debited for Rs 1,200.00 on 14-Oct-26; ZOMATO credited. UPI:412345678901.", "debit", 1200.0),
        ("INR 3,200.00 debited from A/c XX3210 on 10-Oct-26. Info: UPI-SWIGGY-429102. Avl Bal INR 12,000.", "debit", 3200.0),
        ("Your a/c no. XX1234 is credited by Rs.25,000.00 on 05-10-26 by NEFT from ACME CORP. Avl Bal Rs 80,000.", "credit", 25000.0),
        ("Thank you for using your Axis Bank Card ending 4321 for INR 1,299.00 at AMAZON on 12-OCT-26.", "debit", 1299.0),
        ("Cashback of Rs 5 has been credited to your Paytm wallet.", "credit", 5.0),
        ("Your Paytm Wallet has been credited with cashback Rs 12.", "credit", 12.0),
        ("Rs.150.00 withdrawn from A/c XX1234 at ATM on 10-10-26. Avl bal Rs 5,000.", "debit", 150.0),
        ("We have received your payment of Rs 499.00 for Netflix. Txn ID 123456789012.", "debit", 499.0),
        ("Your SIP of Rs 5000 in Axis Bluechip Fund is successful. Folio 123456.", "investment", 5000.0),
        ("Refund of Rs 750 for order #123 has been credited to your A/c XX1234 on 10-Oct-26.", "credit", 750.0),
        ("Rs 450.00 debited from A/c XX1234 on 14-Oct-26. Never share OTP, PIN or CVV with anyone. Avl Bal Rs 9,000", "debit", 450.0),
    ]
    REJECT = [
        "Get Rs 100 cashback credited to your wallet on your first order. Use code WELCOME. T&C",
        "Rs 500 will be debited from your A/c XX1234 on 5th Nov towards EMI. Maintain balance.",
        "Your OTP for txn of Rs 500.00 at AMAZON is 482910. Do not share with anyone.",
        "Txn of Rs 500 failed on card ending 1234 due to insufficient funds.",
        "Rahul has requested Rs 500 from you on Google Pay. Approve the payment request.",
        "Pre-approved loan of Rs 5,00,000 credited to your account in 10 minutes! Apply now http://x.in/abc",
        "Win Rs 1,00,000! Spin to win lucky draw. You have won a scratch card.",
        "Your credit card bill of Rs 12,345 is due on 25-Oct. Pay now to avoid late fee.",
        "Congratulations! You have received a pre-approved offer of Rs 50,000 on your card.",
        "Payment of Rs 5,000 received on your SBI Card XX19 on 14/10/26. Thank you.",
        "Your account balance is Rs 12,345.00 as on 14-Oct-26.",
        "Invest Rs 500 in SIP today and get 10% returns. Start now!",
        "Earn Rs 200 cashback when you pay your electricity bill via our app",
    ]

    def setUp(self):
        self.v = SmsVerifier(judge=NoJudge())

    def test_real_formats_are_accepted(self):
        for text, kind, amount in self.ACCEPT:
            with self.subTest(text=text[:50]):
                res = self.v.classify_sms(text)
                self.assertTrue(res.accepted, res.rejection_reason)
                self.assertEqual((res.txn_type, res.amount), (kind, amount))

    def test_look_alike_ads_and_notices_are_rejected(self):
        for text in self.REJECT:
            with self.subTest(text=text[:50]):
                self.assertFalse(self.v.classify_sms(text).accepted)

    def test_amount_never_comes_from_balance_phone_or_ref(self):
        res = self.v.classify_sms("Rs 40 debited from A/c XX1234. UPI Ref 412345678901. Avl Bal Rs 90,000. Call 9876543210")
        self.assertEqual(res.amount, 40.0)


class TestSenderGate(unittest.TestCase):
    def test_gate(self):
        self.assertEqual(sms_rules.sender_gate("+919876543210"), "personal_number_sender")
        self.assertEqual(sms_rules.sender_gate("9876543210"), "personal_number_sender")
        self.assertEqual(sms_rules.sender_gate("AD-JIOPAY-P"), "promotional_sender")
        self.assertIsNone(sms_rules.sender_gate("VM-HDFCBK-S"))
        self.assertIsNone(sms_rules.sender_gate("AX-SBIUPI"))
        self.assertIsNone(sms_rules.sender_gate("56767"))
        self.assertIsNone(sms_rules.sender_gate(""))

    def test_real_transaction_from_a_promotional_header_is_still_dropped(self):
        v = SmsVerifier(judge=NoJudge())
        text = "Rs 40 debited from A/c XX1234. Avl Bal Rs 90,000."
        self.assertTrue(v.classify_sms(text, sender="VM-HDFCBK-S").accepted)
        self.assertEqual(v.classify_sms(text, sender="VM-HDFCBK-P").rejection_reason, "promotional_sender")
        self.assertEqual(v.classify_sms(text, sender="+919876543210").rejection_reason, "personal_number_sender")

    def test_trusted_headers_raise_confidence(self):
        res = sms_rules.analyze("Cashback of Rs 5 has been credited to your Paytm wallet.", "VM-PAYTMB-S")
        self.assertEqual(res.confidence, "high")


class TestLlmGrayZone(unittest.TestCase):
    AMBIGUOUS = "Paid Rs 300 to Sunrise Cafe, thanks for visiting"

    def test_message_is_actually_ambiguous_for_the_rules(self):
        self.assertEqual(sms_rules.analyze(self.AMBIGUOUS).verdict, "ambiguous")

    def test_judge_can_confirm_a_transaction(self):
        judge = StubJudge(JudgeVerdict("debit", amount=300.0, merchant="Sunrise Cafe", reason="paid"))
        res = SmsVerifier(judge=judge).classify_sms(self.AMBIGUOUS)
        self.assertTrue(res.accepted)
        self.assertEqual((res.txn_type, res.amount, res.merchant, res.used_llm), ("debit", 300.0, "Sunrise Cafe", True))

    def test_judge_rejection_is_cached_so_the_llm_is_not_asked_twice(self):
        judge = StubJudge(JudgeVerdict("not_transaction", reason="offer"))
        v, store = SmsVerifier(judge=judge), DictStore()
        first = v.classify_sms(self.AMBIGUOUS, verdicts=store)
        second = v.classify_sms("Paid Rs 999 to Sunrise Cafe, thanks for visiting", verdicts=store)
        self.assertFalse(first.accepted)
        self.assertEqual(second.rejection_reason, "blocked_by_llm")
        self.assertEqual(len(judge.calls), 1)

    def test_no_provider_means_not_imported(self):
        res = SmsVerifier(judge=StubJudge(None)).classify_sms(self.AMBIGUOUS)
        self.assertEqual(res.rejection_reason, "ambiguous_unverified")

    def test_llm_can_be_disabled(self):
        res = SmsVerifier(judge=NoJudge()).classify_sms(self.AMBIGUOUS, use_llm=False)
        self.assertEqual(res.rejection_reason, "ambiguous_unverified")

    def test_user_blocked_template_wins_over_rules(self):
        good = "Rs 40 debited from A/c XX1234. Avl Bal Rs 90,000."
        store = DictStore()
        store.block(sms_rules.template_hash(good), "user")
        res = SmsVerifier(judge=NoJudge()).classify_sms("Rs 55 debited from A/c XX1234. Avl Bal Rs 80,000.", verdicts=store)
        self.assertEqual(res.rejection_reason, "blocked_by_user")


class TestJudgeSafety(unittest.TestCase):
    TEXT = "Paid Rs 300 to Sunrise Cafe"

    def test_valid_json_is_accepted(self):
        v = parse_and_validate('{"verdict":"debit","amount":300,"merchant":"Sunrise Cafe","reason":"x"}', self.TEXT)
        self.assertEqual((v.verdict, v.amount), ("debit", 300.0))

    def test_markdown_fences_are_tolerated(self):
        v = parse_and_validate('```json\n{"verdict":"not_transaction","amount":null}\n```', self.TEXT)
        self.assertEqual(v.verdict, "not_transaction")

    def test_hallucinated_amount_is_not_trusted(self):
        v = parse_and_validate('{"verdict":"debit","amount":9999,"merchant":"X"}', self.TEXT)
        self.assertEqual(v.verdict, "not_transaction")
        self.assertEqual(v.reason, "llm_amount_not_in_message")

    def test_garbage_and_unknown_verdicts_are_ignored(self):
        self.assertIsNone(parse_and_validate("sure! it is a payment", self.TEXT))
        self.assertIsNone(parse_and_validate('{"verdict":"maybe"}', self.TEXT))
        self.assertIsNone(parse_and_validate("[1,2]", self.TEXT))

    def test_prompt_is_masked_and_has_few_shot_examples(self):
        masked = sms_rules.mask_for_llm("Rs 40 debited from A/c XX1234 ref 412345678901 call 9876543210 http://x.in/a")
        prompt = build_user_prompt(masked)
        for secret in ("9876543210", "412345678901", "http://x.in", "1234"):
            self.assertNotIn(secret, masked)
        self.assertIn("plan expiry", prompt)
        self.assertIn("ANSWER:", prompt)

    def test_provider_failure_degrades_to_none(self):
        judge = SmsJudge(groq_key_override="", anthropic_key="k", gemini_key="g")
        with patch("src.parsers.sms_judge.requests.post", side_effect=RuntimeError("down")):
            self.assertIsNone(judge.judge("Paid Rs 300 to Sunrise Cafe"))

    def test_falls_through_to_next_provider(self):
        judge = SmsJudge(groq_key_override="", anthropic_key="k", gemini_key="g")
        good = '{"verdict":"debit","amount":300,"merchant":"Sunrise Cafe","reason":"x"}'
        with patch.object(judge, "_call_anthropic", side_effect=RuntimeError("quota")), \
                patch.object(judge, "_call_gemini", return_value=good):
            v = judge.judge("Paid Rs 300 to Sunrise Cafe")
        self.assertEqual((v.verdict, v.provider), ("debit", "gemini"))


class TestNotificationPathStillWorks(unittest.TestCase):
    def test_credited_cashback_is_not_an_ad_but_offers_are(self):
        v = SmsVerifier(judge=NoJudge())
        self.assertFalse(v.is_promotional_or_ad("Cashback of Rs 5 has been credited to your Paytm wallet.")[0])
        self.assertTrue(v.is_promotional_or_ad("Get 10% cashback up to Rs.50 on your first load. T&C")[0])
        self.assertTrue(v.is_promotional_or_ad("Your plan has expired on 08-Oct-26. Recharge now with Rs 799")[0])


class TestBulkImportEndToEnd(IsolationTestCase):
    HEADERS = {"Authorization": "Bearer iso_test_token"}
    SENDER = "VM-HDFCBK-S"

    def setUp(self):
        super().setUp()
        patcher = patch("src.api.sms_verifier.judge", NoJudge())
        patcher.start()
        self.addCleanup(patcher.stop)

    def _msgs(self):
        out = []
        for i, m in enumerate(CORPUS):
            out.append({"sender": self.SENDER, "body": m["text"], "received_at": ist_ms(2026, 10, 17, 9, i)})
        return out

    def _import(self, messages):
        res = self.client.post("/api/sms/bulk", json={"messages": messages, "user_id": "default_user"}, headers=self.HEADERS)
        self.assertEqual(res.status_code, 200, res.text)
        return res.json()

    def _user_headers(self):
        return {"Authorization": "Bearer " + create_access_token({"sub": "default_user", "email": "o@example.com"})}

    def test_only_real_transactions_are_imported_with_reasons(self):
        out = self._import(self._msgs())
        real = sum(m["is_transaction"] for m in CORPUS)
        self.assertEqual((out["total"], out["imported"], out["ignored"]), (len(CORPUS), real, len(CORPUS) - real))
        self.assertEqual(sum(out["reasons"].values()), len(CORPUS) - real)
        self.assertIn("promotional_offer", out["reasons"])
        with self.Session() as s:
            merchants = {t.merchant.lower() for t in s.scalars(select(Transaction)).all()}
        self.assertTrue(any("anthropic" in m for m in merchants))
        self.assertTrue(any("jio" in m for m in merchants))

    def test_every_imported_row_has_a_time_and_is_returned_with_it(self):
        out = self._import(self._msgs())
        self.assertEqual(len(out["items"]), sum(m["is_transaction"] for m in CORPUS))
        self.assertTrue(all(i["time"] and len(i["time"]) == 5 for i in out["items"]))

        listing = self.client.get("/api/transactions?limit=50", headers=self._user_headers()).json()["items"]
        self.assertEqual(len(listing), sum(m["is_transaction"] for m in CORPUS))
        self.assertTrue(all(i["time"] for i in listing))
        self.assertTrue(all(i["datetime"].endswith(i["time"]) for i in listing))

    def test_not_a_transaction_deletes_and_blocks_future_imports(self):
        msgs = [m for m in self._msgs() if "Anthropic" in m["body"]]
        self._import(msgs)
        row = self.client.get("/api/transactions", headers=self._user_headers()).json()["items"][0]

        res = self.client.post(f"/api/transactions/{row['id']}/not-a-transaction", headers=self._user_headers())
        self.assertEqual(res.status_code, 200)
        self.assertTrue(res.json()["template_blocked"])
        self.assertEqual(self.client.get("/api/transactions", headers=self._user_headers()).json()["total"], 0)

        again = self._import(msgs)
        self.assertEqual((again["imported"], again["reasons"]), (0, {"blocked_by_user": 1}))
        with self.Session() as s:
            self.assertEqual(len(s.scalars(select(SmsBlockedTemplate)).all()), 1)

    def test_cannot_mark_someone_elses_row(self):
        self._import(self._msgs())
        with self.Session() as s:
            s.add(Transaction(user_id="local|b@example.com", date="2026-10-01", amount=5, type="debit", merchant="X",
                              category="Other", source="sms", sources="sms", dedup_hash="other-users-row"))
            s.commit()
            other_id = s.scalar(select(Transaction.id).where(Transaction.dedup_hash == "other-users-row"))
        res = self.client.post(
            f"/api/transactions/{other_id}/not-a-transaction",
            headers={"Authorization": "Bearer " + create_access_token({"sub": "local|a@example.com", "email": "a@example.com"})},
        )
        self.assertEqual(res.status_code, 404)

    def test_clear_sms_imports_only_touches_own_sms_rows(self):
        self._import(self._msgs())
        with self.Session() as s:
            s.add(Transaction(user_id="default_user", date="2026-10-01", amount=7, type="debit", merchant="Manual",
                              category="Other", source="manual", sources="manual", dedup_hash="manual-row"))
            s.commit()
        res = self.client.delete("/api/transactions/imported/sms", headers=self._user_headers())
        self.assertEqual(res.json()["removed"], sum(m["is_transaction"] for m in CORPUS))
        remaining = self.client.get("/api/transactions", headers=self._user_headers()).json()["items"]
        self.assertEqual([r["merchant"] for r in remaining], ["Manual"])

    def test_llm_calls_per_import_are_capped(self):
        judge = StubJudge(JudgeVerdict("not_transaction", reason="offer"))
        msgs = [{"sender": self.SENDER, "body": f"Paid Rs {i + 10} to Cafe{'x' * i}{'abc'[i % 3]} thanks", "received_at": ist_ms(2026, 10, 5)}
                for i in range(25)]
        with patch("src.api.sms_verifier.judge", judge):
            out = self._import(msgs)
        self.assertLessEqual(len(judge.calls), 10)
        self.assertEqual(out["imported"], 0)


class TestTimeDisplay(IsolationTestCase):
    def _headers(self):
        return {"Authorization": "Bearer " + create_access_token({"sub": "local|a@example.com", "email": "a@example.com"})}

    def _row(self, merchant, **kw):
        with self.Session() as s:
            s.add(Transaction(user_id="local|a@example.com", amount=10, type="debit", merchant=merchant,
                              category="Other", source="x", sources="x", dedup_hash=merchant, **kw))
            s.commit()

    def test_notification_timestamp_is_stored_and_shown_in_ist(self):
        # Notification times are stored in Indian time (20:30 UTC on the 16th arrives as 02:00 on the 17th)
        self._row(merchant="Notif", date="2026-10-17T02:00:00")
        item = self.client.get("/api/transactions", headers=self._headers()).json()["items"][0]
        self.assertEqual((item["display_date"], item["time"]), ("2026-10-17", "02:00"))

    def test_sms_uses_stored_time_and_date_only_rows_have_none(self):
        self._row(merchant="Sms", date="2026-10-17", txn_time="14:32:05")
        self._row(merchant="Statement", date="2026-10-17")
        items = {i["merchant"]: i for i in self.client.get("/api/transactions", headers=self._headers()).json()["items"]}
        self.assertEqual(items["Sms"]["time"], "14:32")
        self.assertEqual(items["Sms"]["datetime"], "2026-10-17 14:32")
        self.assertIsNone(items["Statement"]["time"])

    def test_overview_recent_transactions_include_time(self):
        self._row(merchant="Sms", date="2026-10-17", txn_time="14:32:05")
        recent = self.client.get("/api/analytics/overview", headers=self._headers()).json()["recent_transactions"]
        self.assertEqual(recent[0]["time"], "14:32")


class TestVerdictStore(IsolationTestCase):
    def test_user_blocks_are_private_but_llm_blocks_are_shared(self):
        with self.Session() as s:
            a, b = SqlVerdictStore(s, "user-a"), SqlVerdictStore(s, "user-b")
            a.block("h-user", "user")
            a.block("h-llm", "llm")
            s.commit()
            self.assertEqual(a.blocked_by("h-user"), "user")
            self.assertIsNone(b.blocked_by("h-user"))
            self.assertEqual(b.blocked_by("h-llm"), "llm")

    def test_same_template_blocked_twice_in_one_batch_is_safe(self):
        with self.Session() as s:
            store = SqlVerdictStore(s, "user-a")
            store.block("dup", "user")
            store.block("dup", "user")
            s.commit()
            self.assertEqual(len(s.scalars(select(SmsBlockedTemplate)).all()), 1)


if __name__ == "__main__":
    unittest.main()
