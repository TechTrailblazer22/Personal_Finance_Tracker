"""Unit tests for multi-channel Notifier (ntfy.sh, Telegram, Desktop)."""

from __future__ import annotations

from unittest.mock import MagicMock, patch
import pytest

from src.models import TransactionRecord
from src.notifier import Notifier


@pytest.fixture
def sample_debit() -> TransactionRecord:
    return TransactionRecord(
        date="2026-10-11",
        amount=450.0,
        currency="INR",
        type="debit",
        merchant="Swiggy",
        account_last4="1234",
        category="Food & Dining",
        confidence="high",
    )


@pytest.fixture
def large_debit() -> TransactionRecord:
    return TransactionRecord(
        date="2026-10-11",
        amount=8500.0,
        currency="INR",
        type="debit",
        merchant="Apple Store",
        account_last4="5678",
        category="Electronics",
        confidence="high",
    )


@pytest.fixture
def sample_credit() -> TransactionRecord:
    return TransactionRecord(
        date="2026-10-11",
        amount=25000.0,
        currency="INR",
        type="credit",
        merchant="Acme Corp Salary",
        account_last4="9012",
        category="Income",
        confidence="high",
    )


def test_notifier_initialization():
    """Verify Notifier loads default configuration and topics correctly."""
    notifier = Notifier()
    assert notifier.ntfy_topic is not None
    assert notifier.ntfy_server == "https://ntfy.sh"
    assert notifier.large_threshold == 5000.0


@patch("requests.post")
def test_send_ntfy_notification_success(mock_post):
    """Verify ntfy.sh HTTP POST payload, headers, and topic mapping."""
    mock_resp = MagicMock()
    mock_resp.status_code = 200
    mock_post.return_value = mock_resp

    notifier = Notifier()
    notifier.ntfy_enabled = True
    notifier.ntfy_topic = "test_topic_123"

    success = notifier.send_ntfy_notification(
        title="Test Alert",
        message="Test message body",
        priority="high",
        tags=["warning", "moneybag"],
    )

    assert success is True
    mock_post.assert_called_once()
    call_args, call_kwargs = mock_post.call_args

    assert call_args[0] == "https://ntfy.sh/test_topic_123"
    assert call_kwargs["headers"]["Title"] == "Test Alert"
    assert call_kwargs["headers"]["Priority"] == "high"
    assert call_kwargs["headers"]["Tags"] == "warning,moneybag"
    assert "Click" in call_kwargs["headers"]


@patch("requests.post")
def test_send_ntfy_disabled(mock_post):
    """Verify no network request is made when ntfy is disabled."""
    notifier = Notifier()
    notifier.ntfy_enabled = False

    success = notifier.send_ntfy_notification("Title", "Message")
    assert success is False
    mock_post.assert_not_called()


@patch("requests.post")
def test_send_telegram_notification(mock_post):
    """Verify Telegram message dispatch and keyboard formatting."""
    mock_resp = MagicMock()
    mock_resp.status_code = 200
    mock_post.return_value = mock_resp

    notifier = Notifier()
    notifier.telegram_enabled = True
    notifier.telegram_token = "mock_bot_token"
    notifier.telegram_chat_id = "mock_chat_id"

    success = notifier.send_telegram_notification("<b>Test Alert</b>")
    assert success is True
    mock_post.assert_called_once()
    _, kwargs = mock_post.call_args
    assert "mock_bot_token" in _[0]
    assert kwargs["json"]["chat_id"] == "mock_chat_id"
    assert "<b>Test Alert</b>" in kwargs["json"]["text"]


@patch.object(Notifier, "send_ntfy_notification")
@patch.object(Notifier, "send_telegram_notification")
@patch.object(Notifier, "send_desktop_notification")
def test_notify_transaction_normal(mock_desk, mock_tg, mock_ntfy, sample_debit):
    """Verify normal debit alert priority and tag selection."""
    notifier = Notifier()
    notifier.notify_transaction(sample_debit, is_merged=False, source_name="Google Pay")

    mock_ntfy.assert_called_once()
    _, kwargs = mock_ntfy.call_args
    assert kwargs["priority"] == "default"
    assert "credit_card" in kwargs["tags"]
    assert "450.00" in kwargs["title"]
    assert "Swiggy" in kwargs["message"]


@patch.object(Notifier, "send_ntfy_notification")
@patch.object(Notifier, "send_telegram_notification")
@patch.object(Notifier, "send_desktop_notification")
def test_notify_transaction_large(mock_desk, mock_tg, mock_ntfy, large_debit):
    """Verify transactions exceeding threshold trigger high priority and warning tags."""
    notifier = Notifier()
    notifier.notify_transaction(large_debit, is_merged=False, source_name="PhonePe")

    mock_ntfy.assert_called_once()
    _, kwargs = mock_ntfy.call_args
    assert kwargs["priority"] == "high"
    assert "warning" in kwargs["tags"]
    assert "Large Expense Alert" in kwargs["title"]
    assert "8,500.00" in kwargs["title"]


@patch.object(Notifier, "send_ntfy_notification")
@patch.object(Notifier, "send_telegram_notification")
@patch.object(Notifier, "send_desktop_notification")
def test_notify_transaction_merged(mock_desk, mock_tg, mock_ntfy, sample_debit):
    """Verify cross-source merged deductions display verification badge."""
    notifier = Notifier()
    notifier.notify_transaction(sample_debit, is_merged=True, source_name="GPay + Gmail")

    mock_ntfy.assert_called_once()
    _, kwargs = mock_ntfy.call_args
    assert "repeat" in kwargs["tags"]
    assert "white_check_mark" in kwargs["tags"]
    assert "Merged & Verified" in kwargs["title"]


@patch.object(Notifier, "send_ntfy_notification")
@patch.object(Notifier, "send_telegram_notification")
@patch.object(Notifier, "send_desktop_notification")
def test_notify_transaction_credit(mock_desk, mock_tg, mock_ntfy, sample_credit):
    """Verify incoming credit/income triggers credit tags."""
    notifier = Notifier()
    notifier.notify_transaction(sample_credit, is_merged=False, source_name="HDFC Bank")

    mock_ntfy.assert_called_once()
    _, kwargs = mock_ntfy.call_args
    assert "money_with_wings" in kwargs["tags"]
    assert "Income Received" in kwargs["title"]


@patch.object(Notifier, "send_ntfy_notification")
@patch.object(Notifier, "send_telegram_notification")
@patch.object(Notifier, "send_desktop_notification")
def test_notify_budget_warning(mock_desk, mock_tg, mock_ntfy):
    """Verify budget overruns trigger urgent alerts."""
    notifier = Notifier()
    notifier.notify_budget_warning(current_spending=12000.0, limit=10000.0, period="Daily")

    mock_ntfy.assert_called_once()
    _, kwargs = mock_ntfy.call_args
    assert kwargs["priority"] == "urgent"
    assert "rotating_light" in kwargs["tags"]
    assert "Budget Alert" in kwargs["title"]


@patch.object(Notifier, "send_ntfy_notification")
def test_privacy_guarantee_no_raw_bodies_leaked(mock_ntfy, sample_debit):
    """Verify privacy rule: Only structured financial attributes are sent, never raw bodies."""
    notifier = Notifier()
    notifier.notify_transaction(sample_debit, is_merged=False, source_name="Google Pay")

    _, kwargs = mock_ntfy.call_args
    message = kwargs["message"]

    # Verify extracted fields are present
    assert "450.00" in message
    assert "Swiggy" in message
    assert "Food & Dining" in message

    # Verify no raw sensitive data or OTP indicators appear
    assert "OTP" not in message
    assert "password" not in message
    assert "cvv" not in message
