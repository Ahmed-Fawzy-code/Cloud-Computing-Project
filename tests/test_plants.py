"""Integration tests for plant registration, editing, photos and deletion."""
import io
from datetime import date

import pytest

from app.extensions import db
from app.models import CareLog, Plant
from tests.helpers import plant_form, make_png


def count_plants() -> int:
    return db.session.scalar(db.select(db.func.count(Plant.id))) or 0


def plant_id_from(response) -> int:
    return int(response.headers["Location"].rstrip("/").split("/")[-1])


def test_dashboard_shows_empty_state(client):
    response = client.get("/")
    assert response.status_code == 200
    body = response.get_data(as_text=True)
    assert "No plants registered yet" in body
    assert "Register your first plant" in body


def test_register_plant_without_photo(client, app):
    response = client.post("/plants/new", data=plant_form(), content_type="multipart/form-data")
    assert response.status_code == 302

    with app.app_context():
        plant = db.session.scalars(db.select(Plant)).one()
        assert plant.name == "Basil"
        assert plant.species == "Ocimum basilicum"
        assert plant.location == "Club room window"
        assert plant.light_needs == "bright"
        assert plant.watering_interval_days == 5
        assert plant.acquired_on == date(2026, 1, 10)
        assert plant.notes == "Keep soil slightly moist."
        assert plant.photo_key is None
        assert plant.has_photo is False
        plant_id = plant.id

    assert response.headers["Location"].endswith(f"/plants/{plant_id}")

    detail = client.get(f"/plants/{plant_id}")
    assert detail.status_code == 200
    body = detail.get_data(as_text=True)
    assert "Basil" in body
    assert "Ocimum basilicum" in body
    assert "No watering logged yet" in body
    assert "No photo yet" in body
    assert "was registered" in body  # flash message after redirect

    dashboard = client.get("/").get_data(as_text=True)
    assert "Basil" in dashboard
    assert "No watering logged yet" in dashboard
    assert "No plants registered yet" not in dashboard


def test_register_plant_with_photo(client, app):
    image = make_png((12, 140, 60))
    data = plant_form()
    data["photo"] = (io.BytesIO(image), "basil.png")
    response = client.post("/plants/new", data=data, content_type="multipart/form-data")
    assert response.status_code == 302
    plant_id = plant_id_from(response)

    with app.app_context():
        plant = db.session.get(Plant, plant_id)
        assert plant.photo_key == f"plants/{plant_id}/photo"
        assert plant.photo_content_type == "image/png"
        assert plant.photo_original_name == "basil.png"
        assert plant.photo_updated_at is not None
        assert plant.has_photo is True

    photo = client.get(f"/plants/{plant_id}/photo")
    assert photo.status_code == 200
    assert photo.mimetype == "image/png"
    assert photo.data == image
    assert photo.headers["X-Content-Type-Options"] == "nosniff"

    detail = client.get(f"/plants/{plant_id}").get_data(as_text=True)
    assert "Photo history" in detail
    assert f"/plants/{plant_id}/photo" in detail


@pytest.mark.parametrize(
    "overrides, expected_message",
    [
        ({"name": "   "}, "Plant name is required."),
        ({"watering_interval_days": "0"}, "Watering interval must be between 1 and 365 days."),
        ({"watering_interval_days": "abc"}, "Watering interval must be a whole number of days (1-365)."),
        ({"acquired_on": "2999-01-01"}, "Acquired date cannot be in the future."),
        ({"light_needs": "moonlight"}, "Choose a valid light requirement."),
        ({"notes": "n" * 2001}, "Notes must be 2000 characters or fewer."),
    ],
)
def test_register_plant_validation_errors(client, app, overrides, expected_message):
    response = client.post(
        "/plants/new", data=plant_form(**overrides), content_type="multipart/form-data"
    )
    assert response.status_code == 400
    body = response.get_data(as_text=True)
    assert expected_message in body
    assert "Register a plant" in body  # the form is shown again
    with app.app_context():
        assert count_plants() == 0


def test_validation_error_keeps_entered_values(client):
    response = client.post(
        "/plants/new",
        data=plant_form(name="", location="Science building lobby", notes="South-facing window"),
        content_type="multipart/form-data",
    )
    assert response.status_code == 400
    body = response.get_data(as_text=True)
    assert "Science building lobby" in body
    assert "South-facing window" in body


@pytest.mark.parametrize(
    "filename, payload, expected_message",
    [
        ("notes.txt", b"hello", "Photo must be a JPG, PNG or WebP image."),
        ("logo.svg", b'<svg xmlns="http://www.w3.org/2000/svg"></svg>', "Photo must be a JPG, PNG or WebP image."),
        ("fake.png", b"<html>not an image</html>", "The selected file is not a valid JPG, PNG or WebP image."),
        ("picture.jpg", make_png(), "The file extension does not match the actual image format."),
        ("empty.png", b"", "The selected photo file is empty."),
    ],
)
def test_register_plant_rejects_invalid_photo(client, app, filename, payload, expected_message):
    data = plant_form()
    data["photo"] = (io.BytesIO(payload), filename)
    response = client.post("/plants/new", data=data, content_type="multipart/form-data")
    assert response.status_code == 400
    assert expected_message in response.get_data(as_text=True)
    with app.app_context():
        assert count_plants() == 0


def test_upload_too_large_is_rejected(client, app):
    oversized = make_png() + b"\x00" * (1024 * 1024 + 2048)
    data = plant_form()
    data["photo"] = (io.BytesIO(oversized), "huge.png")
    response = client.post(
        "/plants/new",
        data=data,
        content_type="multipart/form-data",
        headers={"Referer": "http://localhost/plants/new"},
    )
    assert response.status_code == 303
    assert response.headers["Location"].endswith("/plants/new")

    page = client.get("/plants/new").get_data(as_text=True)
    assert "That photo is too large. The maximum size is 1 MB." in page
    with app.app_context():
        assert count_plants() == 0


def test_edit_plant_updates_fields(client, app, make_plant):
    plant_id = make_plant()

    form = client.get(f"/plants/{plant_id}/edit")
    assert form.status_code == 200
    assert "Edit Basil" in form.get_data(as_text=True)
    assert "Club room window" in form.get_data(as_text=True)

    response = client.post(
        f"/plants/{plant_id}/edit",
        data=plant_form(name="Thai Basil", species="", watering_interval_days="10", notes=""),
        content_type="multipart/form-data",
    )
    assert response.status_code == 302
    assert response.headers["Location"].endswith(f"/plants/{plant_id}")

    with app.app_context():
        plant = db.session.get(Plant, plant_id)
        assert plant.name == "Thai Basil"
        assert plant.species is None
        assert plant.notes is None
        assert plant.watering_interval_days == 10

    detail = client.get(f"/plants/{plant_id}").get_data(as_text=True)
    assert "Thai Basil" in detail
    assert "was updated" in detail


def test_edit_plant_validation_error_keeps_original(client, app, make_plant):
    plant_id = make_plant(name="Basil")
    response = client.post(
        f"/plants/{plant_id}/edit",
        data=plant_form(name="", watering_interval_days="0"),
        content_type="multipart/form-data",
    )
    assert response.status_code == 400
    assert "Plant name is required." in response.get_data(as_text=True)
    with app.app_context():
        plant = db.session.get(Plant, plant_id)
        assert plant.name == "Basil"
        assert plant.watering_interval_days == 5


def test_edit_plant_rejects_invalid_photo_and_saves_nothing(client, app, make_plant):
    plant_id = make_plant(name="Basil")
    data = plant_form(name="Changed name")
    data["photo"] = (io.BytesIO(b"not an image"), "bad.png")
    response = client.post(f"/plants/{plant_id}/edit", data=data, content_type="multipart/form-data")
    assert response.status_code == 400
    assert "The selected file is not a valid JPG, PNG or WebP image." in response.get_data(as_text=True)
    with app.app_context():
        plant = db.session.get(Plant, plant_id)
        assert plant.name == "Basil"
        assert plant.photo_key is None


def test_replace_photo_keeps_previous_version_and_restore(client, app, make_plant):
    plant_id = make_plant()
    first = make_png((10, 120, 40))
    second = make_png((200, 30, 30))

    response = client.post(
        f"/plants/{plant_id}/edit",
        data={**plant_form(), "photo": (io.BytesIO(first), "first.png")},
        content_type="multipart/form-data",
    )
    assert response.status_code == 302
    assert client.get(f"/plants/{plant_id}/photo").data == first

    response = client.post(
        f"/plants/{plant_id}/edit",
        data={**plant_form(), "photo": (io.BytesIO(second), "second.png")},
        content_type="multipart/form-data",
    )
    assert response.status_code == 302
    assert client.get(f"/plants/{plant_id}/photo").data == second

    storage = app.extensions["storage"]
    versions = storage.list_versions(plant_id)
    assert len(versions) == 2
    assert versions[0].is_current and not versions[1].is_current
    old_version_id = versions[1].version_id

    history = client.get(f"/plants/{plant_id}/photo/history")
    assert history.status_code == 200
    body = history.get_data(as_text=True)
    assert "Versions" in body
    assert "Current" in body
    assert "Previous" in body
    assert "Restore" in body
    assert old_version_id in body

    restore = client.post(f"/plants/{plant_id}/photo/restore", data={"version_id": old_version_id})
    assert restore.status_code == 302
    assert restore.headers["Location"].endswith(f"/plants/{plant_id}/photo/history")
    assert client.get(f"/plants/{plant_id}/photo").data == first

    versions = storage.list_versions(plant_id)
    assert len(versions) == 3
    assert versions[0].is_current
    assert versions[0].version_id != old_version_id

    page = client.get(f"/plants/{plant_id}/photo/history").get_data(as_text=True)
    assert "now the current photo" in page


def test_restore_unknown_or_malformed_version_is_rejected(client, app, make_plant):
    plant_id = make_plant()
    client.post(
        f"/plants/{plant_id}/edit",
        data={**plant_form(), "photo": (io.BytesIO(make_png()), "only.png")},
        content_type="multipart/form-data",
    )
    storage = app.extensions["storage"]
    before = storage.list_versions(plant_id)

    for bad_version in ["99999999999999999999", "../../etc/passwd", "abc"]:
        response = client.post(f"/plants/{plant_id}/photo/restore", data={"version_id": bad_version})
        assert response.status_code == 302
        assert "could not be restored" in client.get(f"/plants/{plant_id}/photo/history").get_data(as_text=True)

    assert len(storage.list_versions(plant_id)) == len(before)


def test_photo_routes_return_404_when_no_photo(client, make_plant):
    plant_id = make_plant()
    assert client.get(f"/plants/{plant_id}/photo").status_code == 404
    history = client.get(f"/plants/{plant_id}/photo/history")
    assert history.status_code == 200
    assert "No photos stored" in history.get_data(as_text=True)


def test_delete_plant_removes_care_logs_and_photos(client, app, make_plant):
    plant_id = make_plant()
    client.post(
        f"/plants/{plant_id}/edit",
        data={**plant_form(), "photo": (io.BytesIO(make_png()), "p.png")},
        content_type="multipart/form-data",
    )
    client.post(
        f"/plants/{plant_id}/care-logs",
        data={"care_type": "watering", "performed_by": "Belal", "notes": "250 ml"},
    )
    storage = app.extensions["storage"]
    assert storage.read_current(plant_id) is not None

    response = client.post(f"/plants/{plant_id}/delete")
    assert response.status_code == 302
    assert response.headers["Location"].endswith("/")

    with app.app_context():
        assert db.session.get(Plant, plant_id) is None
        assert db.session.scalar(db.select(db.func.count(CareLog.id))) == 0
    assert storage.read_current(plant_id) is None
    assert storage.list_versions(plant_id) == []

    # The dashboard is requested first so the flash message is still queued.
    assert "were deleted" in client.get("/").get_data(as_text=True)
    assert client.get(f"/plants/{plant_id}").status_code == 404


def test_unknown_plant_returns_404_page(client):
    for path in ["/plants/999", "/plants/999/edit", "/plants/999/photo", "/plants/999/photo/history"]:
        response = client.get(path)
        assert response.status_code == 404
        assert "Page not found" in response.get_data(as_text=True)


def test_dashboard_orders_most_urgent_plant_first(client, app, make_plant):
    from datetime import datetime, timedelta, timezone

    overdue_id = make_plant(name="Overdue fern", watering_interval_days="3")
    healthy_id = make_plant(name="Healthy cactus", watering_interval_days="30")
    overdue_day = (datetime.now(timezone.utc) - timedelta(days=10)).strftime("%Y-%m-%dT%H:%M")
    today = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M")
    client.post(f"/plants/{overdue_id}/care-logs", data={"care_type": "watering", "performed_by": "Belal", "performed_at": overdue_day})
    client.post(f"/plants/{healthy_id}/care-logs", data={"care_type": "watering", "performed_by": "Belal", "performed_at": today})

    body = client.get("/").get_data(as_text=True)
    assert body.index("Overdue fern") < body.index("Healthy cactus")
    assert "Watering overdue by 7 days" in body
    assert "Next watering in 30 days" in body
