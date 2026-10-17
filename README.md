# Nexus Finance

Personal finance tracker for India. Three clients feed one FastAPI backend and one SQLite database.

| Piece | Path | Role |
|---|---|---|
| Backend | `finance_tracker/` | FastAPI (`src/api.py`), parsers, dedup, insights, Gmail sync |
| Web app | `frontend/` | React + Vite dashboard, talks to `/api/*` with a Bearer JWT |
| Android app | `finance_tracker_app/` | Flutter: notification listener + SMS history import |
| Legacy dashboard | `finance_tracker/app.py` | Original Streamlit UI, reads the DB directly; not used in deployment |

## Data flow

- **Phone → backend:** `POST /notifications` (live alerts) and `POST /sms/bulk` (history), authenticated with the shared `API_TOKEN`. The phone's `user_id` (an email) is resolved to the matching web account.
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

## Run

```bash
cd finance_tracker && pip install -r requirements.txt && uvicorn src.api:app --reload   # API on :8000
cd frontend && npm install && npm run dev                                                # web on :5173
cd finance_tracker && python -m pytest                                                   # tests
```

`docker-compose up` builds both services; the frontend's nginx proxies `/api` to the backend.
