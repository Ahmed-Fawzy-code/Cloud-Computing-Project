"""Plant-care vocabulary and watering-due calculations.

Kept free of Flask and database code so it can be unit tested directly.
"""
from datetime import datetime, timedelta, timezone

# Care activities a user can record. The keys are stored in the database.
CARE_TYPES = {
    "watering": "Watering",
    "fertilizing": "Fertilizing",
    "pruning": "Pruning",
    "repotting": "Repotting",
    "misting": "Misting",
    "pest_check": "Pest check",
    "other": "Other",
}

# Light requirements a user can choose for a plant.
LIGHT_NEEDS = {
    "low": "Low light",
    "medium": "Medium / indirect light",
    "bright": "Bright indirect light",
    "full_sun": "Full sun",
}


def today_utc():
    """Today's date in UTC (all timestamps in PlantRelay are stored in UTC)."""
    return datetime.now(timezone.utc).date()


def last_watering_date(plant):
    """Return the date of the most recent watering care log, or None."""
    dates = [
        log.performed_at.date()
        for log in plant.care_logs
        if log.care_type == "watering"
    ]
    return max(dates) if dates else None


def _days_label(days: int) -> str:
    return "day" if days == 1 else "days"


def watering_status(plant, today=None):
    """Work out whether a plant needs watering.

    Returns a small dictionary used by the templates:
      state       - "never", "overdue", "due" or "ok"
      label       - short human-readable status
      detail      - supporting text (interval and last watering date)
      due_date    - next due date (or None)
      days_until  - days until due (negative when overdue, None if never watered)
      sort_key    - lower numbers are more urgent (used to sort the dashboard)
    """
    today = today or today_utc()
    last = last_watering_date(plant)
    interval = plant.watering_interval_days or 7
    interval_text = f"Every {interval} {_days_label(interval)}"

    if last is None:
        return {
            "state": "never",
            "label": "No watering logged yet",
            "detail": f"{interval_text} · log the first watering below",
            "last_watered": None,
            "due_date": None,
            "days_until": None,
            "sort_key": -1_000_000,
        }

    due = last + timedelta(days=interval)
    delta = (due - today).days
    detail = f"{interval_text} · last watered {last.day} {last.strftime('%b %Y')}"

    if delta < 0:
        overdue_by = -delta
        return {
            "state": "overdue",
            "label": f"Watering overdue by {overdue_by} {_days_label(overdue_by)}",
            "detail": detail,
            "last_watered": last,
            "due_date": due,
            "days_until": delta,
            "sort_key": delta,
        }
    if delta == 0:
        return {
            "state": "due",
            "label": "Watering due today",
            "detail": detail,
            "last_watered": last,
            "due_date": due,
            "days_until": 0,
            "sort_key": 0,
        }
    return {
        "state": "ok",
        "label": f"Next watering in {delta} {_days_label(delta)}",
        "detail": detail,
        "last_watered": last,
        "due_date": due,
        "days_until": delta,
        "sort_key": delta,
    }
