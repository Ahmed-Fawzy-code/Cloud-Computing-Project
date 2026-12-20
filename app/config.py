"""Application configuration for PlantRelay.

All settings come from environment variables (see .env.example). Sensible
defaults are provided for local development, but production deployments must
set APP_SECRET_KEY, POSTGRES_PASSWORD and the S3 settings.
"""
import os
from pathlib import Path
from urllib.parse import quote_plus

BASE_DIR = Path(__file__).resolve().parent.parent


def _database_uri() -> str:
    """Build the SQLAlchemy connection URL.

    DATABASE_URL wins when set. Otherwise the URL is assembled from the
    discrete DB_* variables, so passwords containing special characters work.
    """
    url = os.environ.get("DATABASE_URL", "").strip()
    if url:
        return url
    user = quote_plus(os.environ.get("DB_USER", "plantrelay"))
    password = quote_plus(os.environ.get("DB_PASSWORD", "plantrelay"))
    host = os.environ.get("DB_HOST", "db")
    port = os.environ.get("DB_PORT", "5432")
    name = os.environ.get("DB_NAME", "plantrelay")
    return f"postgresql+psycopg://{user}:{password}@{host}:{port}/{name}"


class Config:
    APP_ENV = os.environ.get("APP_ENV", "production")

    # Used by Flask to sign session cookies (flash messages, CSRF tokens).
    SECRET_KEY = os.environ.get("APP_SECRET_KEY", "dev-only-insecure-key-change-me")
    SESSION_COOKIE_HTTPONLY = True
    SESSION_COOKIE_SAMESITE = "Lax"

    SQLALCHEMY_DATABASE_URI = _database_uri()
    SQLALCHEMY_TRACK_MODIFICATIONS = False
    SQLALCHEMY_ENGINE_OPTIONS = {"pool_pre_ping": True, "pool_recycle": 300}

    MAX_UPLOAD_MB = int(os.environ.get("MAX_UPLOAD_MB", "5"))
    MAX_CONTENT_LENGTH = MAX_UPLOAD_MB * 1024 * 1024

    # Photo storage: "local" (disk / Docker volume / EBS bind mount) or "s3".
    STORAGE_BACKEND = os.environ.get("STORAGE_BACKEND", "local").strip().lower()
    UPLOAD_DIR = os.environ.get("UPLOAD_DIR", str(BASE_DIR / "uploads"))
    S3_BUCKET = os.environ.get("S3_BUCKET", "").strip()
    S3_PREFIX = os.environ.get("S3_PREFIX", "plants").strip("/") or "plants"
    AWS_REGION = os.environ.get("AWS_REGION", "us-east-1").strip()
    S3_PRESIGN_EXPIRY = int(os.environ.get("S3_PRESIGN_EXPIRY", "300"))
    S3_ENDPOINT_URL = os.environ.get("S3_ENDPOINT_URL", "").strip() or None
