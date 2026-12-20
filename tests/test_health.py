"""Tests for the /health readiness endpoint."""
from app.extensions import db


def test_health_returns_ok_when_database_is_reachable(client):
    response = client.get("/health")
    assert response.status_code == 200
    payload = response.get_json()
    assert payload["status"] == "ok"
    assert payload["database"] == "ok"
    assert payload["storage"] == "local"
    assert "time" in payload


def test_health_returns_503_when_database_is_unreachable(client, monkeypatch):
    def broken_execute(*args, **kwargs):
        raise RuntimeError("database is down")

    monkeypatch.setattr(db.session, "execute", broken_execute)
    monkeypatch.setattr(db.session, "rollback", lambda: None)

    response = client.get("/health")
    assert response.status_code == 503
    payload = response.get_json()
    assert payload["status"] == "unavailable"
    assert payload["database"] == "error"
