"""Care log routes: record, edit and delete care activities."""
from flask import Blueprint, abort, flash, redirect, request, url_for

from ..care import CARE_TYPES
from ..extensions import db
from ..models import CareLog, Plant
from ..validation import parse_care_log_form

care_logs_bp = Blueprint("care_logs", __name__)


def _get_log_or_404(log_id: int) -> CareLog:
    log = db.session.get(CareLog, log_id)
    if log is None:
        abort(404)
    return log


def _plant_detail_url(plant_id: int, anchor: str = "") -> str:
    url = url_for("plants.plant_detail", plant_id=plant_id)
    return f"{url}#{anchor}" if anchor else url


@care_logs_bp.post("/plants/<int:plant_id>/care-logs")
def create_care_log(plant_id: int):
    plant = db.session.get(Plant, plant_id)
    if plant is None:
        abort(404)

    data, errors = parse_care_log_form(request.form)
    if errors:
        for error in errors:
            flash(error, "error")
        return redirect(_plant_detail_url(plant.id, "care-log-form"))

    log = CareLog(plant_id=plant.id, **data)
    db.session.add(log)
    db.session.commit()
    flash(f'Recorded {CARE_TYPES[log.care_type].lower()} for "{plant.name}".')
    return redirect(_plant_detail_url(plant.id, "care-history"))


@care_logs_bp.post("/care-logs/<int:log_id>/edit")
def edit_care_log(log_id: int):
    log = _get_log_or_404(log_id)
    data, errors = parse_care_log_form(request.form)
    if errors:
        for error in errors:
            flash(error, "error")
        return redirect(_plant_detail_url(log.plant_id, "care-history"))

    for field, value in data.items():
        setattr(log, field, value)
    db.session.commit()
    flash("Care record updated.")
    return redirect(_plant_detail_url(log.plant_id, "care-history"))


@care_logs_bp.post("/care-logs/<int:log_id>/delete")
def delete_care_log(log_id: int):
    log = _get_log_or_404(log_id)
    plant_id = log.plant_id
    db.session.delete(log)
    db.session.commit()
    flash("Care record deleted.")
    return redirect(_plant_detail_url(plant_id, "care-history"))
