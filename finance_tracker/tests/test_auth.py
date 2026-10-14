"""Unit and integration tests for Nexus Finance Authentication service."""

import pytest
from fastapi.testclient import TestClient

from src.api import app, SessionLocal
from src.auth import decode_user_payload, DEMO_USERS
from src.db import get_or_create_user, User, init_db, get_engine


@pytest.fixture(scope="module")
def client():
    """TestClient instance for FastAPI."""
    init_db()
    with TestClient(app) as c:
        yield c


def test_decode_demo_tokens():
    """Verify demo tokens for Google and Microsoft resolve properly."""
    google_user = decode_user_payload("demo-token-google")
    assert google_user["provider"] == "google-oauth2"
    assert "gmail.com" in google_user["email"]
    assert google_user["name"] == "Alex Morgan"

    ms_user = decode_user_payload("demo-token-microsoft")
    assert ms_user["provider"] == "windowslive"
    assert "outlook.com" in ms_user["email"]
    assert ms_user["name"] == "Alex Morgan"


def test_get_or_create_user_in_db():
    """Verify user persistence in SQLite."""
    with SessionLocal() as session:
        user = get_or_create_user(
            session=session,
            auth0_id="google-oauth2|test_user_unique_123",
            email="test.nexus@example.com",
            name="Test User",
            picture="https://example.com/pic.png",
            provider="google-oauth2",
        )
        assert user.id is not None
        assert user.auth0_id == "google-oauth2|test_user_unique_123"
        assert user.name == "Test User"

        # Calling again should update last_login_at without creating a duplicate
        user2 = get_or_create_user(
            session=session,
            auth0_id="google-oauth2|test_user_unique_123",
            email="test.nexus@example.com",
            name="Test User",
        )
        assert user2.id == user.id


def test_auth_config_endpoint(client):
    """Verify /api/auth/config public configuration endpoint."""
    response = client.get("/api/auth/config")
    assert response.status_code == 200
    data = response.json()
    assert "demoModeAvailable" in data
    assert data["demoModeAvailable"] is True
    assert "audience" in data


def test_auth_me_endpoint_with_bearer_token(client):
    """Verify /api/auth/me returns authenticated user details."""
    headers = {"Authorization": "Bearer demo-token-google"}
    response = client.get("/api/auth/me", headers=headers)
    assert response.status_code == 200
    data = response.json()
    assert data["status"] == "authenticated"
    assert data["user"]["email"] == "alex.morgan@gmail.com"
    assert data["user"]["provider"] == "google-oauth2"


def test_transactions_with_bearer_token(client):
    """Verify /api/transactions succeeds when authenticated."""
    headers = {"Authorization": "Bearer demo-token-google"}
    response = client.get("/api/transactions", headers=headers)
    assert response.status_code == 200
    data = response.json()
    assert "items" in data
    assert "total" in data
