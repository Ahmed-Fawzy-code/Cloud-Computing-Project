"""PlantRelay application factory.

Creates and wires the Flask application: configuration, database, CSRF
protection, photo storage, blueprints, template helpers, error handlers and
basic security headers.
"""
import logging
from datetime import datetime, timezone
from pathlib import Path
from urllib.parse import urlparse

from flask import Flask, flash, redirect, render_template, request, url_for
from flask_wtf.csrf import CSRFError
from werkzeug.exceptions import RequestEntityTooLarge

from .config import Config
from .extensions import csrf, db
from .storage import build_storage

# Values that must never be used in a real deployment.
PLACEHOLDER_SECRET_KEYS = {
    "",
    "dev-only-insecure-key-change-me",
    "replace-with-a-long-random-value",
}


def create_app(config_overrides: dict | None = None) -> Flask:
    app = Flask(__name__)
    app.config.from_object(Config)
    if config_overrides:
        app.config.update(config_overrides)

    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s %(levelname)s %(name)s: %(message)s",
    )

    if app.config["SECRET_KEY"] in PLACEHOLDER_SECRET_KEYS:
        app.logger.warning(
            "APP_SECRET_KEY is a placeholder. Set a long random value in .env before deploying."
        )

    db.init_app(app)
    csrf.init_app(app)

    # Photo storage backend (local disk or Amazon S3), created once per app.
    app.extensions["storage"] = build_storage(app.config)
    if app.extensions["storage"].backend_name == "local":
        Path(app.config["UPLOAD_DIR"]).mkdir(parents=True, exist_ok=True)

    from . import models  # noqa: F401  (registers the models with SQLAlchemy)

    from .routes.care_logs import care_logs_bp
    from .routes.main import main_bp
    from .routes.plants import plants_bp

    app.register_blueprint(main_bp)
    app.register_blueprint(plants_bp)
    app.register_blueprint(care_logs_bp)

    _register_template_helpers(app)
    _register_error_handlers(app)
    _register_security_headers(app)
    return app


def format_datetime_utc(value) -> str:
    """Template filter: '17 Dec 2026, 14:05 UTC'."""
    if value is None:
        return "—"
    if value.tzinfo is None:
        value = value.replace(tzinfo=timezone.utc)
    value = value.astimezone(timezone.utc)
    return f"{value.day} {value.strftime('%b %Y, %H:%M')} UTC"


def format_date(value) -> str:
    """Template filter: '17 Dec 2026'."""
    if value is None:
        return "—"
    return f"{value.day} {value.strftime('%b %Y')}"


def _register_template_helpers(app: Flask) -> None:
    app.jinja_env.filters["dt"] = format_datetime_utc
    app.jinja_env.filters["d"] = format_date

    @app.context_processor
    def inject_globals():
        return {"current_year": datetime.now(timezone.utc).year}


def _register_error_handlers(app: Flask) -> None:
    @app.errorhandler(404)
    def not_found(_error):
        return (
            render_template(
                "errors/error.html",
                code=404,
                title="Page not found",
                message="The page or plant you were looking for does not exist.",
            ),
            404,
        )

    @app.errorhandler(413)
    def too_large(_error):
        flash(
            f"That photo is too large. The maximum size is {app.config['MAX_UPLOAD_MB']} MB.",
            "error",
        )
        # Only redirect back to our own pages (never to an external Referer).
        target = url_for("main.index")
        referrer = request.referrer
        if referrer and urlparse(referrer).netloc == request.host:
            target = referrer
        return redirect(target, code=303)

    @app.errorhandler(CSRFError)
    def csrf_error(_error):
        return (
            render_template(
                "errors/error.html",
                code=400,
                title="Form could not be verified",
                message="Your session may have expired. Please go back, reload the page and try again.",
            ),
            400,
        )

    @app.errorhandler(500)
    def server_error(_error):
        db.session.rollback()
        return (
            render_template(
                "errors/error.html",
                code=500,
                title="Something went wrong",
                message="An unexpected error occurred. Please try again in a moment.",
            ),
            500,
        )


def _register_security_headers(app: Flask) -> None:
    @app.after_request
    def add_security_headers(response):
        response.headers.setdefault("X-Content-Type-Options", "nosniff")
        response.headers.setdefault("X-Frame-Options", "DENY")
        response.headers.setdefault("Referrer-Policy", "same-origin")
        response.headers.setdefault(
            "Content-Security-Policy",
            "default-src 'self'; img-src 'self' data: https:; style-src 'self'; "
            "script-src 'self'; form-action 'self'; frame-ancestors 'none'; base-uri 'self'",
        )
        return response
