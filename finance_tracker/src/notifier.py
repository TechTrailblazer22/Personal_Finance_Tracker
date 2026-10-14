"""Multi-channel notification engine for personal finance alerts.

Provides push alerts directly to:
1. Android Phones via ntfy.sh (100% free, open-source, zero-signup required).
2. Telegram Bot (optional free alerts to your Telegram account).
3. Native Windows Desktop Toasts (via PowerShell & plyer).

PRIVACY GUARANTEE:
Only structured, extracted fields (amount, merchant, category, type) are ever sent.
Raw email bodies, notification texts, and OTPs are NEVER included in alert payloads.
"""

from __future__ import annotations

import argparse
import logging
import os
from pathlib import Path
import subprocess
import sys
from typing import TYPE_CHECKING, Any, Optional

from dotenv import load_dotenv
import requests
import yaml

if TYPE_CHECKING:
    from src.models import TransactionRecord

load_dotenv()
logger = logging.getLogger("finance_tracker.notifier")


class Notifier:
    """Dispatches financial alerts via ntfy.sh, Telegram, and Windows Desktop toasts."""

    def __init__(self, config_path: Optional[str] = None) -> None:
        """Initialize notification settings from YAML configuration and environment variables."""
        self.config_path = config_path or str(
            Path(__file__).resolve().parent.parent / "config" / "alerts.yaml"
        )
        self.config = self._load_config()

        # Channel: ntfy.sh
        ntfy_cfg = self.config.get("channels", {}).get("ntfy", {})
        self.ntfy_enabled = (
            os.getenv("NTFY_ENABLED", str(ntfy_cfg.get("enabled", "true"))).lower()
            in ("1", "true", "yes")
        )
        self.ntfy_server = (
            os.getenv("NTFY_SERVER_URL")
            or ntfy_cfg.get("server_url", "https://ntfy.sh")
        ).rstrip("/")
        self.ntfy_topic = (
            os.getenv("NTFY_TOPIC")
            or ntfy_cfg.get("default_topic", "finance_tracker_alerts")
        ).strip()
        self.dashboard_url = (
            os.getenv("DASHBOARD_URL")
            or ntfy_cfg.get("click_action_url", "http://192.168.1.2:8501")
        ).strip()

        # Channel: Telegram
        tg_cfg = self.config.get("channels", {}).get("telegram", {})
        self.telegram_enabled = (
            os.getenv("TELEGRAM_ENABLED", str(tg_cfg.get("enabled", "true"))).lower()
            in ("1", "true", "yes")
        )
        self.telegram_token = os.getenv("TELEGRAM_BOT_TOKEN")
        self.telegram_chat_id = os.getenv("TELEGRAM_CHAT_ID")

        # Channel: Desktop
        desk_cfg = self.config.get("channels", {}).get("desktop", {})
        self.enable_desktop = (
            os.getenv("ENABLE_DESKTOP_NOTIFICATIONS", str(desk_cfg.get("enabled", "true"))).lower()
            in ("1", "true", "yes")
        )

        # Rules & Thresholds
        rules_cfg = self.config.get("rules", {})
        self.large_threshold = float(
            os.getenv(
                "LARGE_TRANSACTION_THRESHOLD",
                str(rules_cfg.get("large_transaction_threshold", 5000.0)),
            )
        )
        self.daily_budget_limit = float(rules_cfg.get("daily_spending_limit", 10000.0))
        self.notify_merges = bool(rules_cfg.get("notify_merges", True))

    def _load_config(self) -> dict[str, Any]:
        """Safely load YAML configuration."""
        path = Path(self.config_path)
        if not path.exists():
            logger.debug("Alerts configuration file not found at %s. Using default settings.", path)
            return {}
        try:
            with open(path, "r", encoding="utf-8") as f:
                return yaml.safe_load(f) or {}
        except Exception as e:
            logger.warning("Failed to parse alerts.yaml: %s. Using defaults.", e)
            return {}

    # =========================================================================
    # Channel 1: ntfy.sh (Native Push Alerts to Phone)
    # =========================================================================

    def send_ntfy_notification(
        self,
        title: str,
        message: str,
        priority: str = "default",
        tags: Optional[list[str]] = None,
        click_url: Optional[str] = None,
    ) -> bool:
        """Send native push notification to phone via ntfy.sh.

        Args:
            title: Header title of the alert.
            message: Body text.
            priority: 'urgent' (5), 'high' (4), 'default' (3), 'low' (2), 'min' (1).
            tags: Emojis or tags (e.g. ['warning', 'moneybag', 'credit_card']).
            click_url: URL opened when the phone notification is tapped.

        Returns:
            True if delivered to ntfy server, False otherwise.
        """
        if not self.ntfy_enabled or not self.ntfy_topic:
            return False

        # Ensure HTTP header compatibility (RFC 7230 requires Latin-1)
        safe_title = title.replace("₹", "Rs. ").encode("latin-1", "ignore").decode("latin-1").strip()

        url = f"{self.ntfy_server}/{self.ntfy_topic}"
        headers: dict[str, str] = {
            "Title": safe_title,
            "Priority": priority,
        }

        if tags:
            headers["Tags"] = ",".join(tags)

        target_url = click_url or self.dashboard_url
        if target_url:
            headers["Click"] = target_url
            headers["Actions"] = f"view, Open Dashboard, {target_url}"

        try:
            resp = requests.post(
                url,
                data=message.encode("utf-8"),
                headers=headers,
                timeout=8,
            )
            if resp.status_code == 200:
                logger.info("ntfy.sh push alert delivered to topic '%s': %s", self.ntfy_topic, title)
                return True
            else:
                logger.warning("ntfy.sh HTTP %d error: %s", resp.status_code, resp.text)
                return False
        except Exception as err:
            logger.error("Failed to post ntfy.sh alert: %s", err)
            return False

    # =========================================================================
    # Channel 2: Telegram Bot
    # =========================================================================

    def send_telegram_notification(self, message: str, button_url: Optional[str] = None) -> bool:
        """Send alert message via Telegram Bot API."""
        if not self.telegram_enabled or not self.telegram_token or not self.telegram_chat_id:
            return False

        try:
            url = f"https://api.telegram.org/bot{self.telegram_token}/sendMessage"
            payload: dict[str, Any] = {
                "chat_id": self.telegram_chat_id,
                "text": message,
                "parse_mode": "HTML",
            }
            target_url = button_url or self.dashboard_url
            if target_url:
                payload["reply_markup"] = {
                    "inline_keyboard": [
                        [{"text": "📊 Open Finance Dashboard", "url": target_url}]
                    ]
                }

            resp = requests.post(url, json=payload, timeout=8)
            if resp.status_code == 200:
                logger.info("Telegram notification delivered successfully.")
                return True
            else:
                logger.warning("Telegram API error (%d): %s", resp.status_code, resp.text)
                return False
        except Exception as e:
            logger.error("Failed to send Telegram message: %s", e)
            return False

    # =========================================================================
    # Channel 3: Desktop Notifications
    # =========================================================================

    def send_desktop_notification(self, title: str, message: str) -> bool:
        """Send native desktop notification on PC."""
        if not self.enable_desktop:
            return False

        # Windows PowerShell Toast
        if sys.platform == "win32":
            script_path = Path(__file__).resolve().parent.parent / "scripts" / "notify.ps1"
            if script_path.exists():
                try:
                    subprocess.run(
                        [
                            "powershell",
                            "-NoProfile",
                            "-ExecutionPolicy",
                            "Bypass",
                            "-File",
                            str(script_path),
                            "-Title",
                            title,
                            "-Message",
                            message,
                        ],
                        capture_output=True,
                        timeout=5,
                    )
                    return True
                except Exception as e:
                    logger.debug("Windows toast script failed (%s), trying plyer...", e)

        # Fallback: plyer
        try:
            from plyer import notification
            notification.notify(
                title=title,
                message=message,
                app_name="Personal Finance Tracker",
                timeout=8,
            )
            return True
        except Exception as err:
            logger.debug("plyer notification failed: %s", err)
            return False

    # =========================================================================
    # Unified Multi-Channel Alert Triggers
    # =========================================================================

    def notify_transaction(
        self,
        record: TransactionRecord,
        is_merged: bool = False,
        source_name: str = "Android Push",
    ) -> None:
        """Send multi-channel alerts for a captured financial transaction.

        Flags high-value outflows and multi-source deductions with custom badges.
        """
        acc_str = f" [**{record.account_last4}]" if record.account_last4 else ""
        type_str = record.type.upper()
        amount_fmt = f"₹{record.amount:,.2f}"
        is_large = record.amount >= self.large_threshold

        # 1. Determine Title, Priority, and Tags
        if is_merged:
            title = f"🔄 Merged & Verified: {amount_fmt}"
            priority = "default"
            tags = ["repeat", "white_check_mark", "credit_card"]
            body = (
                f"Paid {amount_fmt} to {record.merchant}{acc_str}\n"
                f"Category: {record.category}\n"
                f"Source: Confirmed by both Push Notification and Email"
            )
        elif record.type == "credit":
            if is_large:
                title = f"💰 Large Income Received: +{amount_fmt}"
                priority = "high"
                tags = ["money_with_wings", "heavy_dollar_sign", "tada"]
            else:
                title = f"💰 Money Received: +{amount_fmt}"
                priority = "default"
                tags = ["money_with_wings", "inbox_tray"]
            body = (
                f"Credited {amount_fmt} from {record.merchant}{acc_str}\n"
                f"Category: {record.category} | Source: {source_name}"
            )
        elif is_large:
            title = f"🚨 Large Expense Alert: {amount_fmt}"
            priority = "high"
            tags = ["warning", "moneybag", "rotating_light"]
            body = (
                f"High-value {type_str.lower()} detected!\n"
                f"Paid {amount_fmt} to {record.merchant}{acc_str}\n"
                f"Category: {record.category} | Source: {source_name}"
            )
        else:
            title = f"💳 Payment Alert: {amount_fmt}"
            priority = "default"
            tags = ["credit_card", "outbox_tray"]
            body = (
                f"Paid {amount_fmt} to {record.merchant}{acc_str}\n"
                f"Category: {record.category} | Source: {source_name}"
            )

        # 2. Dispatch to ntfy.sh (Phone Push)
        self.send_ntfy_notification(
            title=title,
            message=body,
            priority=priority,
            tags=tags,
        )

        # 3. Dispatch to Telegram (if enabled)
        tg_text = (
            f"<b>💳 Finance Alert: {type_str}</b>\n\n"
            f"<b>Amount:</b> Rs. {record.amount:,.2f}\n"
            f"<b>Merchant:</b> {record.merchant}{acc_str}\n"
            f"<b>Category:</b> {record.category}\n"
            f"<b>Type:</b> {type_str}\n"
            f"<b>Source:</b> {source_name}\n"
            f"<b>Date:</b> {record.date}\n"
        )
        if is_merged:
            tg_text += "\n<i>✅ Cross-source deduplication verified.</i>"
        if is_large:
            tg_text += "\n<b>⚠️ Exceeds large transaction threshold.</b>"

        self.send_telegram_notification(tg_text)

        # 4. Dispatch Desktop Notification
        desktop_title = f"Finance Alert: {type_str} Rs. {record.amount:,.2f}"
        desktop_msg = f"{record.merchant}{acc_str} | Category: {record.category}"
        self.send_desktop_notification(desktop_title, desktop_msg)

    def notify_sync_summary(self, new_count: int, total_amount: float) -> None:
        """Send alert when background Gmail sync ingests new records."""
        if new_count <= 0:
            return

        title = f"Finance Tracker: {new_count} New Transaction(s)"
        msg = f"Synced {new_count} new transaction(s) totaling Rs. {total_amount:,.2f}."

        self.send_ntfy_notification(
            title=title,
            message=msg,
            priority="default",
            tags=["envelope_with_arrow", "chart_with_upwards_trend"],
        )

        tg_text = (
            f"<b>⚡ Gmail Sync Completed</b>\n\n"
            f"<b>New Records:</b> {new_count}\n"
            f"<b>Total Volume:</b> Rs. {total_amount:,.2f}\n"
        )
        self.send_telegram_notification(tg_text)
        self.send_desktop_notification(title, msg)

    def notify_budget_warning(self, current_spending: float, limit: float, period: str = "Daily") -> None:
        """Alert user when spending exceeds threshold limit."""
        title = f"⚠️ {period} Budget Alert: ₹{current_spending:,.2f}"
        msg = f"Your {period.lower()} spending has reached ₹{current_spending:,.2f}, exceeding your limit of ₹{limit:,.2f}."

        self.send_ntfy_notification(
            title=title,
            message=msg,
            priority="urgent",
            tags=["rotating_light", "warning", "bar_chart"],
        )

        tg_text = (
            f"<b>🚨 {period} Budget Limit Exceeded!</b>\n\n"
            f"<b>Current Spending:</b> ₹{current_spending:,.2f}\n"
            f"<b>Budget Limit:</b> ₹{limit:,.2f}\n"
            f"<b>Overspend:</b> +₹{current_spending - limit:,.2f}\n"
        )
        self.send_telegram_notification(tg_text)
        self.send_desktop_notification(title, msg)

    def send_test_alert(self) -> dict[str, bool]:
        """Send a test alert across all channels to verify phone connectivity."""
        logger.info("Dispatching test alert to ntfy.sh and configured channels...")

        ntfy_ok = self.send_ntfy_notification(
            title="🎉 Finance Tracker Connected!",
            message=(
                f"Your phone is now connected to Finance Tracker.\n"
                f"Topic: {self.ntfy_topic}\n"
                f"Tap to open your live finance dashboard."
            ),
            priority="high",
            tags=["white_check_mark", "tada", "moneybag"],
        )

        tg_ok = self.send_telegram_notification(
            "<b>🎉 Finance Tracker Connected!</b>\n\n"
            "This is a test notification verifying that phone alerts are working properly."
        )

        desktop_ok = self.send_desktop_notification(
            "Finance Tracker Alert System",
            "Test notification dispatched successfully."
        )

        return {
            "ntfy": ntfy_ok,
            "telegram": tg_ok,
            "desktop": desktop_ok,
        }


def main() -> None:
    """CLI utility to test phone and desktop alert delivery."""
    if hasattr(sys.stdout, "reconfigure"):
        try:
            sys.stdout.reconfigure(encoding="utf-8", errors="replace")
        except Exception:
            pass

    parser = argparse.ArgumentParser(description="Finance Tracker Alert Dispatcher")
    parser.add_argument("--test", action="store_true", help="Send a test notification to phone")
    parser.add_argument("--topic", type=str, help="Override ntfy topic name")
    args = parser.parse_args()

    logging.basicConfig(level=logging.INFO, format="%(asctime)s [%(levelname)s] %(message)s")

    notifier = Notifier()
    if args.topic:
        notifier.ntfy_topic = args.topic

    if args.test:
        print("\n" + "=" * 60)
        print("🚀 Sending Test Alert to Phone and Desktop...")
        print(f"ntfy.sh Server: {notifier.ntfy_server}")
        print(f"ntfy.sh Topic:  {notifier.ntfy_topic}")
        print(f"Dashboard URL:  {notifier.dashboard_url}")
        print("=" * 60)

        results = notifier.send_test_alert()
        print(f"\nResults:")
        print(f"  • ntfy.sh (Phone Push):  {'✅ SUCCESS' if results['ntfy'] else '❌ FAILED (Check internet or topic)'}")
        print(f"  • Telegram:              {'✅ SUCCESS' if results['telegram'] else '⚪ SKIPPED (Not configured)'}")
        print(f"  • Desktop Toast:         {'✅ SUCCESS' if results['desktop'] else '⚪ SKIPPED'}")
        print("\nTip: Install the 'ntfy' app on your Android phone and subscribe to:")
        print(f"     👉 {notifier.ntfy_topic}\n")


if __name__ == "__main__":
    main()
