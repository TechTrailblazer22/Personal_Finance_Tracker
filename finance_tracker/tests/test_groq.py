import json
import os
from unittest.mock import MagicMock, patch

import pytest
import requests

from src import groq_client
from src.llm_fallback import OllamaFallbackParser
from src.parsers.sms_judge import SmsJudge


@pytest.fixture(autouse=True)
def _groq_awake():
    # A rate-limit test must not leave Groq resting for the tests that follow
    groq_client.reset_rest()
    yield
    groq_client.reset_rest()


def _resp(status=200, content='{"verdict":"debit","amount":799.0,"merchant":"Jio","reason":"receipt"}'):
    r = MagicMock(status_code=status)
    r.json.return_value = {"choices": [{"message": {"content": content}}]}
    r.raise_for_status.side_effect = None if status < 400 else requests.HTTPError(f"HTTP {status}")
    return r


def test_disabled_without_a_key():
    with patch.dict(os.environ, {"GROQ_API_KEY": ""}):
        assert not groq_client.groq_enabled()


def test_request_shape_and_default_model():
    with patch.dict(os.environ, {"GROQ_API_KEY": "gk-secret", "GROQ_MODEL": ""}), \
            patch("src.groq_client.requests.post", return_value=_resp()) as post:
        out = groq_client.groq_complete("hi", system="rules", json_mode=True)
    assert out and "debit" in out
    call = post.call_args
    assert call.args[0] == "https://api.groq.com/openai/v1/chat/completions"
    assert call.kwargs["headers"]["Authorization"] == "Bearer gk-secret"
    body = call.kwargs["json"]
    assert body["model"] == "openai/gpt-oss-20b" and body["reasoning_effort"] == "low"
    assert body["messages"] == [{"role": "system", "content": "rules"}, {"role": "user", "content": "hi"}]
    assert body["response_format"] == {"type": "json_object"} and body["temperature"] == 0


def test_a_rejected_optional_setting_is_retried_without_it():
    with patch.dict(os.environ, {"GROQ_API_KEY": "k"}), \
            patch("src.groq_client.requests.post", side_effect=[_resp(400), _resp(200, "ok")]) as post:
        assert groq_client.groq_complete("hi", json_mode=True) == "ok"
    second = post.call_args_list[1].kwargs["json"]
    assert "reasoning_effort" not in second and "response_format" not in second


def test_errors_raise_and_never_contain_the_key():
    with patch.dict(os.environ, {"GROQ_API_KEY": "gk-secret"}), \
            patch("src.groq_client.requests.post", return_value=_resp(401)):
        try:
            groq_client.groq_complete("hi")
            raise AssertionError("should raise")
        except requests.HTTPError as e:
            assert "gk-secret" not in str(e)


def test_judge_prefers_groq_and_validates_the_amount():
    text = "Recharge Successful ! Plan Name : 799.0 Jio Number : 98 Transaction ID : 1"
    judge = SmsJudge(groq_key_override="k", anthropic_key="", gemini_key="")
    with patch("src.parsers.sms_judge.groq_complete", return_value=_resp().json()["choices"][0]["message"]["content"]) as g, \
            patch.object(SmsJudge, "_call_ollama", side_effect=AssertionError("ollama must not be asked")):
        verdict = judge.judge(text)
    assert verdict and verdict.provider == "groq" and verdict.amount == 799.0
    assert g.call_args.kwargs["api_key"] == "k"
    assert g.call_args.kwargs["max_tokens"] <= 500  # the free tier counts the requested budget


def test_a_made_up_amount_from_groq_is_rejected():
    judge = SmsJudge(groq_key_override="k", anthropic_key="", gemini_key="")
    lie = json.dumps({"verdict": "debit", "amount": 5000.0, "merchant": "X", "reason": "r"})
    with patch("src.parsers.sms_judge.groq_complete", return_value=lie), \
            patch.object(SmsJudge, "_call_ollama", return_value=None):
        v = judge.judge("Something about Rs 100 happened")
    assert v is None or v.verdict == "not_transaction"


def test_a_failing_groq_falls_back_to_the_next_provider():
    judge = SmsJudge(groq_key_override="k", anthropic_key="", gemini_key="")
    ok = json.dumps({"verdict": "not_transaction", "reason": "offer"})
    with patch("src.parsers.sms_judge.groq_complete", side_effect=requests.ConnectionError("down")), \
            patch.object(SmsJudge, "_call_ollama", return_value=ok):
        v = judge.judge("Win Rs 500 now")
    assert v and v.provider == "ollama"


def test_generate_uses_groq_when_configured_else_ollama():
    with patch.dict(os.environ, {"GROQ_API_KEY": "k"}), \
            patch("src.llm_fallback.groq_complete", return_value="SELECT 1") as g, \
            patch("src.llm_fallback.requests.post", side_effect=AssertionError("no ollama")):
        p = OllamaFallbackParser()
        assert p.is_available() and p.provider_name == "groq"
        assert p.generate("q") == "SELECT 1"
    assert g.called
    ollama = MagicMock(status_code=200)
    ollama.json.return_value = {"response": " hi "}
    with patch.dict(os.environ, {"GROQ_API_KEY": ""}), patch("src.llm_fallback.requests.post", return_value=ollama):
        p = OllamaFallbackParser()
        assert p.provider_name == "ollama" and p.generate("q") == "hi"


def test_groq_prompt_fits_the_free_tier_budget():
    from src.parsers.sms_judge import SYSTEM_PROMPT, build_user_prompt
    prompt = build_user_prompt("Recharge Successful ! Plan Name : 799.0", "VM-JIO", compact=True)
    # ~4 characters per token; leave room for a 500-token answer inside 2,000 tokens a minute
    assert (len(SYSTEM_PROMPT) + len(prompt)) / 4 < 1200
    assert len(build_user_prompt("x", compact=False)) > len(prompt)


def test_a_rate_limited_groq_rests_and_the_next_provider_answers():
    judge = SmsJudge(groq_key_override="k", anthropic_key="", gemini_key="")
    limited = requests.HTTPError("429", response=MagicMock(status_code=429))
    ok = json.dumps({"verdict": "not_transaction", "reason": "offer"})
    with patch("src.parsers.sms_judge.groq_complete", side_effect=limited) as g, \
            patch.object(SmsJudge, "_call_ollama", return_value=ok):
        assert judge.judge("Win Rs 500 now").provider == "ollama"
        judge.judge("Win Rs 600 now")
    assert g.call_count == 1  # not asked again during the rest period
