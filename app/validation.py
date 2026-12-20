"""Form parsing and validation.

Plain functions instead of a form library: the rules are easy to read and can
be unit tested without Flask. Each function returns (clean_data, errors).
"""
from datetime import date, datetime, timezone

from .care import CARE_TYPES, LIGHT_NEEDS

MAX_NAME = 100
MAX_SPECIES = 120
MAX_LOCATION = 120
MAX_NOTES = 2000
MAX_PERFORMED_BY = 100
MAX_CARE_NOTES = 1000
MIN_INTERVAL_DAYS = 1
MAX_INTERVAL_DAYS = 365


def _clean(form, key: str) -> str:
    value = form.get(key)
    if value is None:
        return ""
    return str(value).strip()


def parse_plant_form(form) -> tuple[dict, list[str]]:
    """Validate the add/edit plant form."""
    errors: list[str] = []

    name = _clean(form, "name")
    if not name:
        errors.append("Plant name is required.")
    elif len(name) > MAX_NAME:
        errors.append(f"Plant name must be {MAX_NAME} characters or fewer.")

    species = _clean(form, "species")
    if len(species) > MAX_SPECIES:
        errors.append(f"Species must be {MAX_SPECIES} characters or fewer.")

    location = _clean(form, "location")
    if len(location) > MAX_LOCATION:
        errors.append(f"Location must be {MAX_LOCATION} characters or fewer.")

    light_needs = _clean(form, "light_needs") or "medium"
    if light_needs not in LIGHT_NEEDS:
        errors.append("Choose a valid light requirement.")

    interval_raw = _clean(form, "watering_interval_days")
    try:
        watering_interval_days = int(interval_raw)
    except ValueError:
        watering_interval_days = None
        errors.append(
            f"Watering interval must be a whole number of days ({MIN_INTERVAL_DAYS}-{MAX_INTERVAL_DAYS})."
        )
    else:
        if not (MIN_INTERVAL_DAYS <= watering_interval_days <= MAX_INTERVAL_DAYS):
            errors.append(
                f"Watering interval must be between {MIN_INTERVAL_DAYS} and {MAX_INTERVAL_DAYS} days."
            )

    acquired_raw = _clean(form, "acquired_on")
    acquired_on = None
    if acquired_raw:
        try:
            acquired_on = date.fromisoformat(acquired_raw)
        except ValueError:
            errors.append("Acquired date must be a valid date (YYYY-MM-DD).")
        else:
            if acquired_on > datetime.now(timezone.utc).date():
                errors.append("Acquired date cannot be in the future.")
            elif acquired_on.year < 1900:
                errors.append("Acquired date is too far in the past.")

    notes = _clean(form, "notes")
    if len(notes) > MAX_NOTES:
        errors.append(f"Notes must be {MAX_NOTES} characters or fewer.")

    data = {
        "name": name,
        "species": species or None,
        "location": location or None,
        "light_needs": light_needs,
        "watering_interval_days": watering_interval_days,
        "acquired_on": acquired_on,
        "notes": notes or None,
    }
    return data, errors


def parse_datetime_utc(raw: str):
    """Parse a datetime-local value as UTC.

    Browsers send "YYYY-MM-DDTHH:MM" (no timezone). We treat that value as UTC
    so every timestamp in PlantRelay has one consistent timezone. Values that
    do include an offset are converted to UTC. Returns None if invalid.
    """
    raw = (raw or "").strip()
    if not raw:
        return None
    try:
        parsed = datetime.fromisoformat(raw)
    except ValueError:
        return None
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=timezone.utc)
    else:
        parsed = parsed.astimezone(timezone.utc)
    return parsed.replace(microsecond=0)


def parse_care_log_form(form, now: datetime | None = None) -> tuple[dict, list[str]]:
    """Validate the care log add/edit form."""
    errors: list[str] = []
    now = now or datetime.now(timezone.utc)

    care_type = _clean(form, "care_type")
    if care_type not in CARE_TYPES:
        errors.append("Choose a valid care activity.")

    performed_by = _clean(form, "performed_by")
    if not performed_by:
        errors.append("Enter who performed the care.")
    elif len(performed_by) > MAX_PERFORMED_BY:
        errors.append(f"Caregiver name must be {MAX_PERFORMED_BY} characters or fewer.")

    performed_raw = _clean(form, "performed_at")
    if not performed_raw:
        performed_at = now.replace(microsecond=0)
    else:
        performed_at = parse_datetime_utc(performed_raw)
        if performed_at is None:
            errors.append("Enter a valid date and time for the care activity.")
        elif not (2000 <= performed_at.year <= 2100):
            errors.append("The care date must be between the years 2000 and 2100.")

    notes = _clean(form, "notes")
    if len(notes) > MAX_CARE_NOTES:
        errors.append(f"Care notes must be {MAX_CARE_NOTES} characters or fewer.")

    data = {
        "care_type": care_type,
        "performed_by": performed_by,
        "performed_at": performed_at,
        "notes": notes or None,
    }
    return data, errors
