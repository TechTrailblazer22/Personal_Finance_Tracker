"""Unit and integration tests for Nexus Finance Authentication service."""

import pytest
from fastapi.testclient import TestClient

from src.api import app, SessionLocal
from src.auth import decode_user_payload, DEMO_USERS
from src.db import get_or_create_user, User, init_db, get_engine


@pytest.fixture(scope="session", autouse=True)
def setup_test_database():
    """Ensure database schema and migrations are initialized before any tests run."""
    init_db()


@pytest.fixture(scope="module")
def client():
    """TestClient instance for FastAPI."""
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


import uuid

def test_register_and_login_flow(client):
    """Verify registration, duplicate email rejection, and login verification."""
    unique_id = uuid.uuid4().hex[:8]
    test_email = f"test_{unique_id}@example.com"
    test_password = "SecurePassword123"

    # 1. Register new user
    reg_res = client.post(
        "/api/auth/register",
        json={"name": "Aditya Sharma", "email": test_email, "password": test_password},
    )
    assert reg_res.status_code == 200
    reg_data = reg_res.json()
    assert reg_data["status"] == "registered"
    assert "token" in reg_data
    assert reg_data["user"]["email"] == test_email
    jwt_token = reg_data["token"]

    # 2. Duplicate registration should fail with exact message
    dup_res = client.post(
        "/api/auth/register",
        json={"name": "Aditya Sharma", "email": test_email, "password": test_password},
    )
    assert dup_res.status_code == 400
    assert dup_res.json()["detail"] == "You already have an account with this email. Please sign in (or use Forgot password)."

    # 3. Login with wrong password should fail
    wrong_pwd_res = client.post(
        "/api/auth/login",
        json={"email": test_email, "password": "WrongPassword999"},
    )
    assert wrong_pwd_res.status_code == 401
    assert wrong_pwd_res.json()["detail"] == "Incorrect email or password."

    # 4. Login with non-existent email should fail
    no_acc_res = client.post(
        "/api/auth/login",
        json={"email": "nonexistent@example.com", "password": "AnyPassword"},
    )
    assert no_acc_res.status_code == 401  # the same answer as a wrong password: no way to probe who has an account
    assert no_acc_res.json()["detail"] == "Incorrect email or password."

    # 5. Login with correct password should succeed
    login_res = client.post(
        "/api/auth/login",
        json={"email": test_email, "password": test_password},
    )
    assert login_res.status_code == 200
    login_data = login_res.json()
    assert login_data["status"] == "authenticated"
    assert "token" in login_data
    assert login_data["user"]["email"] == test_email

    # 6. Verify authenticated session using the issued JWT
    me_res = client.get(
        "/api/auth/me",
        headers={"Authorization": f"Bearer {login_data['token']}"},
    )
    assert me_res.status_code == 200
    assert me_res.json()["user"]["email"] == test_email
