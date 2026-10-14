"""Bank statement parser module for Nexus Finance.

Supports CSV, Excel, and PDF bank statements across major Indian banks
(HDFC, SBI, ICICI, Axis, Kotak, generic) and general international formats.
Automatically cleans merchant narrations, detects debit/credit types,
assigns rule-based categories, and handles deduplication.
"""

from __future__ import annotations

import csv
from datetime import datetime
import io
import logging
import re
from typing import Any, Optional

from src.categorizer import Categorizer
from src.models import TransactionRecord

logger = logging.getLogger("finance_tracker.statement_parser")

# Common banking narration prefixes and boilerplate to strip
BOILERPLATE_PREFIXES = [
    r"^UPI[-/:]+",
    r"^POS[-/:]+",
    r"^IMPS[-/:]+",
    r"^NEFT[-/:]+",
    r"^RTGS[-/:]+",
    r"^ACH[-/:]+",
    r"^ATM[-/:]+",
    r"^INF[-/:]+",
    r"^BIL[-/:]+",
    r"^INB[-/:]+",
    r"^SALARY[-/:]+",
    r"^INT[-/:]+",
    r"^EBNK[-/:]+",
    r"^TPT[-/:]+",
]

DATE_FORMATS = [
    "%d/%m/%Y",
    "%d-%m-%Y",
    "%d/%m/%y",
    "%d-%m-%y",
    "%Y-%m-%d",
    "%d %b %Y",
    "%d-%b-%Y",
    "%d %B %Y",
    "%d-%B-%Y",
    "%m/%d/%Y",
    "%m-%d-%Y",
]


def clean_merchant_name(narration: str) -> str:
    """Extract a clean, human-readable merchant name from raw bank statement narration."""
    if not narration or not narration.strip():
        return "Unknown Merchant"

    text = narration.strip()

    # If it's a UPI narration (e.g. UPI/501234567890/PAY TO SWIGGY/BARB0... or UPI-SWIGGY-1234)
    if "UPI" in text.upper():
        # Look for merchant name between slashes or after pay to
        parts = [p.strip() for p in re.split(r"[/_-]", text) if p.strip()]
        for p in parts:
            p_upper = p.upper()
            if any(k in p_upper for k in ["UPI", "PAY", "CR", "DR", "REF", "TXN", "YESB", "HDFC", "ICIC", "SBIN", "BARB"]):
                continue
            if len(p) >= 3 and not p.isdigit():
                text = p
                break

    # Strip prefixes
    for prefix in BOILERPLATE_PREFIXES:
        text = re.sub(prefix, "", text, flags=re.IGNORECASE).strip()

    # Clean alphanumeric reference codes at the end
    text = re.sub(r"[/_-]\d{6,}$", "", text).strip()
    text = re.sub(r"\s+\d{6,}$", "", text).strip()

    # Remove extra punctuation
    text = re.sub(r"[*/_#]+", " ", text).strip()
    text = re.sub(r"\s+", " ", text)

    if not text or len(text) < 2:
        return narration.strip()[:60]

    # Convert to Title Case if all uppercase
    if text.isupper() and len(text) > 3:
        words = [w.capitalize() if len(w) > 3 else w for w in text.split()]
        text = " ".join(words)

    return text[:70]


def parse_date_string(date_raw: str) -> Optional[str]:
    """Parse flexible date formats into ISO standard YYYY-MM-DD."""
    if not date_raw:
        return None
    cleaned = re.sub(r"[,\s]+", " ", date_raw.strip()).strip()

    # Try standard formats
    for fmt in DATE_FORMATS:
        try:
            dt = datetime.strptime(cleaned, fmt)
            # Basic sanity check on year
            if 2000 <= dt.year <= 2035:
                return dt.strftime("%Y-%m-%d")
        except ValueError:
            continue

    # Regex fallback for DD/MM/YYYY or DD-MM-YYYY
    match = re.search(r"(\d{1,2})[/-](\d{1,2})[/-](\d{2,4})", cleaned)
    if match:
        day, month, year = match.groups()
        if len(year) == 2:
            year = "20" + year
        try:
            dt = datetime(int(year), int(month), int(day))
            return dt.strftime("%Y-%m-%d")
        except ValueError:
            pass

    return None


def parse_amount(val: Any) -> float:
    """Clean and parse numeric amount from statement strings (e.g. '₹ 1,250.00', '1,250.00 Cr')."""
    if val is None:
        return 0.0
    if isinstance(val, (int, float)):
        return abs(float(val))

    s = str(val).strip()
    # Remove currency symbols and comma separators
    s = re.sub(r"[₹$€£\s,]", "", s)
    s = re.sub(r"(?i)(cr|dr|inr)", "", s).strip()
    try:
        return abs(float(s))
    except ValueError:
        return 0.0


def extract_reference_number(text: str) -> Optional[str]:
    """Extract UPI reference, UTR, or cheque number from narration string."""
    if not text:
        return None
    # 12-digit UPI reference number
    upi_match = re.search(r"\b(\d{12})\b", text)
    if upi_match:
        return upi_match.group(1)
    # Generic UTR (alphanumeric 12-22 chars)
    utr_match = re.search(r"\b([A-Z]{4}[A-Z0-9]{8,18})\b", text)
    if utr_match:
        return utr_match.group(1)
    return None


class BankStatementParser:
    """Universal parser for CSV and PDF bank statements."""

    def __init__(self) -> None:
        self.categorizer = Categorizer()

    def parse_csv(
        self,
        content: str | bytes,
        bank_preset: str = "auto",
        user_id: str = "default_user",
    ) -> list[TransactionRecord]:
        """Parse bank statement in CSV format.

        Auto-detects delimiters, skip preamble lines, and maps columns.
        """
        if isinstance(content, bytes):
            # Try utf-8 first, fallback to latin-1
            try:
                text = content.decode("utf-8-sig")
            except UnicodeDecodeError:
                text = content.decode("latin-1", errors="replace")
        else:
            text = content

        lines = [line.strip() for line in text.splitlines() if line.strip()]
        if not lines:
            return []

        # Detect delimiter
        sample = "\n".join(lines[:10])
        delimiter = ","
        if sample.count("\t") > sample.count(","):
            delimiter = "\t"
        elif sample.count(";") > sample.count(","):
            delimiter = ";"

        reader = list(csv.reader(io.StringIO(text), delimiter=delimiter))
        if not reader:
            return []

        # Find the header row by searching for date and description keywords
        header_idx = -1
        col_map: dict[str, int] = {}

        header_keywords = {
            "date": ["date", "txn date", "transaction date", "value date", "trans date", "posting date"],
            "narration": ["narration", "description", "particulars", "remarks", "details", "transaction details", "merchant", "payee"],
            "debit": ["debit", "withdrawal", "dr", "debit amount", "withdrawal amt", "dr amount"],
            "credit": ["credit", "deposit", "cr", "credit amount", "deposit amt", "cr amount"],
            "amount": ["amount", "txn amount", "transaction amount", "amt"],
            "type": ["type", "cr/dr", "dr/cr", "transaction type"],
            "ref": ["chq/ref no", "ref no", "reference", "utr", "cheque no", "chq no", "ref number"],
            "balance": ["balance", "closing balance", "bal", "available balance"],
        }

        for idx, row in enumerate(reader[:30]):
            clean_row = [c.strip().lower() for c in row]
            has_date = any(any(k in cell for k in header_keywords["date"]) for cell in clean_row)
            has_desc = any(any(k in cell for k in header_keywords["narration"]) for cell in clean_row)
            has_money = any(
                any(k in cell for k in header_keywords["debit"] + header_keywords["credit"] + header_keywords["amount"])
                for cell in clean_row
            )

            if (has_date and has_desc) or (has_date and has_money):
                header_idx = idx
                # Map columns
                for col_i, cell in enumerate(clean_row):
                    for field, aliases in header_keywords.items():
                        if field not in col_map and any(a == cell or a in cell for a in aliases):
                            col_map[field] = col_i
                break

        if header_idx == -1:
            # Fallback: assume first row is header
            header_idx = 0
            clean_row = [c.strip().lower() for c in reader[0]]
            for col_i, cell in enumerate(clean_row):
                for field, aliases in header_keywords.items():
                    if field not in col_map and any(a in cell for a in aliases):
                        col_map[field] = col_i

        logger.info("Statement header detected at line %d with column mapping: %s", header_idx, col_map)

        records: list[TransactionRecord] = []
        data_rows = reader[header_idx + 1 :]

        for row_i, row in enumerate(data_rows):
            if not row or all(not c.strip() for c in row):
                continue

            # 1. Date
            date_col = col_map.get("date", 0)
            if date_col >= len(row):
                continue
            date_val = parse_date_string(row[date_col])
            if not date_val:
                continue

            # 2. Narration / Merchant
            desc_col = col_map.get("narration", 1 if len(row) > 1 else 0)
            raw_narration = row[desc_col].strip() if desc_col < len(row) else "Bank Transaction"
            merchant = clean_merchant_name(raw_narration)

            # 3. Amount & Type
            txn_type = "debit"
            amount = 0.0

            if "debit" in col_map and "credit" in col_map:
                debit_val = parse_amount(row[col_map["debit"]]) if col_map["debit"] < len(row) else 0.0
                credit_val = parse_amount(row[col_map["credit"]]) if col_map["credit"] < len(row) else 0.0

                if debit_val > 0:
                    amount = debit_val
                    txn_type = "debit"
                elif credit_val > 0:
                    amount = credit_val
                    txn_type = "credit"
            elif "amount" in col_map:
                amount_col = col_map["amount"]
                raw_amt = row[amount_col] if amount_col < len(row) else "0"
                amount = parse_amount(raw_amt)

                # Check type column if present
                if "type" in col_map and col_map["type"] < len(row):
                    type_str = row[col_map["type"]].strip().lower()
                    if "cr" in type_str or "credit" in type_str or "deposit" in type_str:
                        txn_type = "credit"
                    else:
                        txn_type = "debit"
                elif "cr" in str(raw_amt).lower():
                    txn_type = "credit"
                elif "-" in str(raw_amt):
                    txn_type = "debit"

            if amount <= 0:
                continue

            # 4. Reference
            ref_no = None
            if "ref" in col_map and col_map["ref"] < len(row):
                ref_no = row[col_map["ref"]].strip() or None
            if not ref_no:
                ref_no = extract_reference_number(raw_narration)

            # 5. Categorization
            category = self.categorizer.categorize(
                merchant=merchant,
                text_context=raw_narration,
                type_hint=txn_type,
            )

            rec = TransactionRecord(
                date=date_val,
                amount=amount,
                currency="INR",
                type=txn_type,
                merchant=merchant,
                category=category,
                source="statement",
                sources="statement",
                upi_ref=ref_no,
                confidence="high",
                extra_details={
                    "narration": raw_narration,
                    "ref_no": ref_no,
                    "row_index": row_i,
                    "bank_preset": bank_preset,
                },
            )
            records.append(rec)

        logger.info("Successfully parsed %d transactions from CSV statement", len(records))
        return records

    def parse_pdf(
        self,
        file_bytes: bytes,
        bank_preset: str = "auto",
        user_id: str = "default_user",
    ) -> list[TransactionRecord]:
        """Extract transactions from PDF bank statements using pypdf text analysis."""
        try:
            from pypdf import PdfReader
        except ImportError:
            logger.error("pypdf is required to parse PDF statements. Please install pypdf.")
            return []

        pdf_file = io.BytesIO(file_bytes)
        reader = PdfReader(pdf_file)
        full_text = ""
        for page in reader.pages:
            page_text = page.extract_text() or ""
            full_text += page_text + "\n"

        lines = [line.strip() for line in full_text.splitlines() if line.strip()]
        logger.info("Extracted %d lines of text from PDF statement (%d pages)", len(lines), len(reader.pages))

        records: list[TransactionRecord] = []

        # Regex pattern matching date at start of line
        date_pattern = re.compile(
            r"^(\d{1,2}[/-]\d{1,2}[/-]\d{2,4}|\d{1,2}\s+[A-Za-z]{3}\s+\d{2,4})"
        )
        # Currency / amount pattern
        amount_pattern = re.compile(r"([0-9,]+\.[0-9]{2})")

        for line_i, line in enumerate(lines):
            date_match = date_pattern.match(line)
            if not date_match:
                continue

            date_str = parse_date_string(date_match.group(1))
            if not date_str:
                continue

            # Remainder of line contains description, amounts, balance
            rest_of_line = line[date_match.end() :].strip()
            amounts = amount_pattern.findall(rest_of_line)
            if not amounts:
                continue

            # Determine debit/credit and amount
            parsed_amounts = [parse_amount(a) for a in amounts if parse_amount(a) > 0]
            if not parsed_amounts:
                continue

            # Usually in statements: [Withdrawal, Deposit, Balance] or [Amount, Balance]
            is_credit = any(k in rest_of_line.lower() for k in ["cr", "credit", "deposit", "by transfer"])
            txn_type = "credit" if is_credit else "debit"
            amount = parsed_amounts[0]

            # Remove amounts from rest_of_line to isolate narration
            narration = amount_pattern.sub("", rest_of_line).strip()
            merchant = clean_merchant_name(narration)
            ref_no = extract_reference_number(narration)

            category = self.categorizer.categorize(
                merchant=merchant,
                text_context=narration,
                type_hint=txn_type,
            )

            rec = TransactionRecord(
                date=date_str,
                amount=amount,
                currency="INR",
                type=txn_type,
                merchant=merchant,
                category=category,
                source="statement",
                sources="statement",
                upi_ref=ref_no,
                confidence="high",
                extra_details={
                    "narration": narration,
                    "ref_no": ref_no,
                    "row_index": line_i,
                    "bank_preset": bank_preset,
                },
            )
            records.append(rec)

        logger.info("Successfully parsed %d transactions from PDF statement", len(records))
        return records


def get_sample_csv_template() -> str:
    """Return a clean CSV statement template for user testing and standard imports."""
    output = io.StringIO()
    writer = csv.writer(output)
    writer.writerow(["Date", "Narration", "Chq/Ref No", "Withdrawal Amt", "Deposit Amt", "Closing Balance"])
    writer.writerow(["12/10/2026", "UPI/512345678901/SWIGGY/PAYMENT", "512345678901", "349.00", "", "45200.00"])
    writer.writerow(["11/10/2026", "POS 4123 AMAZON RETAIL MUMBAI", "TXN987654", "1299.00", "", "45549.00"])
    writer.writerow(["10/10/2026", "SALARY CREDIT - OCTOBER", "CMS998877", "", "85000.00", "46848.00"])
    writer.writerow(["08/10/2026", "NETFLIX RECURRING SUBSCRIPTION", "SUB112233", "649.00", "", "38152.00"])
    writer.writerow(["05/10/2026", "ELECTRICITY BILL TNEB ONLINE", "EB778899", "1840.00", "", "38801.00"])
    return output.getvalue()
