"""Gmail OAuth connection, querying, and email fetching module.

This module handles:
1. Google OAuth 2.0 authentication with automatic token refresh (read-only scope).
2. Targeted querying restricted exclusively to financial senders defined in config/senders.yaml.
3. 90-day backfill on initial run and incremental syncing tracking internalDate thereafter.
4. MIME body decoding (plain text and HTML) with BeautifulSoup cleaning.
5. Robust error handling, rate limiting with exponential backoff, and state persistence.
"""

from __future__ import annotations

import argparse
import base64
from dataclasses import asdict, dataclass
from datetime import datetime, timezone, timedelta
from email.utils import parseaddr
import json
import logging
import os
from pathlib import Path
import re
import sys
import time
from typing import Any, Optional

from bs4 import BeautifulSoup
from dotenv import load_dotenv
import yaml

# Google API Client imports
from google.auth.transport.requests import Request
from google.oauth2.credentials import Credentials
from google_auth_oauthlib.flow import InstalledAppFlow
from googleapiclient.discovery import Resource, build
from googleapiclient.errors import HttpError

# Load environment variables if present
load_dotenv()

# Logger setup
logger = logging.getLogger("finance_tracker.gmail_client")

# Strict read-only scope for financial safety
SCOPES: list[str] = ["https://www.googleapis.com/auth/gmail.readonly"]


@dataclass
class EmailMessage:
    """Standardized representation of a fetched financial email message."""

    id: str
    thread_id: str
    internal_date_ms: int
    date_iso: str
    sender_name: str
    sender_email: str
    recipient: str
    subject: str
    snippet: str
    body_text: str
    body_html: str

    def to_dict(self) -> dict[str, Any]:
        """Convert message to dictionary."""
        return asdict(self)


class GmailConnectionError(RuntimeError):
    """Gmail is not connected (or the connection needs the owner to sign in again)."""


class GmailClient:
    """Manages Gmail authentication, query building, and email fetching."""

    def __init__(
        self,
        credentials_path: Optional[str | Path] = None,
        token_path: Optional[str | Path] = None,
        config_path: Optional[str | Path] = None,
        state_path: Optional[str | Path] = None,
        backfill_days: Optional[int] = None,
        interactive: bool = True,
    ) -> None:
        """Initialize Gmail client configuration and paths.

        Args:
            credentials_path: Path to OAuth client secrets credentials.json.
            token_path: Path to cached OAuth token.json.
            config_path: Path to senders.yaml configuration file.
            state_path: Path to sync state tracking file (data/sync_state.json).
            backfill_days: Days of historical emails to fetch on first run.
            interactive: When False (the web API), a missing or unrefreshable token raises
                GmailConnectionError instead of opening a browser sign-in on the server.
        """
        self.interactive = interactive
        self.project_root = Path(__file__).resolve().parent.parent

        self.credentials_path = Path(
            credentials_path
            or os.getenv("GMAIL_CREDENTIALS_PATH")
            or self.project_root / "credentials.json"
        )
        self.token_path = Path(
            token_path
            or os.getenv("GMAIL_TOKEN_PATH")
            or self.project_root / "token.json"
        )
        self.config_path = Path(
            config_path
            or os.getenv("SENDERS_CONFIG_PATH")
            or self.project_root / "config" / "senders.yaml"
        )
        self.state_path = Path(
            state_path
            or os.getenv("SYNC_STATE_PATH")
            or self.project_root / "data" / "sync_state.json"
        )

        env_backfill = os.getenv("BACKFILL_DAYS")
        self.backfill_days = int(
            backfill_days if backfill_days is not None else (env_backfill or 90)
        )

        self._service: Optional[Resource] = None

    def is_connected(self) -> bool:
        """True when a saved token exists that can be used or refreshed without any sign-in.

        Offline check only: it never contacts Google and never starts a sign-in flow.
        """
        if not self.token_path.exists():
            return False
        try:
            creds = Credentials.from_authorized_user_file(str(self.token_path), SCOPES)
        except Exception:
            return False
        return bool(creds.valid or creds.refresh_token)

    def authenticate(self) -> Resource:
        """Authenticate via OAuth 2.0 with automatic token refresh.

        Returns:
            Google API Client Resource for Gmail v1.

        Raises:
            FileNotFoundError: If credentials.json is missing when token needs creation.
            RuntimeError: If authentication or authorization fails.
        """
        if self._service:
            return self._service

        creds: Optional[Credentials] = None

        # 1. Load existing token if available
        if self.token_path.exists():
            try:
                logger.info("Loading cached OAuth token from %s", self.token_path)
                creds = Credentials.from_authorized_user_file(
                    str(self.token_path), SCOPES
                )
            except Exception as e:
                logger.warning("Failed to load existing token (%s). Re-authenticating...", e)
                creds = None

        # 2. Refresh or trigger initial OAuth flow
        if not creds or not creds.valid:
            if creds and creds.expired and creds.refresh_token:
                logger.info("OAuth token expired; attempting automatic refresh...")
                try:
                    creds.refresh(Request())
                    logger.info("OAuth token successfully refreshed.")
                except Exception as e:
                    logger.warning("Token refresh failed: %s. Initiating full OAuth consent flow...", e)
                    creds = None

            if not creds:
                if not self.interactive:
                    raise GmailConnectionError(
                        "Gmail is not connected, or its connection has expired and needs the owner to sign in again."
                    )
                if not self.credentials_path.exists():
                    msg = (
                        f"OAuth credentials file not found at: '{self.credentials_path}'.\n"
                        "Please download OAuth client ID credentials (Desktop app) from "
                        "Google Cloud Console and save it as 'credentials.json'."
                    )
                    logger.error(msg)
                    raise FileNotFoundError(msg)

                logger.info(
                    "Starting local OAuth consent flow using credentials from %s...",
                    self.credentials_path,
                )
                flow = InstalledAppFlow.from_client_secrets_file(
                    str(self.credentials_path), SCOPES
                )
                # Run local webserver on an available port
                creds = flow.run_local_server(
                    port=0,
                    authorization_prompt_message=(
                        "Please visit this URL in your browser to authorize Gmail read access: {url}"
                    ),
                    success_message=(
                        "Authentication complete! You may close this tab and return to the terminal."
                    ),
                    open_browser=True,
                )

            # 3. Save new/refreshed token
            self.token_path.parent.mkdir(parents=True, exist_ok=True)
            with open(self.token_path, "w", encoding="utf-8") as token_file:
                token_file.write(creds.to_json())
            logger.info("Saved refreshed OAuth token to %s", self.token_path)

        self._service = build("gmail", "v1", credentials=creds, cache_discovery=False)
        return self._service

    def load_senders_config(self) -> dict[str, Any]:
        """Load and validate the sender whitelist from config/senders.yaml.

        Returns:
            Dictionary containing senders configuration.

        Raises:
            FileNotFoundError: If the configuration file is missing.
        """
        if not self.config_path.exists():
            raise FileNotFoundError(f"Senders configuration not found at: '{self.config_path}'")

        with open(self.config_path, "r", encoding="utf-8") as f:
            data = yaml.safe_load(f) or {}

        return data

    def build_search_queries(self, start_epoch_seconds: int) -> list[str]:
        """Construct safe Gmail search queries filtered strictly to financial senders.

        Gmail search queries have length limits (~1000 chars). If many senders are
        configured, queries are partitioned into safe chunks, all tagged with
        the `after:{epoch}` filter.

        Args:
            start_epoch_seconds: Earliest email timestamp in seconds to fetch.

        Returns:
            List of Gmail search query strings.
        """
        config = self.load_senders_config()
        senders_dict = config.get("senders", {})
        query_settings = config.get("query_settings", {})
        max_query_chars = int(query_settings.get("max_query_chars", 850))

        # Collect unique domains and specific emails
        domains: set[str] = set()
        emails: set[str] = set()

        for group, institutions in senders_dict.items():
            if not isinstance(institutions, list):
                continue
            for inst in institutions:
                if not isinstance(inst, dict):
                    continue
                for domain in inst.get("domains", []):
                    cleaned_dom = domain.strip().lower()
                    if cleaned_dom:
                        domains.add(cleaned_dom)
                for email in inst.get("emails", []):
                    cleaned_email = email.strip().lower()
                    if cleaned_email:
                        emails.add(cleaned_email)

        # Build individual sender filter terms
        filter_terms: list[str] = []
        for domain in sorted(domains):
            filter_terms.append(f"from:{domain}")
        for email in sorted(emails):
            # Only add specific email if domain isn't already covered
            domain_part = email.split("@")[-1] if "@" in email else ""
            if domain_part not in domains:
                filter_terms.append(f"from:{email}")

        if not filter_terms:
            logger.warning("No financial sender filters defined in %s", self.config_path)
            return []

        # Partition filter terms into chunks under max_query_chars
        after_clause = f"after:{start_epoch_seconds}"
        queries: list[str] = []
        current_terms: list[str] = []

        for term in filter_terms:
            tentative_terms = current_terms + [term]
            tentative_query = f"({' OR '.join(tentative_terms)}) {after_clause}"
            if len(tentative_query) > max_query_chars and current_terms:
                # Flush current chunk
                queries.append(f"({' OR '.join(current_terms)}) {after_clause}")
                current_terms = [term]
            else:
                current_terms.append(term)

        if current_terms:
            queries.append(f"({' OR '.join(current_terms)}) {after_clause}")

        logger.debug(
            "Constructed %d Gmail search query chunk(s) covering %d sender criteria",
            len(queries),
            len(filter_terms),
        )
        return queries

    def get_sync_state(self) -> dict[str, Any]:
        """Load sync state from disk.

        Returns:
            Dictionary containing state keys like last_synced_internal_date_ms.
        """
        if self.state_path.exists():
            try:
                with open(self.state_path, "r", encoding="utf-8") as f:
                    return json.load(f)
            except Exception as e:
                logger.warning("Failed to read sync state file (%s), initializing clean state", e)

        return {
            "last_synced_internal_date_ms": 0,
            "last_history_id": None,
            "last_sync_iso": None,
            "total_emails_processed": 0,
        }

    def save_sync_state(
        self,
        last_synced_internal_date_ms: int,
        last_history_id: Optional[str] = None,
        additional_count: int = 0,
    ) -> None:
        """Persist updated sync state to disk atomically.

        Args:
            last_synced_internal_date_ms: Highest internalDate ms timestamp processed.
            last_history_id: Latest historyId observed.
            additional_count: Count of new emails processed in this sync cycle.
        """
        current_state = self.get_sync_state()
        new_max_date = max(
            current_state.get("last_synced_internal_date_ms", 0),
            last_synced_internal_date_ms,
        )
        total_count = current_state.get("total_emails_processed", 0) + additional_count

        state = {
            "last_synced_internal_date_ms": new_max_date,
            "last_history_id": last_history_id or current_state.get("last_history_id"),
            "last_sync_iso": datetime.now(timezone.utc).isoformat(),
            "total_emails_processed": total_count,
        }

        self.state_path.parent.mkdir(parents=True, exist_ok=True)
        temp_file = self.state_path.with_suffix(".tmp")
        with open(temp_file, "w", encoding="utf-8") as f:
            json.dump(state, f, indent=2)
        temp_file.replace(self.state_path)

        logger.info(
            "Sync state saved: last_internal_date=%d (%s), total_processed=%d",
            new_max_date,
            datetime.fromtimestamp(new_max_date / 1000, tz=timezone.utc).isoformat()
            if new_max_date
            else "N/A",
            total_count,
        )

    def reset_sync_state(self) -> None:
        """Reset sync state file to force a full backfill on next run."""
        if self.state_path.exists():
            self.state_path.unlink()
            logger.info("Sync state cleared at %s", self.state_path)

    @staticmethod
    def clean_html(html_content: str) -> str:
        """Convert HTML body into clean, structured plain text using BeautifulSoup.

        Preserves tabular data, line breaks, and list structures essential for
        financial receipts and debit notifications.

        Args:
            html_content: Raw HTML string.

        Returns:
            Normalized plain text.
        """
        if not html_content or not html_content.strip():
            return ""

        soup = BeautifulSoup(html_content, "html.parser")

        # 1. Remove non-content elements
        for element in soup(["script", "style", "head", "meta", "noscript", "link", "svg", "button"]):
            element.decompose()

        # 2. Insert line breaks before and after block elements to prevent sentence merging
        block_tags = ["p", "div", "tr", "br", "li", "h1", "h2", "h3", "h4", "h5", "h6", "hr", "table"]
        for tag_name in block_tags:
            for tag in soup.find_all(tag_name):
                tag.insert_before("\n")
                tag.insert_after("\n")

        # 3. Extract text
        raw_text = soup.get_text(separator=" ")

        # 4. Clean up whitespace: collapse horizontal whitespace, reduce multiple blank lines
        lines = []
        for line in raw_text.splitlines():
            cleaned_line = re.sub(r"[ \t]+", " ", line).strip()
            if cleaned_line:
                lines.append(cleaned_line)

        return "\n".join(lines)

    @classmethod
    def decode_mime_body(cls, payload: dict[str, Any]) -> tuple[str, str]:
        """Recursively decode MIME body parts into plain text and HTML.

        Args:
            payload: Gmail message payload dictionary.

        Returns:
            Tuple of (cleaned_plain_text, raw_html).
        """
        plain_parts: list[str] = []
        html_parts: list[str] = []

        def _walk_parts(part: dict[str, Any]) -> None:
            mime_type = part.get("mimeType", "").lower()
            body = part.get("body", {})
            data_b64 = body.get("data")

            if data_b64:
                try:
                    raw_bytes = base64.urlsafe_b64decode(data_b64.encode("ASCII"))
                    # Try utf-8 first, fallback to latin-1
                    try:
                        decoded_text = raw_bytes.decode("utf-8")
                    except UnicodeDecodeError:
                        decoded_text = raw_bytes.decode("latin-1", errors="replace")

                    if mime_type == "text/plain":
                        plain_parts.append(decoded_text)
                    elif mime_type == "text/html":
                        html_parts.append(decoded_text)
                except Exception as err:
                    logger.warning("Error decoding base64 body part (mime=%s): %s", mime_type, err)

            # Recurse through multipart children
            for subpart in part.get("parts", []):
                _walk_parts(subpart)

        _walk_parts(payload)

        raw_plain = "\n".join(plain_parts).strip()
        raw_html = "\n".join(html_parts).strip()

        # If plain text is empty or sparse but HTML exists, clean the HTML
        if raw_plain and not raw_html:
            cleaned_text = raw_plain
        elif raw_html and not raw_plain:
            cleaned_text = cls.clean_html(raw_html)
        elif raw_html and raw_plain:
            # Prefer plain text if it contains substantial content, else clean HTML
            cleaned_text = raw_plain if len(raw_plain) > 80 else cls.clean_html(raw_html)
        else:
            cleaned_text = ""

        # Normalize whitespace in cleaned text
        cleaned_text = re.sub(r"\n{3,}", "\n\n", cleaned_text).strip()

        return cleaned_text, raw_html

    def _execute_with_retry(self, request_call: Any, max_retries: int = 5) -> Any:
        """Execute a Google API request with exponential backoff on transient errors.

        Args:
            request_call: Prepared Google API request with .execute().
            max_retries: Maximum number of retry attempts.

        Returns:
            Result of request execution.

        Raises:
            HttpError: If API call fails repeatedly.
        """
        delay = 1.0
        for attempt in range(max_retries):
            try:
                return request_call.execute()
            except HttpError as err:
                status = err.resp.status
                if status in (429, 500, 502, 503, 504) and attempt < max_retries - 1:
                    logger.warning(
                        "Transient HTTP %d error encountered. Retrying in %.1fs (attempt %d/%d)...",
                        status,
                        delay,
                        attempt + 1,
                        max_retries,
                    )
                    time.sleep(delay)
                    delay *= 2
                else:
                    logger.error("Gmail API request failed with HTTP %d: %s", status, err)
                    raise
            except Exception as e:
                if attempt < max_retries - 1:
                    logger.warning(
                        "Unexpected network error (%s). Retrying in %.1fs...", e, delay
                    )
                    time.sleep(delay)
                    delay *= 2
                else:
                    raise

    def fetch_emails(
        self,
        max_results: Optional[int] = None,
        dry_run: bool = False,
    ) -> list[EmailMessage]:
        """Fetch financial emails from Gmail according to sync state and sender whitelist.

        On first run, backfills the last N days (default 90). On subsequent runs,
        fetches only emails newer than the last recorded internalDate.

        Args:
            max_results: Optional cap on number of messages to retrieve.
            dry_run: If True, emails are fetched and returned without updating sync state.

        Returns:
            List of parsed EmailMessage objects sorted chronologically.
        """
        service = self.authenticate()
        state = self.get_sync_state()
        last_synced_ms = state.get("last_synced_internal_date_ms", 0)

        # Determine time threshold
        if last_synced_ms > 0:
            # Query emails from 1 second before last synced date to account for resolution
            start_epoch = max(0, int(last_synced_ms / 1000) - 1)
            sync_mode = f"incremental (since internalDate {last_synced_ms})"
        else:
            cutoff_dt = datetime.now(timezone.utc) - timedelta(days=self.backfill_days)
            start_epoch = int(cutoff_dt.timestamp())
            sync_mode = f"backfill (last {self.backfill_days} days, starting {cutoff_dt.strftime('%Y-%m-%d')})"

        logger.info("Initiating Gmail sync: %s", sync_mode)

        queries = self.build_search_queries(start_epoch_seconds=start_epoch)
        if not queries:
            logger.warning("No search queries generated. Check senders.yaml configuration.")
            return []

        # Step 1: Collect message IDs across query chunks
        seen_message_ids: set[str] = set()
        matched_message_stubs: list[dict[str, str]] = []

        for q_idx, query in enumerate(queries, start=1):
            logger.info("Executing Gmail search query [%d/%d]: %s", q_idx, len(queries), query)
            page_token = None

            while True:
                req = service.users().messages().list(
                    userId="me",
                    q=query,
                    pageToken=page_token,
                    maxResults=100,
                )
                response = self._execute_with_retry(req)
                messages = response.get("messages", [])

                for m in messages:
                    msg_id = m.get("id")
                    if msg_id and msg_id not in seen_message_ids:
                        seen_message_ids.add(msg_id)
                        matched_message_stubs.append(m)

                page_token = response.get("nextPageToken")
                if not page_token:
                    break

                if max_results and len(matched_message_stubs) >= max_results:
                    break

            if max_results and len(matched_message_stubs) >= max_results:
                break

        logger.info("Discovered %d candidate financial messages matching search queries", len(matched_message_stubs))

        if not matched_message_stubs:
            return []

        # If capped by max_results, slice stubs
        if max_results and len(matched_message_stubs) > max_results:
            matched_message_stubs = matched_message_stubs[:max_results]

        # Step 2: Fetch and parse full message details
        fetched_emails: list[EmailMessage] = []
        newest_internal_date_ms = last_synced_ms

        for idx, stub in enumerate(matched_message_stubs, start=1):
            msg_id = stub["id"]
            logger.debug("Fetching email [%d/%d] id=%s", idx, len(matched_message_stubs), msg_id)

            try:
                msg_req = service.users().messages().get(
                    userId="me",
                    id=msg_id,
                    format="full",
                )
                raw_msg = self._execute_with_retry(msg_req)
            except Exception as err:
                logger.error("Failed to retrieve message id=%s: %s", msg_id, err)
                continue

            internal_date_ms = int(raw_msg.get("internalDate", "0"))

            # Incremental sync guard: skip messages already processed in past syncs
            if last_synced_ms > 0 and internal_date_ms <= last_synced_ms:
                logger.debug("Skipping message %s: already synced (internalDate=%d)", msg_id, internal_date_ms)
                continue

            # Parse headers
            payload = raw_msg.get("payload", {})
            headers = payload.get("headers", [])
            header_map = {h.get("name", "").lower(): h.get("value", "") for h in headers}

            subject = header_map.get("subject", "(No Subject)")
            from_raw = header_map.get("from", "")
            to_raw = header_map.get("to", "")
            date_raw = header_map.get("date", "")

            sender_name, sender_email = parseaddr(from_raw)
            if not sender_email:
                sender_email = from_raw

            # Decode bodies
            body_text, body_html = self.decode_mime_body(payload)

            # Derive ISO timestamp
            if internal_date_ms > 0:
                dt_iso = datetime.fromtimestamp(
                    internal_date_ms / 1000, tz=timezone.utc
                ).isoformat()
            else:
                dt_iso = datetime.now(timezone.utc).isoformat()

            email_obj = EmailMessage(
                id=msg_id,
                thread_id=raw_msg.get("threadId", ""),
                internal_date_ms=internal_date_ms,
                date_iso=dt_iso,
                sender_name=sender_name,
                sender_email=sender_email,
                recipient=to_raw,
                subject=subject,
                snippet=raw_msg.get("snippet", ""),
                body_text=body_text,
                body_html=body_html,
            )

            fetched_emails.append(email_obj)
            if internal_date_ms > newest_internal_date_ms:
                newest_internal_date_ms = internal_date_ms

        # Sort chronologically (oldest first)
        fetched_emails.sort(key=lambda x: x.internal_date_ms)

        logger.info(
            "Successfully fetched and parsed %d new financial emails",
            len(fetched_emails),
        )

        # Step 3: Update sync state if not dry run
        if not dry_run and fetched_emails:
            self.save_sync_state(
                last_synced_internal_date_ms=newest_internal_date_ms,
                additional_count=len(fetched_emails),
            )

        return fetched_emails


def setup_cli_logging(verbose: bool = False) -> None:
    """Configure console logging for CLI execution."""
    level = logging.DEBUG if verbose else logging.INFO
    formatter = logging.Formatter(
        fmt="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
        datefmt="%Y-%m-%d %H:%M:%S",
    )
    handler = logging.StreamHandler(sys.stdout)
    handler.setFormatter(formatter)

    root_logger = logging.getLogger()
    root_logger.setLevel(level)
    root_logger.handlers = [handler]


def main() -> None:
    """CLI runner to test and execute Phase 1 Gmail fetching."""
    parser = argparse.ArgumentParser(
        description="Personal Finance Tracker - Phase 1: Gmail Fetcher",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument(
        "--credentials",
        type=str,
        default="credentials.json",
        help="Path to Google Cloud OAuth credentials.json",
    )
    parser.add_argument(
        "--token",
        type=str,
        default="token.json",
        help="Path to cached token.json",
    )
    parser.add_argument(
        "--config",
        type=str,
        default="config/senders.yaml",
        help="Path to senders.yaml configuration",
    )
    parser.add_argument(
        "--backfill-days",
        type=int,
        default=90,
        help="Number of days to backfill on initial run",
    )
    parser.add_argument(
        "--max-results",
        type=int,
        default=10,
        help="Maximum emails to fetch (useful for testing)",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Fetch and display emails without updating sync state",
    )
    parser.add_argument(
        "--reset-state",
        action="store_true",
        help="Reset sync state to start backfill afresh",
    )
    parser.add_argument(
        "--show-body",
        action="store_true",
        help="Print preview of extracted plain text bodies",
    )
    parser.add_argument(
        "--verbose",
        action="store_true",
        help="Enable detailed debug logs",
    )

    args = parser.parse_args()
    setup_cli_logging(verbose=args.verbose)

    client = GmailClient(
        credentials_path=args.credentials,
        token_path=args.token,
        config_path=args.config,
        backfill_days=args.backfill_days,
    )

    if args.reset_state:
        client.reset_sync_state()

    try:
        emails = client.fetch_emails(
            max_results=args.max_results,
            dry_run=args.dry_run,
        )

        logger.info("========== FETCH SUMMARY ==========")
        logger.info("Total emails fetched: %d", len(emails))

        for idx, email in enumerate(emails, start=1):
            logger.info(
                "[%d] Date: %s | From: %s <%s> | Subject: %s | ID: %s",
                idx,
                email.date_iso,
                email.sender_name,
                email.sender_email,
                email.subject,
                email.id,
            )
            if args.show_body:
                body_preview = email.body_text[:300].replace("\n", " ")
                logger.info("    Body Snippet: %s...", body_preview)

        logger.info("====================================")

    except FileNotFoundError as e:
        logger.error("\n[CONFIGURATION ERROR]\n%s\n", e)
        sys.exit(1)
    except Exception as e:
        logger.exception("An error occurred during Gmail sync: %s", e)
        sys.exit(1)


if __name__ == "__main__":
    main()
