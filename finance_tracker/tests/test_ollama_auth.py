import os
from unittest.mock import MagicMock, patch

from src.llm_fallback import OllamaFallbackParser, ollama_headers
from src.parsers.sms_judge import SmsJudge


def test_no_header_without_a_key():
    with patch.dict(os.environ, {"OLLAMA_API_KEY": ""}):
        assert ollama_headers() == {}


def test_key_becomes_a_bearer_header():
    with patch.dict(os.environ, {"OLLAMA_API_KEY": " k-123 "}):
        assert ollama_headers() == {"Authorization": "Bearer k-123"}


def test_every_ollama_call_carries_the_key():
    ok = MagicMock(status_code=200)
    ok.json.return_value = {"response": "{}", "models": []}
    ok.raise_for_status = lambda: None
    with patch.dict(os.environ, {"OLLAMA_API_KEY": "k-123", "GROQ_API_KEY": ""}), \
            patch("src.llm_fallback.requests.get", return_value=ok) as get, \
            patch("src.parsers.sms_judge.requests.post", return_value=ok) as post:
        OllamaFallbackParser().is_available()
        SmsJudge()._call_ollama("x")
    assert get.call_args.kwargs["headers"] == {"Authorization": "Bearer k-123"}
    assert post.call_args.kwargs["headers"] == {"Authorization": "Bearer k-123"}
