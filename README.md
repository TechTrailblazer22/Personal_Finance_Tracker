# Nexus Finance

Personal finance tracker for India. Three clients feed one FastAPI backend and one SQLite database.

| Piece | Path | Role |
|---|---|---|
| Backend | `finance_tracker/` | FastAPI (`src/api.py`), parsers, dedup, insights, Gmail sync |
| Web app | `frontend/` | React + Vite dashboard, talks to `/api/*` with a Bearer JWT |
| Android app | `finance_tracker_app/` | Flutter: notification listener + SMS history import |
| Legacy dashboard | `finance_tracker/app.py` | Original Streamlit UI, reads the DB directly; not used in deployment |

## Data flow

- **Phone → backend:** `POST /notifications` (live alerts) and `POST /sms/bulk` (history), authenticated with the signed-in user's session token. (Older installs may still use the shared `API_TOKEN`; the phone's `user_id` email is then resolved to the matching account.)
- **Gmail → backend:** `POST /api/sync/gmail` (owner only), or `python -m src.scheduler`.
- **Statements → backend:** `POST /api/statements/upload` (CSV/PDF).
- **Web → backend:** everything under `/api/*`, scoped to the signed-in account.

## Configuration (`finance_tracker/.env`, see `.env.example`)

| Variable | Purpose |
|---|---|
| `API_TOKEN` | Shared secret the Android app sends. Set it in the Render dashboard; never commit it. |
| `JWT_SECRET` | Signs email/password session tokens. If unset, one is generated into `data/.jwt_secret`. |
| `ENV` | `production` always requires a valid login. |
| `OWNER_EMAIL` | The account that owns legacy/Gmail data and may run Gmail sync. Empty keeps single-user behaviour. |
| `AUTH0_*` | Optional Auth0 login. Tokens are verified against the tenant's JWKS (signature, expiry, issuer, audience). |

## SMS import: how a message becomes a transaction

1. **On the phone** (`SmsPrefilter`): personal-number senders and `-P` promotional headers never leave the device.
2. **Rule engine** (`src/parsers/sms_rules.py`): accepts only a *confirmed* money movement (past-tense debit/credit/sent/received, or a recognised receipt, mandate, IPO or cashback-credited shape) with an amount attached and proof it is the user's own account (A/c, card, UPI, reference id or balance). Offers, loan pitches, statements, plan-expiry notices, OTPs, failed or future payments are rejected with a reason.
3. **LLM judge** (`src/parsers/sms_judge.py`, optional): asked only about money-related messages the rules cannot place, with few-shot examples and a masked message. Its amount must appear in the text. Rejections are remembered by message *shape*.
4. **Feedback**: the *Wrong?* button on a transaction deletes it and blocks look-alikes. *Clear SMS imports* (Transactions, SMS filter) resets SMS rows before a re-import.

`finance_tracker/tests/data/sms_labeled.json` is the labeled corpus; add every misclassified message there.

## The Android app

The app is a full client of the same backend as the website: **everything can be done from either, and neither depends on the other.** Both talk to the API; the optional "Open dashboard" button just opens the website in a browser.

| Tab | What it does |
|---|---|
| **Home** | Is everything working? The financial-health dashboard (below), computed by the server |
| **Transactions** | The one place for transactions: **Search Transactions** (date, merchant and more, all applied together; it also checks for new transactions by itself), the match count with credit / debit / net for exactly those rows, change category, "Not a transaction", add a cash entry |
| **Payees** (search icon on Transactions, also in the website sidebar) | Type a payee, pick it from the dropdown, see every transaction with them and the total credit / debit / net for all time, a month or a custom duration |
| **More** | Account, permissions, bills, subscriptions, payment apps, activity, clear imports, Advanced |

**There is no import step.** Pressing **Search Transactions** shows the saved results at once and, in the background, brings in anything new, then adds it to the list and refreshes Home:

* **App:** the part of the phone's message inbox that matches the search (the same dates) is read, screened on the phone and uploaded in retried, self-shrinking batches. A window already synced is not scanned again: a past month once; a window that includes today only from a day before its last sync, and not more than every 5 minutes. One sync runs at a time and searches made meanwhile fold into a single follow-up for the latest one. The server skips payments it already has, so repeating a search never duplicates anything. If SMS access is off, a banner offers **Allow** and the saved results still show; failures say why and offer **Retry**. *More → Import message history* remains as an optional tool for a long period in one go.
* **Website:** the server checks the connected Gmail (`POST /api/sync/transactions`): at most once every 90 seconds, never twice at the same time, and never opening a sign-in window on the server. Accounts without a connected mailbox are told so; their transactions come from the phone. *Upload bank statement* stays, because a file cannot be fetched automatically.

## Start-up, permissions and Home

* **Home never waits on anything else.** It shows the last figures saved for the account at once, fetches fresh ones (one call, `/api/dashboard`), starts its own message sync for the period it covers (12 months), and checks permissions separately with time limits. It does not matter whether Transactions was ever opened. Every step ends: a server that does not answer becomes an error with Retry after at most a minute; saved figures stay on screen, flagged, if a refresh fails.
* **The first-run permission screen asks once.** After that the app always opens on Home, whatever was refused; Home shows a "Needs attention" box for missing permissions, and re-reads them whenever the app comes back to the foreground.
* **Notification access** is opened with a plain `startActivity` and read back on resume. (The listener plugin's own `requestPermission` answers the same Flutter call twice, which throws `IllegalStateException: Reply already submitted` when the user presses Back from Settings and crashed the app.) System screens are opened inside the app's task, so Back always returns to the app.
* **Transactions → Clear** empties what is displayed (rows, totals, filters, the merchant text) and nothing else: no record is deleted and nothing is fetched until the next search. Searching again re-checks messages; the server recognises payments it already has.

## Where the data lives (important on Render)

The database is one SQLite file (`DATABASE_PATH`). On Render **a web service's disk is ephemeral and the free plan cannot attach a persistent disk**, so the file is recreated empty whenever the service redeploys or restarts. To make that survivable and visible:

* The database has an `instance_id` (in `/api/health` and `/api/dashboard`). A recreated database has a new one.
* The phone app remembers which message windows it has already uploaded, and forgets all of it when it sees a new `instance_id`, so the next Home open or search uploads the messages again. SMS-derived data therefore heals itself; manual entries, bank-statement imports, Gmail-synced records, bills from email and accounts created with a password do not.
* For data that must not disappear, give the service a persistent disk (paid plan, mounted at `/app/data`) or move to a hosted database.

The Transactions summary also shows how much of its totals the Home dashboard leaves out (payments to yourself, card-bill payments), so the two can be reconciled exactly.

## The dashboard (Home)

Both clients draw `GET /api/dashboard`, so the website and the app always show the same numbers. Nothing is computed on the device and nothing is hard-coded.

| Section | What it shows |
|---|---|
| Cash flow | **Year to date** and **this month**: total credit, total debit, net; the month also shows the savings rate (blank when there was no income) and the change versus the same days of last month |
| Investments | Total **SIP**, total **IPO**, all investments, allocation. Never part of credit, debit or net |
| Trends | 12-month credit vs debit chart (months with no data are marked, not drawn as zero), spending by category, largest transactions |
| Coming up | Bills due or overdue, upcoming subscription charges, anomalies and price rises |
| Recent | The latest transactions |
| Transparency | "How these numbers are calculated", what was excluded and how much |

**Definitions** (also shown in the app under *How these numbers are calculated*):

* Debit / credit / net use real money movement only (`debit` and `credit` rows). **Own-account transfers** (category *Transfers*, your own name, wallet top-ups) and **credit-card bill payments** (CRED, "credit card bill") are excluded, because the card purchases they settle are already counted. Bank statements (`bill` rows) are liabilities, not money leaving. Change a row's category to *Transfers* to correct a miscounted one.
* **Investments** (type `investment`) are separate; SIP vs IPO is read from the payee text (`IPO - ...`, funds, SIPs).
* **This month** = the calendar month up to today; **year to date** = 1 January up to today; all in Indian time; future-dated rows are ignored. **Versus last month** compares the same elapsed days of both months.
* **Not shown, on purpose:** account balance, budget utilisation and investment returns, because the app only knows amounts that moved, not balances, budgets or market values. The dashboard says so instead of guessing.

## Bills & Subscriptions (More → Your money)

Both are *derived*, not typed in:

* **Subscriptions** are detected from your transactions every time the page (or Home) loads: the same merchant charging about the same amount (within 1.5x, so a price rise counts) at a steady monthly or yearly rhythm. Two charges are enough for things that are usually recurring (subscriptions, entertainment, bills, rent); anything else needs three, so an occasional restaurant is not a subscription. A plan that missed two cycles is shown as stopped and left out of the monthly total; a yearly plan counts a twelfth per month.
* **Bills** come from statement emails (Gmail) and now from **statement / due-date SMS** such as *"Total Amt Due Rs 430; Min Amt Due Rs 200; Payable by 25/10/2026"*. These are not transactions (no money moved), so the transaction filter still rejects them; they are saved as bills instead, once per card and due date. Reminders whose due date is more than 45 days past are ignored. Overdue is worked out from the due date.

## Searching transactions

The same search exists on the website and in the app. Nothing is applied while typing; pressing **Search Transactions** validates the form and searches with **all criteria together**.

* **Date:** *Last 1 Month* and *Last 2 Months* are **rolling** (from the same day of the month back, through today; 18 Oct gives 18 Sep to 18 Oct, both included). *Specific Month* is a **calendar** month chosen by month **and** year, so any past month works. *Custom Date Range* is from / to inclusive, either end optional.
* **Merchant:** partial, case-insensitive (`swig` finds *Swiggy Instamart*), combined with the date, never instead of it.
* **Also:** type, category, minimum / maximum amount, account (last 4 digits), source.
* **Results:** match count plus total credit, total debit and net of exactly the matching rows, shown as chips for the active criteria. *Clear filters* returns to all time. Invalid input (end before start, a future month, minimum above maximum) is explained next to the field and nothing is searched; empty and failed searches have their own states.
* Totals here cover every matching row, including transfers and card payments (so searching "CRED" shows what you paid CRED); the Home dashboard leaves those out.

### Signing in
Clients sign in (or create an account) with an **email and password**; the same account works on the website. Accounts created with **Google or Microsoft** have no password: open the website, go to your profile and set a **Mobile app password** once, then sign in to the app with the same email.

Uploads from the phone are authenticated by the user's session token, so the account comes from the token, not from anything typed. (The older shared `API_TOKEN` is still accepted for installs that predate sign-in.)

### Giving the app to a client
```bash
cd finance_tracker_app
flutter build apk --release   --dart-define=SERVER_URL=https://aditya-finance-backend.onrender.com   --dart-define=DASHBOARD_URL=https://aditya-finance-frontend.onrender.com   # optional
# -> build/app/outputs/flutter-apk/app-release.apk
```
No token is baked in any more. On first open the app walks the client through:

1. **Sign in / Create account.**
2. **Permissions**: the SMS and notification dialogs appear immediately; **Notification access** and **battery** open the matching system screen.
3. **"Allow restricted settings"**: Android 13+ blocks SMS and notification access for apps installed from a file, and no app can switch that off for itself. If a permission is blocked, the app shows a short walkthrough with an **Open App info** button (App info, then the three-dot menu, then *Allow restricted settings*) and asks again automatically when the client comes back. The menu entry only appears after the app has tried once, which the first-run prompts do.

Release builds are signed with the debug key; create a real keystore before distributing widely or publishing.

**The server address is not a user setting.** The app always uses the address built into it (the Render backend by default, or `SERVER_URL` if you baked one in). Anything an older version saved on the phone is ignored and deleted on first launch, so a bad saved address can never break sign-in again. For local testing, tap the account picture on **More** seven times to unlock *Developer options*, which allow a custom address; turning developer mode off forgets it.

## Run

```bash
cd finance_tracker && pip install -r requirements.txt && uvicorn src.api:app --reload   # API on :8000
cd frontend && npm install && npm run dev                                                # web on :5173
cd finance_tracker && python -m pytest                                                   # tests
```

`docker-compose up` builds both services; the frontend's nginx proxies `/api` to the backend.
