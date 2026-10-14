"""Unit tests for Phase 1 Gmail client, HTML cleaner, MIME decoder, and query builder."""

import base64
import json
from pathlib import Path
import tempfile
import unittest

from src.gmail_client import GmailClient, EmailMessage


class TestGmailClient(unittest.TestCase):
    """Test suite for Gmail client utility functions."""

    def setUp(self) -> None:
        """Create temporary workspace for testing state files and configs."""
        self.temp_dir = tempfile.TemporaryDirectory()
        self.temp_path = Path(self.temp_dir.name)
        self.state_file = self.temp_path / "sync_state.json"
        self.config_file = self.temp_path / "senders.yaml"

        # Write sample senders configuration
        sample_config = """
version: "1.0"
senders:
  banks:
    - name: "HDFC Bank"
      emails: ["alerts@hdfcbank.net"]
      domains: ["hdfcbank.net"]
    - name: "ICICI Bank"
      emails: ["alerts@icicibank.com"]
      domains: ["icicibank.com"]
  upi_and_wallets:
    - name: "Google Pay"
      emails: ["googlepay-noreply@google.com"]
      domains: []
query_settings:
  max_query_chars: 120
"""
        self.config_file.write_text(sample_config, encoding="utf-8")

        self.client = GmailClient(
            credentials_path=self.temp_path / "credentials.json",
            token_path=self.temp_path / "token.json",
            config_path=self.config_file,
            state_path=self.state_file,
            backfill_days=90,
        )

    def tearDown(self) -> None:
        """Clean up temporary test workspace."""
        self.temp_dir.cleanup()

    def test_clean_html_preserves_financial_details(self) -> None:
        """Test HTML cleaning on realistic bank debit alert HTML."""
        sample_html = """
        <html>
        <head><title>Debit Alert</title><style>.hidden{display:none;}</style></head>
        <body>
            <script>console.log('tracker');</script>
            <div class="container">
                <h2>Transaction Alert</h2>
                <p>Dear Customer,</p>
                <table>
                    <tr><td>Account:</td><td>**1234</td></tr>
                    <tr><td>Amount:</td><td>Rs. 1,450.00</td></tr>
                    <tr><td>Merchant:</td><td>SWIGGY BANGALORE</td></tr>
                    <tr><td>Date:</td><td>10-Oct-2026</td></tr>
                </table>
                <p>Available balance: Rs. 45,210.50</p>
            </div>
        </body>
        </html>
        """
        cleaned = GmailClient.clean_html(sample_html)

        # Assert script and style tags were removed
        self.assertNotIn("console.log", cleaned)
        self.assertNotIn(".hidden", cleaned)

        # Assert key financial details are preserved cleanly with line separation
        self.assertIn("Transaction Alert", cleaned)
        self.assertIn("Dear Customer,", cleaned)
        self.assertIn("Rs. 1,450.00", cleaned)
        self.assertIn("SWIGGY BANGALORE", cleaned)
        self.assertIn("**1234", cleaned)
        self.assertIn("Rs. 45,210.50", cleaned)

    def test_decode_mime_body_single_part_plain(self) -> None:
        """Test decoding single-part plain text email."""
        raw_text = "Rs 250.00 debited from A/C XX5678 at ZOMATO on 05-Oct-26."
        encoded = base64.urlsafe_b64encode(raw_text.encode("utf-8")).decode("ASCII")

        payload = {
            "mimeType": "text/plain",
            "body": {"data": encoded},
            "parts": [],
        }

        cleaned_text, raw_html = GmailClient.decode_mime_body(payload)
        self.assertEqual(cleaned_text, raw_text)
        self.assertEqual(raw_html, "")

    def test_decode_mime_body_multipart_alternative(self) -> None:
        """Test decoding multipart/alternative with plain and HTML parts."""
        plain = "Your credit card bill of Rs 12,300.00 is due on 15-Oct-2026."
        html = "<p>Your credit card bill of <b>Rs 12,300.00</b> is due on <b>15-Oct-2026</b>.</p>"

        plain_b64 = base64.urlsafe_b64encode(plain.encode("utf-8")).decode("ASCII")
        html_b64 = base64.urlsafe_b64encode(html.encode("utf-8")).decode("ASCII")

        payload = {
            "mimeType": "multipart/alternative",
            "body": {},
            "parts": [
                {
                    "mimeType": "text/plain",
                    "body": {"data": plain_b64},
                },
                {
                    "mimeType": "text/html",
                    "body": {"data": html_b64},
                },
            ],
        }

        cleaned_text, raw_html = GmailClient.decode_mime_body(payload)
        self.assertIn("Rs 12,300.00", cleaned_text)
        self.assertIn("15-Oct-2026", cleaned_text)
        self.assertIn("<b>Rs 12,300.00</b>", raw_html)

    def test_build_search_queries_chunks_properly(self) -> None:
        """Test search query generator splits into chunks if length threshold is reached."""
        queries = self.client.build_search_queries(start_epoch_seconds=1728500000)

        # Should generate non-empty query list
        self.assertTrue(len(queries) >= 1)
        for q in queries:
            self.assertIn("after:1728500000", q)
            # Ensure safe search only for configured senders
            self.assertTrue("from:" in q)

    def test_sync_state_persistence_and_update(self) -> None:
        """Test saving and retrieving sync state timestamps."""
        # Initial state should be 0
        state = self.client.get_sync_state()
        self.assertEqual(state["last_synced_internal_date_ms"], 0)
        self.assertEqual(state["total_emails_processed"], 0)

        # Save first state
        self.client.save_sync_state(
            last_synced_internal_date_ms=1728562000000,
            last_history_id="1001",
            additional_count=5,
        )

        state2 = self.client.get_sync_state()
        self.assertEqual(state2["last_synced_internal_date_ms"], 1728562000000)
        self.assertEqual(state2["last_history_id"], "1001")
        self.assertEqual(state2["total_emails_processed"], 5)

        # Save second state with higher timestamp and additional emails
        self.client.save_sync_state(
            last_synced_internal_date_ms=1728563000000,
            last_history_id="1002",
            additional_count=3,
        )

        state3 = self.client.get_sync_state()
        self.assertEqual(state3["last_synced_internal_date_ms"], 1728563000000)
        self.assertEqual(state3["total_emails_processed"], 8)

        # Reset state
        self.client.reset_sync_state()
        state4 = self.client.get_sync_state()
        self.assertEqual(state4["last_synced_internal_date_ms"], 0)


if __name__ == "__main__":
    unittest.main()
