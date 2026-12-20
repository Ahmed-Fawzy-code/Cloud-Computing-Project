"""Unit tests for watering-due calculations (no Flask, no database)."""
from datetime import date, datetime, timezone
from types import SimpleNamespace

from app.care import CARE_TYPES, LIGHT_NEEDS, last_watering_date, watering_status

TODAY = date(2026, 12, 17)


def log(care_type: str, day: date, hour: int = 9):
    return SimpleNamespace(
        care_type=care_type,
        performed_at=datetime(day.year, day.month, day.day, hour, 0, tzinfo=timezone.utc),
    )


def plant(interval: int = 7, logs=()):
    return SimpleNamespace(watering_interval_days=interval, care_logs=list(logs))


def test_vocabulary_contains_expected_values():
    assert "watering" in CARE_TYPES
    assert "other" in CARE_TYPES
    assert set(LIGHT_NEEDS) == {"low", "medium", "bright", "full_sun"}


def test_never_watered_is_reported_and_sorted_first():
    status = watering_status(plant(logs=[]), today=TODAY)
    assert status["state"] == "never"
    assert status["label"] == "No watering logged yet"
    assert status["due_date"] is None
    assert status["days_until"] is None
    assert status["sort_key"] < -1000


def test_watered_today_is_ok_and_due_in_interval_days():
    status = watering_status(plant(interval=7, logs=[log("watering", TODAY)]), today=TODAY)
    assert status["state"] == "ok"
    assert status["label"] == "Next watering in 7 days"
    assert status["due_date"] == date(2026, 12, 24)
    assert status["days_until"] == 7
    assert status["last_watered"] == TODAY


def test_singular_day_label():
    status = watering_status(plant(interval=1, logs=[log("watering", TODAY)]), today=TODAY)
    assert status["label"] == "Next watering in 1 day"


def test_due_today():
    status = watering_status(plant(interval=7, logs=[log("watering", date(2026, 12, 10))]), today=TODAY)
    assert status["state"] == "due"
    assert status["label"] == "Watering due today"
    assert status["days_until"] == 0
    assert status["sort_key"] == 0


def test_overdue_reports_number_of_days():
    status = watering_status(plant(interval=7, logs=[log("watering", date(2026, 12, 7))]), today=TODAY)
    assert status["state"] == "overdue"
    assert status["label"] == "Watering overdue by 3 days"
    assert status["days_until"] == -3
    assert status["due_date"] == date(2026, 12, 14)
    assert status["sort_key"] == -3


def test_overdue_by_one_day_uses_singular():
    # Watered 8 days ago with a 7-day interval -> due yesterday -> overdue by 1 day.
    status = watering_status(plant(interval=7, logs=[log("watering", date(2026, 12, 9))]), today=TODAY)
    assert status["label"] == "Watering overdue by 1 day"


def test_only_watering_logs_count():
    logs = [log("fertilizing", date(2026, 12, 16)), log("pruning", date(2026, 12, 15))]
    status = watering_status(plant(interval=7, logs=logs), today=TODAY)
    assert status["state"] == "never"


def test_last_watering_date_uses_most_recent_watering():
    logs = [
        log("watering", date(2026, 12, 1)),
        log("fertilizing", date(2026, 12, 16)),
        log("watering", date(2026, 12, 10)),
    ]
    assert last_watering_date(plant(logs=logs)) == date(2026, 12, 10)


def test_overdue_sorts_before_due_and_ok():
    overdue = watering_status(plant(interval=7, logs=[log("watering", date(2026, 12, 1))]), today=TODAY)
    due = watering_status(plant(interval=7, logs=[log("watering", date(2026, 12, 10))]), today=TODAY)
    ok = watering_status(plant(interval=7, logs=[log("watering", date(2026, 12, 16))]), today=TODAY)
    never = watering_status(plant(interval=7, logs=[]), today=TODAY)
    ordered = sorted([ok, due, overdue, never], key=lambda item: item["sort_key"])
    assert [item["state"] for item in ordered] == ["never", "overdue", "due", "ok"]
