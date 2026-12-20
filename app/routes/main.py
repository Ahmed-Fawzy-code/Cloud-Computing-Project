"""Dashboard and health check routes."""
from datetime import datetime, timezone

from flask import Blueprint, current_app, jsonify, render_template
from sqlalchemy import text

from ..care import watering_status
from ..extensions import db
from ..models import CareLog, Plant

main_bp = Blueprint("main", __name__)


@main_bp.get("/")
def index():
    """Dashboard: every plant as a card, most urgent watering first."""
    plants = db.session.scalars(db.select(Plant).order_by(Plant.name)).all()
    cards = [{"plant": plant, "status": watering_status(plant)} for plant in plants]
    cards.sort(key=lambda card: (card["status"]["sort_key"], card["plant"].name.lower()))
    needs_attention = sum(
        1 for card in cards if card["status"]["state"] in {"never", "due", "overdue"}
    )
    care_log_count = db.session.scalar(db.select(db.func.count(CareLog.id))) or 0
    return render_template(
        "index.html",
        cards=cards,
        plant_count=len(cards),
        needs_attention=needs_attention,
        care_log_count=care_log_count,
    )


@main_bp.get("/health")
def health():
    """Readiness check used by the Docker health check and by operators."""
    try:
        db.session.execute(text("SELECT 1"))
    except Exception:  # noqa: BLE001 - any database failure means "unavailable"
        db.session.rollback()
        return (
            jsonify(
                {
                    "status": "unavailable",
                    "database": "error",
                    "time": datetime.now(timezone.utc).isoformat(timespec="seconds"),
                }
            ),
            503,
        )
    return jsonify(
        {
            "status": "ok",
            "database": "ok",
            "storage": current_app.extensions["storage"].backend_name,
            "time": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        }
    )
