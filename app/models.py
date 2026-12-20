"""Database models for PlantRelay.

Two tables:
  * plants     - one row per plant, including its current photo metadata
  * care_logs  - one row per care activity (watering, pruning, ...) for a plant
"""
from datetime import datetime, timezone

from .extensions import db


def utcnow() -> datetime:
    """Timezone-aware UTC timestamp (stored as TIMESTAMPTZ in PostgreSQL)."""
    return datetime.now(timezone.utc)


class Plant(db.Model):
    __tablename__ = "plants"

    id = db.Column(db.Integer, primary_key=True)
    name = db.Column(db.String(100), nullable=False)
    species = db.Column(db.String(120), nullable=True)
    location = db.Column(db.String(120), nullable=True)
    light_needs = db.Column(db.String(30), nullable=False, default="medium")
    watering_interval_days = db.Column(db.Integer, nullable=False, default=7)
    acquired_on = db.Column(db.Date, nullable=True)
    notes = db.Column(db.Text, nullable=True)

    # Photo metadata. The image itself lives in S3 (AWS) or on disk (local).
    photo_key = db.Column(db.String(255), nullable=True)
    photo_content_type = db.Column(db.String(50), nullable=True)
    photo_original_name = db.Column(db.String(255), nullable=True)
    photo_updated_at = db.Column(db.DateTime(timezone=True), nullable=True)

    created_at = db.Column(db.DateTime(timezone=True), nullable=False, default=utcnow)
    updated_at = db.Column(
        db.DateTime(timezone=True), nullable=False, default=utcnow, onupdate=utcnow
    )

    care_logs = db.relationship(
        "CareLog",
        back_populates="plant",
        cascade="all, delete-orphan",
        lazy="selectin",
    )

    @property
    def has_photo(self) -> bool:
        return bool(self.photo_key)

    @property
    def photo_cache_key(self) -> int:
        """Small value appended to photo URLs so browsers refresh replaced photos."""
        if self.photo_updated_at is None:
            return 0
        return int(self.photo_updated_at.timestamp())

    def __repr__(self) -> str:  # pragma: no cover - debugging aid
        return f"<Plant id={self.id} name={self.name!r}>"


class CareLog(db.Model):
    __tablename__ = "care_logs"

    id = db.Column(db.Integer, primary_key=True)
    plant_id = db.Column(
        db.Integer,
        db.ForeignKey("plants.id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    care_type = db.Column(db.String(30), nullable=False)
    performed_by = db.Column(db.String(100), nullable=False)
    performed_at = db.Column(db.DateTime(timezone=True), nullable=False, default=utcnow)
    notes = db.Column(db.Text, nullable=True)

    created_at = db.Column(db.DateTime(timezone=True), nullable=False, default=utcnow)
    updated_at = db.Column(
        db.DateTime(timezone=True), nullable=False, default=utcnow, onupdate=utcnow
    )

    plant = db.relationship("Plant", back_populates="care_logs")

    def __repr__(self) -> str:  # pragma: no cover - debugging aid
        return f"<CareLog id={self.id} plant_id={self.plant_id} type={self.care_type!r}>"
