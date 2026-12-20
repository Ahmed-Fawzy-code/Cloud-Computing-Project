"""Unit tests for plant and care-log form validation."""
from datetime import date, datetime, timezone

from app.validation import parse_care_log_form, parse_datetime_utc, parse_plant_form
from tests.helpers import plant_form


def test_valid_plant_form_is_cleaned():
    data, errors = parse_plant_form(plant_form(name="  Basil  ", species="  ", notes="  "))
    assert errors == []
    assert data["name"] == "Basil"
    assert data["species"] is None
    assert data["notes"] is None
    assert data["light_needs"] == "bright"
    assert data["watering_interval_days"] == 5
    assert data["acquired_on"] == date(2026, 1, 10)


def test_minimal_plant_form_uses_defaults():
    data, errors = parse_plant_form({"name": "Mint", "watering_interval_days": "7"})
    assert errors == []
    assert data["light_needs"] == "medium"
    assert data["species"] is None
    assert data["acquired_on"] is None


def test_missing_name_is_rejected():
    _data, errors = parse_plant_form(plant_form(name="   "))
    assert "Plant name is required." in errors


def test_name_too_long_is_rejected():
    _data, errors = parse_plant_form(plant_form(name="x" * 101))
    assert "Plant name must be 100 characters or fewer." in errors


def test_interval_must_be_in_range():
    _data, errors = parse_plant_form(plant_form(watering_interval_days="0"))
    assert "Watering interval must be between 1 and 365 days." in errors
    _data, errors = parse_plant_form(plant_form(watering_interval_days="366"))
    assert "Watering interval must be between 1 and 365 days." in errors


def test_interval_must_be_a_number():
    _data, errors = parse_plant_form(plant_form(watering_interval_days="weekly"))
    assert "Watering interval must be a whole number of days (1-365)." in errors


def test_acquired_date_cannot_be_in_the_future_or_invalid():
    _data, errors = parse_plant_form(plant_form(acquired_on="2999-01-01"))
    assert "Acquired date cannot be in the future." in errors
    _data, errors = parse_plant_form(plant_form(acquired_on="10/01/2026"))
    assert "Acquired date must be a valid date (YYYY-MM-DD)." in errors


def test_invalid_light_is_rejected():
    _data, errors = parse_plant_form(plant_form(light_needs="moonlight"))
    assert "Choose a valid light requirement." in errors


def test_notes_too_long_is_rejected():
    _data, errors = parse_plant_form(plant_form(notes="n" * 2001))
    assert "Notes must be 2000 characters or fewer." in errors


def test_parse_datetime_utc_handles_naive_and_aware_values():
    assert parse_datetime_utc("2026-12-17T09:30") == datetime(2026, 12, 17, 9, 30, tzinfo=timezone.utc)
    assert parse_datetime_utc("2026-12-17T11:30:00+02:00") == datetime(2026, 12, 17, 9, 30, tzinfo=timezone.utc)
    assert parse_datetime_utc("2026-12-17T09:30:45.123456") == datetime(2026, 12, 17, 9, 30, 45, tzinfo=timezone.utc)
    assert parse_datetime_utc("not a date") is None
    assert parse_datetime_utc("") is None


def test_valid_care_log_form():
    data, errors = parse_care_log_form(
        {"care_type": "watering", "performed_by": " Belal ", "performed_at": "2026-12-17T09:30", "notes": " 250 ml "}
    )
    assert errors == []
    assert data == {
        "care_type": "watering",
        "performed_by": "Belal",
        "performed_at": datetime(2026, 12, 17, 9, 30, tzinfo=timezone.utc),
        "notes": "250 ml",
    }


def test_empty_performed_at_defaults_to_now():
    now = datetime(2026, 12, 17, 12, 0, 5, 123456, tzinfo=timezone.utc)
    data, errors = parse_care_log_form({"care_type": "pruning", "performed_by": "Ahmed", "performed_at": ""}, now=now)
    assert errors == []
    assert data["performed_at"] == datetime(2026, 12, 17, 12, 0, 5, tzinfo=timezone.utc)
    assert data["notes"] is None


def test_invalid_care_log_reports_all_errors():
    _data, errors = parse_care_log_form({"care_type": "teleporting", "performed_by": "", "performed_at": "yesterday", "notes": "n" * 1001})
    assert "Choose a valid care activity." in errors
    assert "Enter who performed the care." in errors
    assert "Enter a valid date and time for the care activity." in errors
    assert "Care notes must be 1000 characters or fewer." in errors
