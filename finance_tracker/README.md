> **Note:** this file documents the original Gmail + Streamlit build (phases 1-6). The current architecture, configuration and run instructions are in the [root README](../README.md).

# Personal Finance Tracker

A local, private personal finance tracker for India that monitors your Gmail for financial emails (bank alerts, UPI, credit card statements, subscriptions, investments), stores extracted records in a local SQLite database, and presents insights via a Streamlit dashboard.

---

## Architecture & Implementation Phases
- **Phase 1: Gmail Connection & Email Fetching** *(Current Phase)*
- **Phase 2: Modular Parsing Engine & Ollama Fallback**
- **Phase 3: Privacy-Preserving SQLite Storage**
- **Phase 4: Financial Insights & Anomaly Engine**
- **Phase 5: Interactive Streamlit Dashboard**
- **Phase 6: Automation & Alerts**

---

## Phase 1: Gmail Connection & Fetching

### 1. Google Cloud Console Setup (One-Time Setup)

Follow these exact steps to obtain your OAuth 2.0 client credentials:

1. **Go to Google Cloud Console**:
   - Visit [https://console.cloud.google.com](https://console.cloud.google.com) and log in with your personal Google account.

2. **Create a New Project**:
   - Click the project selector dropdown at the top of the page.
   - Click **New Project**.
   - Enter **Project Name**: `Personal Finance Tracker`.
   - Click **Create** and select the newly created project.

3. **Enable the Gmail API**:
   - In the search bar at the top, search for **Gmail API**.
   - Select **Gmail API** from the Marketplace results and click **Enable**.

4. **Configure OAuth Consent Screen**:
   - In the left sidebar, navigate to **APIs & Services** > **OAuth consent screen**.
   - Select **External** as the User Type and click **Create**.
   - **App Information**:
     - App name: `Personal Finance Tracker`
     - User support email: Select your email
     - Developer contact email: Enter your email
   - Click **Save and Continue**.
   - **Scopes**:
     - Click **Add or Remove Scopes**.
     - In the filter box, search for `https://www.googleapis.com/auth/gmail.readonly`.
     - Check the box for `.../auth/gmail.readonly` (Read-only access).
     - Click **Update** and then **Save and Continue**.
   - **Test Users** *(CRITICAL STEP)*:
     - While the app publishing status is in **Testing** mode, Google restricts access exclusively to listed test users.
     - Click **+ Add Users**.
     - Enter your personal Gmail address (the one you will read alerts from).
     - Click **Add**, then **Save and Continue**.
   - Review the summary and click **Back to Dashboard**.

5. **Generate OAuth 2.0 Credentials**:
   - In the left sidebar, click **Credentials**.
   - Click **+ Create Credentials** at the top > **OAuth client ID**.
   - Application type: Select **Desktop app**.
   - Name: `Finance Tracker Desktop Client`.
   - Click **Create**.
   - A dialog will appear with "OAuth client created". Click **Download JSON**.
   - Rename the downloaded file to `credentials.json` and move it into the `finance_tracker/` project folder.

> [!IMPORTANT]
> Never commit `credentials.json` or `token.json` to git! They are already listed in `.gitignore`.

---

## 2. Local Environment Setup

Open PowerShell or your terminal in the `finance_tracker` directory:

```powershell
# 1. Create a Python 3.11+ virtual environment
python -m venv venv

# 2. Activate the virtual environment
# On Windows (PowerShell):
.\venv\Scripts\Activate.ps1
# On Linux/macOS:
source venv/bin/activate

# 3. Install required dependencies
pip install -r requirements.txt
```

---

## 3. How to Test & Run Phase 1

### Step A: Run Unit Tests (No Google login required)
Verify that HTML cleaning, MIME decoding, sender query construction, and sync state logic pass without errors:

```powershell
python -m unittest discover -s tests -v
```

### Step B: Run Initial Gmail Sync (First Login)
Ensure `credentials.json` is in the `finance_tracker` folder, then run:

```powershell
# Fetch up to 5 emails to verify connection and display details
python -m src.gmail_client --max-results 5 --show-body
```

1. **Browser Login Prompt**: On the first run, your default browser will open automatically asking you to log in with your Google account.
2. **Google Warning Screen**: Because the app is in "Testing" mode, Google may show *"Google hasn't verified this app"*. Click **Advanced** > **Go to Personal Finance Tracker (unsafe)** to grant read-only access.
3. **Automatic Token Creation**: Once authorized, the browser will display a success message and close. `token.json` is generated locally in `finance_tracker/token.json`.
4. **Subsequent Runs**: Future runs will use `token.json` directly and refresh automatically in the background without opening a browser!

### Step C: Test Incremental Sync
Run the command again:
```powershell
python -m src.gmail_client --max-results 5
```
You will notice it reports `incremental (since internalDate ...)` and skips already processed emails without duplicates.

To force a fresh backfill anytime during testing:
```powershell
python -m src.gmail_client --reset-state --max-results 10
```

---

## 4. Privacy & Safety Guarantees
- **Strict Read-Only Scope**: The app uses `https://www.googleapis.com/auth/gmail.readonly`. It cannot send, delete, or modify emails.
- **Whitelist Query Filtering**: The client only queries senders listed in `config/senders.yaml`. It never reads personal, work, or unrelated emails.
- **Local Storage**: Everything is processed locally on your machine.
- **LLM Privacy**: The fallback only receives the cleaned subject and body. When the model runs off your machine (Groq, a hosted Ollama) that text is masked first: email addresses, phone numbers, URLs, account digits and long ids are replaced by placeholders. A local Ollama receives it unmasked. No sender addresses or credentials are ever sent. The AI Assistant sends only your question, never your data.

---

## Phase 2: Modular Parsing Engine & Ollama Fallback

Phase 2 introduces a pluggable parser architecture that converts raw emails into standardized records:
`{date, amount, currency, type, merchant, account_last4, category, source_email_id, confidence}`

### Architecture
1. **Parser Registry (`src/parsers/registry.py`)**: Runs modular parsers in prioritized order:
   - `CreditCardBillParser`: Detects total amount due, payment due date, and minimum due.
   - `CreditCardSpendParser`: Detects real-time card swipes and online spends.
   - `UPIAlertParser`: Detects Google Pay, PhonePe, Paytm, CRED transfers, payees, and UTRs.
   - `GenericBankParser`: Detects bank debits and credits across HDFC, SBI, ICICI, Axis, Kotak, etc.
2. **LLM Fallback (`src/llm_fallback.py`)**: For emails and notifications not matching any template, sends only cleaned (and, off-machine, masked) text to Groq when `GROQ_API_KEY` is set, otherwise to Ollama (e.g. `llama3.1`, `qwen2.5`). The answer is validated: the amount must appear in the text, type and category must be known values, the date must be real. Records are tagged `confidence="low"` with the provider and model that produced them. A Groq rate limit rests Groq for every feature for a short while instead of each call waiting out its own timeout.
3. **Rule-Based Categorizer (`src/categorizer.py`)**: Maps merchants and keywords to 10 standard categories (`Food`, `Groceries`, `Travel`, `Shopping`, `Bills`, `Rent`, `Entertainment`, `Investments`, `Subscriptions`, `Other`) with manual merchant override support in `config/categories.yaml`.
4. **Deduplication Engine**: Uses SHA-256 fingerprinting of `source_email_id + amount + date + merchant` to prevent duplicate transaction entries.

---

### How to Test Phase 2

#### 1. Run Unit Tests (14 Tests)
Run offline tests on mock emails with masked account numbers:
```powershell
python -m unittest discover -s tests -v
```

#### 2. Run the End-to-End Sync & Parsing Pipeline
Test live Gmail fetching and parsing together:
```powershell
# Parse up to 20 emails and print a formatted financial summary table
python -m src.sync --max-emails 20 --dry-run
```

If you have [Ollama](https://ollama.com/) running locally with `llama3.1` or `qwen2.5`, any unrecognized email will automatically be processed by the local model. To run purely on regex templates without Ollama:
```powershell
python -m src.sync --max-emails 20 --dry-run --no-llm
```

---

### How to Add a New Parser
1. Create a new file in `src/parsers/` (e.g. `src/parsers/zerodha_parser.py`).
2. Subclass `BaseParser` and implement:
   - `can_parse(self, email: EmailMessage) -> bool`
   - `parse(self, email: EmailMessage) -> Optional[TransactionRecord]`
3. Add the parser class to `DEFAULT_PARSER_CLASSES` in `src/parsers/registry.py`.

---

## Phase 3: Storage & Privacy (SQLite via SQLAlchemy)

Phase 3 persists extracted financial data to a local SQLite database (`data/finance.db`).

### Tables Schema
- **`transactions`**: Stores all debits, credits, investments, and bills with masked accounts, categories, and dedup hashes.
- **`subscriptions`**: Tracks recurring charges and price increase alerts.
- **`bills`**: Tracks upcoming bills, minimum due amounts, payment due dates, and statuses.
- **`investments`**: Tracks SIPs, buy/sell orders, and mutual fund activity.
- **`processed_emails`**: Audit table recording processed email IDs to prevent re-processing.

### Privacy Safeguards
- **Zero Raw Bodies**: No raw email text or HTML is ever written to the database. Only structured financial fields, sender, and email ID are stored.

### Database Commands & Wiping
- **Initialize Database**:
  ```powershell
  python -m src.db --init
  ```
- **Inspect Record Counts**:
  ```powershell
  python -m src.db --stats
  ```
- **One-Step Wipe All Data**:
  ```powershell
  python -m src.db --wipe --confirm
  ```
  *(Drops all tables, recreates a fresh clean schema, and resets `data/sync_state.json`)*.

---

### How to Test Phase 3
1. **Run Unit Tests (20 Tests across Phases 1, 2, and 3)**:
   ```powershell
   python -m unittest discover -s tests -v
   ```
2. **Sync Live Emails into SQLite**:
   ```powershell
   python -m src.sync --max-emails 20
   ```
3. **Verify Stored Records**:
   ```powershell
   python -m src.db --stats
   python -m src.db --view
   ```

---

## Phase 4: Financial Insights & Anomaly Engine

Phase 4 computes high-level financial intelligence, monitors spending patterns against history, detects recurring services, tracks upcoming bills, and produces plain-language weekly summaries.

### Features
1. **Monthly Category Spend & Anomaly Flags**:
   - Compares current monthly category spend against the prior 3-month rolling average.
   - Automatically flags any category that exceeds the 3-month average by **> +30%**.
2. **Subscription & Price Hike Detection**:
   - Detects recurring charges from identical merchants spaced roughly monthly apart (25 to 38 days).
   - Flags price hikes when a recurring bill increases from its previous charge.
   - Auto-syncs detected services into the `subscriptions` table.
3. **Upcoming Bills (Next 7 Days)**:
   - Queries pending bills from credit card statements and utility alerts.
   - Flags overdue bills and upcoming due dates within a 7-day window.
4. **Investment Summary**:
   - Tracks SIP counts, amounts invested, missed/failed SIP alerts, and upcoming fixed deposit maturities.
5. **Plain-Language Weekly Narrative Summary**:
   - Produces a concise 3-4 sentence financial brief synthesizing total outflow, top spend category, and upcoming bills.
   - Uses the configured LLM (Groq or Ollama) if available, remembering the text for a few hours while the weekly totals stay the same; otherwise falls back gracefully to template synthesis.

---

### How to Test Phase 4

#### 1. Run Complete Test Suite (25 Tests across Phases 1, 2, 3, and 4)
```powershell
python -m unittest discover -s tests -v
```

#### 2. Run the Insights Engine CLI
Generate financial reports directly on your database:
```powershell
# Display comprehensive financial intelligence report
python -m src.insights --all

# View category spend and anomalies only
python -m src.insights --anomalies

# View detected subscriptions & price hike alerts
python -m src.insights --subscriptions

# View upcoming bills due in the next 7 days
python -m src.insights --bills

# Generate plain-language weekly narrative summary
python -m src.insights --summary
```

---

## Phase 5: Interactive Dashboard (Streamlit & Plotly)

Phase 5 delivers a modern, responsive web dashboard built with **Streamlit** and **Plotly** featuring dark mode, glassmorphic cards, and custom Google typography (`Plus Jakarta Sans`).

### Dashboard Pages
1. **📊 Overview**:
   - KPI metric cards: This Month's Spend, Inflows, Net Savings, and Pending Bills.
   - Interactive Plotly Donut Chart of category expenses.
   - Daily Expense Trend Line chart.
   - Recent transactions quick preview.
2. **💳 Transactions**:
   - Filter by search keywords, transaction type, or category.
   - **Editable Categories**: Modify any transaction's category directly in the table using `st.data_editor`. Saving changes automatically persists the category to SQLite and updates merchant rules in `config/categories.yaml`.
   - CSV export download button.
3. **🔄 Subscriptions**:
   - Recurring commitment overview.
   - Subscription cards detailing frequency, interval days, last charge, and next renewal date.
   - Visual alerts highlighting detected **Price Hikes**.
4. **📅 Bills & Due Dates**:
   - Pending liabilities and 7-day upcoming bill count.
   - Cards showing due date status (`DUE TODAY`, `Due in N days`, or `OVERDUE`).
   - One-click **"Mark Paid"** action updating status in SQLite.
5. **📈 Investments**:
   - Recorded investment total, active SIP counts, failed SIP monitors, and FD maturities.
   - Active broker and mutual fund registrar tags.
   - Recent investment transaction table.
6. **💡 Insights & Alerts**:
   - Advisor briefing narrative card.
   - Visual anomaly cards for categories exceeding 3-month rolling average by **> +30%**.
   - Full historical comparison table.
7. **💬 Ask AI Financial Assistant**:
   - Natural language query interface powered by SQLite and the configured LLM (Groq or Ollama). The model writes the query (it knows today's date, the transaction types and categories, and gets one chance to correct a failing query); the answer is composed locally from the result rows.
   - Validated **read-only SELECT queries** executed securely against local data.
8. **⚡ Sync Gmail Now Button (Sidebar)**:
   - One-click trigger running the Gmail fetch and parse pipeline with real-time UI refresh.

---

### How to Run & Test Phase 5

Launch the interactive dashboard locally:

```powershell
# Make sure your virtual environment is active, then run:
streamlit run app.py
```

Your browser will automatically open to:
```text
http://localhost:8501
```

Explore all navigation tabs, test editing a category, and try asking questions in the AI Chat Assistant tab!

---

## Phase 6: Automation & Alerts (Scheduler & Notifications)

Phase 6 provides headless background synchronization and real-time transaction alerts so you never have to manually sync.

### Features
1. **Background Scheduler (`src/scheduler.py`)**:
   - Uses **APScheduler** to automatically poll Gmail every 15 minutes.
   - Incrementally syncs new financial messages directly into SQLite.
   - Automatically and silently refreshes expired OAuth tokens in the background.
2. **Native Desktop Toast Notifications**:
   - Uses native Windows 10/11 Toast notifications (via `scripts/notify.ps1` and `plyer`).
   - Immediately alerts you with amount, merchant, and category whenever a new transaction is processed.
3. **Optional Telegram Alerts**:
   - Add `TELEGRAM_BOT_TOKEN` and `TELEGRAM_CHAT_ID` to `.env` to receive phone notifications.
4. **Native Windows Task Scheduler Integration**:
   - Register a persistent Windows background job that runs across reboots without keeping a PowerShell window open:
     ```powershell
     powershell -ExecutionPolicy Bypass -File scripts\setup_windows_task.ps1
     ```

---

### How to Run & Test Phase 6

#### 1. Test Desktop Notifications
Verify that desktop notifications display on your screen:
```powershell
python -m src.scheduler --test-notification
```

#### 2. Run a Single Background Sync Pass
Test one complete sync cycle with notification dispatch:
```powershell
python -m src.scheduler --run-once
```

#### 3. Run the Continuous 15-Minute Scheduler Daemon
Start the foreground background scheduler:
```powershell
python -m src.scheduler --interval 15
```

#### 4. Run the Full Automated Test Suite (28 Tests across all 6 Phases)
```powershell
python -m unittest discover -s tests -v
```
*(All 28 tests pass with 100% success rate)*.





