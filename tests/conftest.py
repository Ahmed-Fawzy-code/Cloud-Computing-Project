"""Pytest fixtures for PlantRelay.

Integration tests run against a real PostgreSQL database (the db Compose
service). A separate database named "<POSTGRES_DB>_test" is created and its
tables are recreated for every test, so application data is never touched.
"""
import os
from urllib.parse import quote_plus

import pytest
from sqlalchemy import create_engine, text
from sqlalchemy.engine import make_url

from app import create_app
from app.extensions import db as _db


def _base_database_url() -> str:
    base = os.environ.get("DATABASE_URL", "").strip()
    if base:
        return base
    user = quote_plus(os.environ.get("DB_USER", "plantrelay"))
    password = quote_plus(os.environ.get("DB_PASSWORD", "plantrelay"))
    host = os.environ.get("DB_HOST", "db")
    port = os.environ.get("DB_PORT", "5432")
    name = os.environ.get("DB_NAME", "plantrelay")
    return f"postgresql+psycopg://{user}:{password}@{host}:{port}/{name}"


def _test_database_url() -> str:
    explicit = os.environ.get("TEST_DATABASE_URL", "").strip()
    if explicit:
        return explicit
    url = make_url(_base_database_url())
    return url.set(database=f"{url.database}_test").render_as_string(hide_password=False)


def _ensure_database_exists(url_string: str) -> None:
    url = make_url(url_string)
    admin_engine = create_engine(url.set(database="postgres"), isolation_level="AUTOCOMMIT")
    try:
        with admin_engine.connect() as connection:
            exists = connection.execute(
                text("SELECT 1 FROM pg_database WHERE datname = :name"),
                {"name": url.database},
            ).scalar()
            if not exists:
                connection.execute(text(f'CREATE DATABASE "{url.database}"'))
    finally:
        admin_engine.dispose()


@pytest.fixture(scope="session")
def database_url():
    url = _test_database_url()
    _ensure_database_exists(url)
    return url


@pytest.fixture()
def app(database_url, tmp_path):
    application = create_app(
        {
            "TESTING": True,
            "APP_ENV": "test",
            "SECRET_KEY": "test-secret-key-not-used-in-production",
            "WTF_CSRF_ENABLED": False,
            "SQLALCHEMY_DATABASE_URI": database_url,
            "STORAGE_BACKEND": "local",
            "UPLOAD_DIR": str(tmp_path / "uploads"),
            "MAX_UPLOAD_MB": 1,
            "MAX_CONTENT_LENGTH": 1 * 1024 * 1024,
        }
    )
    with application.app_context():
        _db.drop_all()
        _db.create_all()
        yield application
        _db.session.remove()
        _db.drop_all()


@pytest.fixture()
def client(app):
    return app.test_client()


@pytest.fixture()
def make_plant(client):
    """Register a plant through the real HTTP route and return its id."""

    def _make(name: str = "Basil", **overrides) -> int:
        from tests.helpers import plant_form

        data = plant_form(name=name, **overrides)
        response = client.post("/plants/new", data=data, content_type="multipart/form-data")
        assert response.status_code == 302, response.get_data(as_text=True)[:600]
        return int(response.headers["Location"].rstrip("/").split("/")[-1])

    return _make
