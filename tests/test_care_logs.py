"""Integration tests for care log create/edit/delete and care history."""
from datetime import datetime, timedelta, timezone

from app.extensions import db
from app.models import CareLog


def count_logs() -> int:
    return db.session.scalar(db.select(db.func.count(CareLog.id))) or 0


def test_add_care_log_and_show_history(client, app, make_plant):
    plant_id = make_plant()
    response = client.post(
        f"/plants/{plant_id}/care-logs",
        data={
            "care_type": "watering",
            "performed_by": "Belal",
            "performed_at": "2026-12-17T09:30",
            "notes": "250 ml, soil was dry",
        },
    )
    assert response.status_code == 302
    assert response.headers["Location"].endswith(f"/plants/{plant_id}#care-history")

    with app.app_context():
        log = db.session.scalars(db.select(CareLog)).one()
        assert log.plant_id == plant_id
        assert log.care_type == "watering"
        assert log.performed_by == "Belal"
        assert log.performed_at.astimezone(timezone.utc) == datetime(2026, 12, 17, 9, 30, tzinfo=timezone.utc)
        assert log.notes == "250 ml, soil was dry"

    page = client.get(f"/plants/{plant_id}").get_data(as_text=True)
    assert "Recorded watering" in page
    assert "Belal" in page
    assert "17 Dec 2026, 09:30 UTC" in page
    assert "250 ml, soil was dry" in page
    assert "No care has been recorded yet" not in page


def test_watering_log_updates_watering_status(client, app, make_plant):
    plant_id = make_plant(watering_interval_days="5")
    today = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M")
    client.post(
        f"/plants/{plant_id}/care-logs",
        data={"care_type": "watering", "performed_by": "Belal", "performed_at": today},
    )
    detail = client.get(f"/plants/{plant_id}").get_data(as_text=True)
    assert "Next watering in 5 days" in detail
    assert "No watering logged yet" not in detail


def test_overdue_status_shown_for_old_watering(client, app, make_plant):
    plant_id = make_plant(watering_interval_days="5")
    old_day = (datetime.now(timezone.utc) - timedelta(days=10)).strftime("%Y-%m-%dT%H:%M")
    client.post(
        f"/plants/{plant_id}/care-logs",
        data={"care_type": "watering", "performed_by": "Belal", "performed_at": old_day},
    )
    detail = client.get(f"/plants/{plant_id}").get_data(as_text=True)
    assert "Watering overdue by 5 days" in detail


def test_edit_care_log(client, app, make_plant):
    plant_id = make_plant()
    client.post(
        f"/plants/{plant_id}/care-logs",
        data={"care_type": "watering", "performed_by": "Belal", "performed_at": "2026-12-17T09:30", "notes": "250 ml"},
    )
    with app.app_context():
        log_id = db.session.scalars(db.select(CareLog)).one().id

    response = client.post(
        f"/care-logs/{log_id}/edit",
        data={
            "care_type": "fertilizing",
            "performed_by": "Ahmed",
            "performed_at": "2026-12-16T18:00",
            "notes": "Half dose of liquid fertilizer",
        },
    )
    assert response.status_code == 302
    assert response.headers["Location"].endswith(f"/plants/{plant_id}#care-history")

    with app.app_context():
        log = db.session.get(CareLog, log_id)
        assert log.care_type == "fertilizing"
        assert log.performed_by == "Ahmed"
        assert log.notes == "Half dose of liquid fertilizer"
        assert log.performed_at.astimezone(timezone.utc) == datetime(2026, 12, 16, 18, 0, tzinfo=timezone.utc)

    page = client.get(f"/plants/{plant_id}").get_data(as_text=True)
    assert "Care record updated." in page
    assert "Fertilizing" in page
    assert "Half dose of liquid fertilizer" in page


def test_invalid_care_log_is_rejected_with_flash_messages(client, app, make_plant):
    plant_id = make_plant()
    response = client.post(
        f"/plants/{plant_id}/care-logs",
        data={"care_type": "teleporting", "performed_by": "", "performed_at": "not-a-date"},
    )
    assert response.status_code == 302
    assert response.headers["Location"].endswith("#care-log-form")
    with app.app_context():
        assert count_logs() == 0

    page = client.get(f"/plants/{plant_id}").get_data(as_text=True)
    assert "Choose a valid care activity." in page
    assert "Enter who performed the care." in page
    assert "Enter a valid date and time for the care activity." in page


def test_invalid_edit_keeps_original_record(client, app, make_plant):
    plant_id = make_plant()
    client.post(
        f"/plants/{plant_id}/care-logs",
        data={"care_type": "watering", "performed_by": "Belal", "performed_at": "2026-12-17T09:30"},
    )
    with app.app_context():
        log_id = db.session.scalars(db.select(CareLog)).one().id

    response = client.post(f"/care-logs/{log_id}/edit", data={"care_type": "", "performed_by": ""})
    assert response.status_code == 302
    with app.app_context():
        log = db.session.get(CareLog, log_id)
        assert log.care_type == "watering"
        assert log.performed_by == "Belal"


def test_delete_care_log(client, app, make_plant):
    plant_id = make_plant()
    client.post(
        f"/plants/{plant_id}/care-logs",
        data={"care_type": "watering", "performed_by": "Belal"},
    )
    with app.app_context():
        log_id = db.session.scalars(db.select(CareLog)).one().id

    response = client.post(f"/care-logs/{log_id}/delete")
    assert response.status_code == 302
    assert response.headers["Location"].endswith(f"/plants/{plant_id}#care-history")
    with app.app_context():
        assert db.session.get(CareLog, log_id) is None
    page = client.get(f"/plants/{plant_id}").get_data(as_text=True)
    assert "Care record deleted." in page
    assert "No care has been recorded yet" in page


def test_care_logs_are_listed_newest_first(client, app, make_plant):
    plant_id = make_plant()
    client.post(
        f"/plants/{plant_id}/care-logs",
        data={"care_type": "pruning", "performed_by": "Older entry", "performed_at": "2026-12-01T08:00"},
    )
    client.post(
        f"/plants/{plant_id}/care-logs",
        data={"care_type": "misting", "performed_by": "Newer entry", "performed_at": "2026-12-15T08:00"},
    )
    body = client.get(f"/plants/{plant_id}").get_data(as_text=True)
    assert body.index("Newer entry") < body.index("Older entry")


def test_unknown_care_log_returns_404(client):
    assert client.post("/care-logs/999/edit", data={"care_type": "watering", "performed_by": "X"}).status_code == 404
    assert client.post("/care-logs/999/delete").status_code == 404
    assert client.post("/plants/999/care-logs", data={"care_type": "watering", "performed_by": "X"}).status_code == 404
