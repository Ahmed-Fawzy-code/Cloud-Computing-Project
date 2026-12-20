"""Plant routes: register, view, edit, delete, and photo upload/history/restore."""
import logging
from datetime import datetime, timezone

from flask import (
    Blueprint,
    Response,
    abort,
    current_app,
    flash,
    redirect,
    render_template,
    request,
    url_for,
)
from sqlalchemy.exc import SQLAlchemyError

from ..care import CARE_TYPES, LIGHT_NEEDS, watering_status
from ..extensions import db
from ..images import validate_upload
from ..models import Plant
from ..storage import StorageError, get_storage
from ..validation import parse_plant_form

plants_bp = Blueprint("plants", __name__, url_prefix="/plants")
logger = logging.getLogger(__name__)


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
def _get_plant_or_404(plant_id: int) -> Plant:
    plant = db.session.get(Plant, plant_id)
    if plant is None:
        abort(404)
    return plant


def _blank_form_values() -> dict:
    return {
        "name": "",
        "species": "",
        "location": "",
        "light_needs": "medium",
        "watering_interval_days": 7,
        "acquired_on": "",
        "notes": "",
    }


def _form_values_from_plant(plant: Plant) -> dict:
    return {
        "name": plant.name,
        "species": plant.species or "",
        "location": plant.location or "",
        "light_needs": plant.light_needs or "medium",
        "watering_interval_days": plant.watering_interval_days,
        "acquired_on": plant.acquired_on.isoformat() if plant.acquired_on else "",
        "notes": plant.notes or "",
    }


def _form_values_from_request(form) -> dict:
    return {
        "name": form.get("name", ""),
        "species": form.get("species", ""),
        "location": form.get("location", ""),
        "light_needs": form.get("light_needs", "medium"),
        "watering_interval_days": form.get("watering_interval_days", ""),
        "acquired_on": form.get("acquired_on", ""),
        "notes": form.get("notes", ""),
    }


def _read_photo_upload(file_storage):
    """Read and validate an uploaded photo without storing it yet.

    Returns None when no file was chosen, otherwise a dict with the raw bytes.
    Raises ValueError when the file is not an acceptable image.
    """
    if file_storage is None or not (file_storage.filename or "").strip():
        return None
    filename = file_storage.filename.strip()
    data = file_storage.read()
    content_type, _extension = validate_upload(filename, data)
    return {"filename": filename[:255], "data": data, "content_type": content_type}


def _apply_photo(plant: Plant, photo: dict) -> None:
    """Store the photo and record its metadata on the plant (caller commits)."""
    storage = get_storage()
    key = storage.save_photo(plant.id, photo["data"], photo["content_type"])
    plant.photo_key = key
    plant.photo_content_type = photo["content_type"]
    plant.photo_original_name = photo["filename"]
    plant.photo_updated_at = datetime.now(timezone.utc)


def _render_form(mode: str, values: dict, errors: list, plant, status_code: int = 200):
    return (
        render_template(
            "plants/form.html",
            mode=mode,
            values=values,
            errors=errors,
            plant=plant,
            light_needs=LIGHT_NEEDS,
            max_upload_mb=current_app.config["MAX_UPLOAD_MB"],
        ),
        status_code,
    )


# ---------------------------------------------------------------------------
# Dashboard detail / create / edit / delete
# ---------------------------------------------------------------------------
@plants_bp.get("/<int:plant_id>")
def plant_detail(plant_id: int):
    plant = _get_plant_or_404(plant_id)
    logs = sorted(plant.care_logs, key=lambda log: (log.performed_at, log.id), reverse=True)
    log_edit_values = {
        log.id: {
            "care_type": log.care_type,
            "performed_by": log.performed_by,
            "performed_at": log.performed_at.strftime("%Y-%m-%dT%H:%M"),
            "notes": log.notes or "",
        }
        for log in logs
    }
    return render_template(
        "plants/detail.html",
        plant=plant,
        logs=logs,
        status=watering_status(plant),
        care_types=CARE_TYPES,
        light_needs=LIGHT_NEEDS,
        log_edit_values=log_edit_values,
        default_performed_at=datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M"),
    )


@plants_bp.route("/new", methods=["GET", "POST"])
def new_plant():
    if request.method == "GET":
        return _render_form("create", _blank_form_values(), [], None)

    values = _form_values_from_request(request.form)
    data, errors = parse_plant_form(request.form)
    photo = None
    if not errors:
        try:
            photo = _read_photo_upload(request.files.get("photo"))
        except ValueError as exc:
            errors.append(str(exc))
    if errors:
        return _render_form("create", values, errors, None, 400)

    plant = Plant(**data)
    db.session.add(plant)
    try:
        db.session.flush()  # assigns plant.id so the photo key can use it
        if photo is not None:
            _apply_photo(plant, photo)
        db.session.commit()
    except StorageError:
        db.session.rollback()
        logger.exception("Photo storage failed while registering a plant")
        errors.append("The photo could not be saved right now. Please try again in a moment.")
        return _render_form("create", values, errors, None, 503)
    except SQLAlchemyError:
        db.session.rollback()
        raise

    flash(f'"{plant.name}" was registered.')
    return redirect(url_for("plants.plant_detail", plant_id=plant.id))


@plants_bp.route("/<int:plant_id>/edit", methods=["GET", "POST"])
def edit_plant(plant_id: int):
    plant = _get_plant_or_404(plant_id)
    if request.method == "GET":
        return _render_form("edit", _form_values_from_plant(plant), [], plant)

    values = _form_values_from_request(request.form)
    data, errors = parse_plant_form(request.form)
    photo = None
    if not errors:
        try:
            photo = _read_photo_upload(request.files.get("photo"))
        except ValueError as exc:
            errors.append(str(exc))
    if errors:
        return _render_form("edit", values, errors, plant, 400)

    for field, value in data.items():
        setattr(plant, field, value)
    try:
        if photo is not None:
            _apply_photo(plant, photo)
        db.session.commit()
    except StorageError:
        db.session.rollback()
        logger.exception("Photo storage failed while editing plant %s", plant.id)
        errors.append("The photo could not be saved right now. No changes were saved. Please try again.")
        return _render_form("edit", values, errors, plant, 503)
    except SQLAlchemyError:
        db.session.rollback()
        raise

    flash(f'"{plant.name}" was updated.')
    return redirect(url_for("plants.plant_detail", plant_id=plant.id))


@plants_bp.post("/<int:plant_id>/delete")
def delete_plant(plant_id: int):
    plant = _get_plant_or_404(plant_id)
    name = plant.name
    try:
        get_storage().delete_plant_photos(plant.id)
    except StorageError:
        logger.exception("Could not delete photos for plant %s", plant.id)
        flash(
            "The plant was not deleted because its photos could not be removed from storage. Please try again.",
            "error",
        )
        return redirect(url_for("plants.plant_detail", plant_id=plant.id))
    db.session.delete(plant)  # care logs are removed by cascade
    db.session.commit()
    flash(f'"{name}" and its care history were deleted.')
    return redirect(url_for("main.index"))


# ---------------------------------------------------------------------------
# Photos
# ---------------------------------------------------------------------------
@plants_bp.get("/<int:plant_id>/photo")
def plant_photo(plant_id: int):
    """Return the plant's current photo.

    Local backend: the app streams the file from disk.
    S3 backend:   the app redirects to a short-lived presigned S3 URL, so the
                  bucket itself stays private (Block Public Access stays on).
    """
    plant = _get_plant_or_404(plant_id)
    if not plant.photo_key:
        abort(404)
    storage = get_storage()

    if storage.backend_name == "s3":
        try:
            url = storage.presigned_url(plant.id)
        except StorageError:
            logger.exception("Could not create presigned URL for plant %s", plant.id)
            abort(503)
        response = redirect(url, code=302)
        response.headers["Cache-Control"] = "no-store"
        return response

    photo = storage.read_current(plant.id)
    if photo is None:
        abort(404)
    data, content_type = photo
    response = Response(data, mimetype=content_type)
    response.headers["Cache-Control"] = "private, max-age=60"
    return response


@plants_bp.get("/<int:plant_id>/photo/history")
def photo_history(plant_id: int):
    plant = _get_plant_or_404(plant_id)
    versions = []
    error = None
    if plant.photo_key:
        try:
            versions = get_storage().list_versions(plant.id)
        except StorageError:
            logger.exception("Could not list photo versions for plant %s", plant.id)
            error = "Photo history is not available right now. Please try again shortly."
    return render_template(
        "plants/photo_history.html",
        plant=plant,
        versions=versions,
        error=error,
        storage_backend=get_storage().backend_name,
    )


@plants_bp.post("/<int:plant_id>/photo/restore")
def restore_photo_version(plant_id: int):
    plant = _get_plant_or_404(plant_id)
    if not plant.photo_key:
        flash("This plant has no photo to restore.", "error")
        return redirect(url_for("plants.edit_plant", plant_id=plant.id))

    version_id = (request.form.get("version_id") or "").strip()
    try:
        content_type = get_storage().restore_version(plant.id, version_id)
    except StorageError as exc:
        logger.exception("Could not restore photo version for plant %s", plant.id)
        flash(f"That photo version could not be restored: {exc}", "error")
        return redirect(url_for("plants.photo_history", plant_id=plant.id))

    plant.photo_content_type = content_type
    plant.photo_updated_at = datetime.now(timezone.utc)
    db.session.commit()
    flash(
        "The selected version is now the current photo. The previously current photo is still kept in history."
    )
    return redirect(url_for("plants.photo_history", plant_id=plant.id))
