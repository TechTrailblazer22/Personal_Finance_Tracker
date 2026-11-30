"""Sending email (password reset links).

Pick ONE provider by setting its credentials:

  BREVO_API_KEY    Brevo (ex-Sendinblue) HTTP API. Free tier, sends to any address from a verified sender
                   (no domain needed). Works on hosts that block SMTP, such as Render's free plan.
  RESEND_API_KEY   Resend HTTP API. Needs a verified sending domain to reach anyone but yourself.
  SMTP_HOST        Plain SMTP (SMTP_PORT, SMTP_USER, SMTP_PASSWORD, SMTP_STARTTLS=true|false).
                   Many hosts, including Render's free plan, block outbound SMTP.

  MAIL_FROM        "Finance Tracker <you@example.com>" (the address must be verified with the provider).

Nothing here ever raises into a request: sending returns True/False and logs the reason (never the key,
the recipient's full address, or the message body, which contains a secret link).
"""

from __future__ import annotations

import email.utils
import logging
import os
import smtplib
from email.message import EmailMessage
from typing import Optional

import requests

logger = logging.getLogger("finance_tracker.mailer")


def _mask(address: str) -> str:
    name, _, domain = address.partition("@")
    return f"{name[:1]}***@{domain}"


def provider() -> Optional[str]:
    """Which provider is configured, or None."""
    if not os.getenv("MAIL_FROM", "").strip():
        return None
    if os.getenv("BREVO_API_KEY", "").strip():
        return "brevo"
    if os.getenv("RESEND_API_KEY", "").strip():
        return "resend"
    if os.getenv("SMTP_HOST", "").strip():
        return "smtp"
    return None


def is_configured() -> bool:
    return provider() is not None


def send_email(to: str, subject: str, text: str, html: Optional[str] = None) -> bool:
    """Send one message. True when the provider accepted it."""
    which = provider()
    if which is None:
        logger.warning("Email not sent to %s: no mail provider is configured", _mask(to))
        return False

    sender = os.getenv("MAIL_FROM", "").strip()
    try:
        if which == "brevo":
            name, addr = email.utils.parseaddr(sender)
            resp = requests.post(
                "https://api.brevo.com/v3/smtp/email",
                headers={"api-key": os.getenv("BREVO_API_KEY", "").strip(), "accept": "application/json"},
                json={
                    "sender": {"name": name or "Finance Tracker", "email": addr},
                    "to": [{"email": to}],
                    "subject": subject,
                    "textContent": text,
                    **({"htmlContent": html} if html else {}),
                },
                timeout=15,
            )
            resp.raise_for_status()
        elif which == "resend":
            resp = requests.post(
                "https://api.resend.com/emails",
                headers={"Authorization": f"Bearer {os.getenv('RESEND_API_KEY', '').strip()}"},
                json={"from": sender, "to": [to], "subject": subject, "text": text, **({"html": html} if html else {})},
                timeout=15,
            )
            resp.raise_for_status()
        else:
            msg = EmailMessage()
            msg["From"], msg["To"], msg["Subject"] = sender, to, subject
            msg.set_content(text)
            if html:
                msg.add_alternative(html, subtype="html")
            host = os.getenv("SMTP_HOST", "").strip()
            port = int(os.getenv("SMTP_PORT", "587") or 587)
            with smtplib.SMTP(host, port, timeout=15) as smtp:
                if os.getenv("SMTP_STARTTLS", "true").lower() != "false":
                    smtp.starttls()
                user = os.getenv("SMTP_USER", "").strip()
                if user:
                    smtp.login(user, os.getenv("SMTP_PASSWORD", ""))
                smtp.send_message(msg)
        logger.info("Email sent via %s to %s", which, _mask(to))
        return True
    except requests.HTTPError as e:
        status = e.response.status_code if e.response is not None else "?"
        logger.error("Email via %s to %s failed: HTTP %s", which, _mask(to), status)
    except Exception as e:  # network, auth, bad config: the caller decides what the user is told
        logger.error("Email via %s to %s failed: %s", which, _mask(to), type(e).__name__)
    return False
