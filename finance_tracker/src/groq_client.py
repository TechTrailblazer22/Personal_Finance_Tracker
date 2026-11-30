"""Groq Cloud (OpenAI-compatible chat completions) as the app's hosted LLM.

Set GROQ_API_KEY to turn it on. GROQ_MODEL picks the model (default openai/gpt-oss-20b).
When it is on, every LLM feature (SMS judge, notification / email fallback, AI Assistant, weekly summary)
uses it; with no key they use Ollama exactly as before.

Only text the caller passes in is sent. Callers that handle SMS, email or notifications mask it first
(see sms_rules.mask_for_llm). The key is read on every call, never logged, and never part of an error message.

A rate limit (429 / 413) or an unreachable service puts Groq to rest for a short while for the whole process:
every feature skips it instantly (groq_cooling_down) instead of each waiting out its own timeout.
"""

from __future__ import annotations

import logging
import os
import threading
import time
from typing import Optional

import requests

logger = logging.getLogger("finance_tracker.groq")

GROQ_URL = os.getenv("GROQ_BASE_URL", "https://api.groq.com/openai/v1").rstrip("/")
DEFAULT_GROQ_MODEL = "openai/gpt-oss-20b"

DEFAULT_REST_SECONDS = 30
MAX_REST_SECONDS = 120

_rest_lock = threading.Lock()
_down_until = 0.0


class GroqResting(requests.ConnectionError):
    """Raised instead of calling Groq while it is resting after a rate limit or an outage."""


def groq_key() -> str:
    return os.getenv("GROQ_API_KEY", "").strip()


def groq_enabled() -> bool:
    return bool(groq_key())


def groq_model() -> str:
    return os.getenv("GROQ_MODEL", "").strip() or DEFAULT_GROQ_MODEL


def groq_cooling_down() -> bool:
    return time.monotonic() < _down_until


def rest_groq(seconds: float = DEFAULT_REST_SECONDS) -> None:
    """Stop calling Groq for [seconds] (never shortening a rest already in progress)."""
    global _down_until
    seconds = max(1.0, min(float(seconds), MAX_REST_SECONDS))
    with _rest_lock:
        _down_until = max(_down_until, time.monotonic() + seconds)


def reset_rest() -> None:
    global _down_until
    with _rest_lock:
        _down_until = 0.0


def _retry_after(resp: requests.Response) -> float:
    try:
        return float(resp.headers.get("retry-after", ""))
    except (TypeError, ValueError):
        return DEFAULT_REST_SECONDS


def _takes_reasoning_effort(model: str) -> bool:
    # Only the reasoning families accept the setting; for others it would cost a rejected request first
    return any(tag in model.lower() for tag in ("gpt-oss", "qwen3"))


def groq_complete(
    prompt: str,
    *,
    system: Optional[str] = None,
    json_mode: bool = False,
    timeout: float = 20,
    max_tokens: int = 2048,
    model: Optional[str] = None,
    api_key: Optional[str] = None,
) -> Optional[str]:
    """Ask the model and return its answer text, or None when it gave none.

    Raises requests exceptions for network trouble and HTTP errors (so callers can fall back); GroqResting
    (a ConnectionError) while it is resting after a rate limit or an outage.
    The default model is a reasoning model: its thinking is kept out of the answer, and the budget in
    [max_tokens] covers thinking plus answer, so it is generous.
    """
    if groq_cooling_down():
        raise GroqResting("Groq is resting after a rate limit or an outage")

    chosen = model or groq_model()
    messages = []
    if system:
        messages.append({"role": "system", "content": system})
    messages.append({"role": "user", "content": prompt})

    body: dict = {
        "model": chosen,
        "messages": messages,
        "temperature": 0,
        "max_completion_tokens": max_tokens,
    }
    if _takes_reasoning_effort(chosen):
        body["reasoning_effort"] = "low"  # classification and extraction do not need long deliberation
    if json_mode:
        body["response_format"] = {"type": "json_object"}

    headers = {"Authorization": f"Bearer {api_key or groq_key()}", "Content-Type": "application/json"}
    url = f"{GROQ_URL}/chat/completions"

    try:
        resp = requests.post(url, headers=headers, json=body, timeout=timeout)
        if resp.status_code == 400 and ("reasoning_effort" in body or "response_format" in body):
            # A model that does not take one of the optional settings: ask again with only the essentials
            body.pop("reasoning_effort", None)
            body.pop("response_format", None)
            resp = requests.post(url, headers=headers, json=body, timeout=timeout)
    except (requests.ConnectionError, requests.Timeout):
        rest_groq()
        raise
    if resp.status_code in (413, 429):
        rest_groq(_retry_after(resp))
    resp.raise_for_status()

    choices = resp.json().get("choices") or []
    if not choices:
        return None
    text = (choices[0].get("message") or {}).get("content")
    return text.strip() if isinstance(text, str) and text.strip() else None
