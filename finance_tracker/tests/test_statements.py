"""Unit tests for Phase 4 Bank Statement Ingestion (CSV & PDF)."""

import io
import time
import pytest
from fastapi.testclient import TestClient

from src.api import app
from src.parsers.statement_parser import BankStatementParser, get_sample_csv_template
from src.db import init_db


@pytest.fixture(scope="module")
def client():
    init_db()
    with TestClient(app) as c:
        yield c


def test_statement_parser_sample_csv():
    """Verify BankStatementParser correctly extracts tabular data from CSV."""
    parser = BankStatementParser()
    sample_csv = get_sample_csv_template()
    records = parser.parse_csv(sample_csv)

    assert len(records) == 5
    merchants = [r.merchant for r in records]
    assert "Swiggy" in merchants
    assert any("Amazon" in m for m in merchants)
    assert any("Salary" in m for m in merchants)
    assert any("Netflix" in m for m in merchants)
    assert any("Electricity" in m for m in merchants)

    swiggy = next(r for r in records if r.merchant == "Swiggy")
    assert swiggy.amount == 349.0
    assert swiggy.category == "Food"
    assert swiggy.type == "debit"
    assert swiggy.upi_ref == "512345678901"


def test_statement_upload_endpoint(client):
    """Verify /api/statements/upload endpoint with demo bearer token."""
    # Create fresh unique entries so imported_count is tested
    unique_ref = f"REF{int(time.time())}"
    csv_content = (
        f"Date,Narration,Chq/Ref No,Withdrawal Amt,Deposit Amt\n"
        f"14/10/2026,UPI/{unique_ref}/TEST MERCHANT/PAY,{unique_ref},420.00,\n"
    )
    files = {
        "file": ("statement_test.csv", csv_content.encode("utf-8"), "text/csv"),
    }
    data = {"bank_preset": "auto"}
    headers = {"Authorization": "Bearer demo-token-google"}

    response = client.post("/api/statements/upload", files=files, data=data, headers=headers)
    assert response.status_code == 200
    res_data = response.json()
    assert res_data["status"] == "success"
    assert res_data["total_parsed"] == 1
    assert res_data["imported_count"] == 1
    assert len(res_data["items"]) == 1
    assert res_data["items"][0]["amount"] == 420.0


def test_statement_template_download(client):
    """Verify /api/statements/template returns valid CSV file attachment."""
    response = client.get("/api/statements/template")
    assert response.status_code == 200
    assert "text/csv" in response.headers["content-type"]
    assert "Date,Narration" in response.text
