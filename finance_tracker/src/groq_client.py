"""Groq Cloud (OpenAI-compatible chat completions) as the app's hosted LLM.

Set GROQ_API_KEY to turn it on. GROQ_MODEL picks the model (default openai/gpt-oss-safeguard-20b).
When it is on, every LLM feature (SMS judge, notification / email fallback, AI Assistant, weekly summary)
uses it; with no key they use Ollama exactly as before.

Only text the caller passes in is sent. Callers that handle SMS mask it first (see sms_rules.mask_for_llm).
The key is read on every call, never logged, and never part of an error message.
"""

from __future__ import annotations

import logging
import os
from typing import Optional

import requests

logger = logging.getLogger("finance_tracker.groq")

GROQ_URL = os.getenv("GROQ_BASE_URL", "https://api.groq.com/openai/v1").rstrip("/")
DEFAULT_GROQ_MODEL = "openai/gpt-oss-safeguard-20b"


def groq_key() -> str:
    return os.getenv("GROQ_API_KEY", "").strip()


def groq_enabled() -> bool:
    return bool(groq_key())


def groq_model() -> str:
    return os.getenv("GROQ_MODEL", "").strip() or DEFAULT_GROQ_MODEL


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

    Raises requests exceptions for network trouble and HTTP errors (so callers can fall back).
    The model is a reasoning model: its thinking is kept out of the answer, and the budget in
    [max_tokens] covers thinking plus answer, so it is generous.
    """
    messages = []
    if system:
        messages.append({"role": "system", "content": system})
    messages.append({"role": "user", "content": prompt})

    body: dict = {
        "model": model or groq_model(),
        "messages": messages,
        "temperature": 0,
        "max_completion_tokens": max_tokens,
        "reasoning_effort": "low",  # classification and extraction do not need long deliberation
    }
    if json_mode:
        body["response_format"] = {"type": "json_object"}

    headers = {"Authorization": f"Bearer {api_key or groq_key()}", "Content-Type": "application/json"}
    url = f"{GROQ_URL}/chat/completions"

    resp = requests.post(url, headers=headers, json=body, timeout=timeout)
    if resp.status_code == 400 and ("reasoning_effort" in body or "response_format" in body):
        # A model that does not take one of the optional settings: ask again with only the essentials
        body.pop("reasoning_effort", None)
        body.pop("response_format", None)
        resp = requests.post(url, headers=headers, json=body, timeout=timeout)
    resp.raise_for_status()

    choices = resp.json().get("choices") or []
    if not choices:
        return None
    text = (choices[0].get("message") or {}).get("content")
    return text.strip() if isinstance(text, str) and text.strip() else None
