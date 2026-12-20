"""Photo storage backends.

PlantRelay supports two interchangeable backends:

  * LocalStorage - stores photos on the filesystem. Used for local development
    (Docker named volume) and as a fallback on EC2 (EBS bind mount).
  * S3Storage    - stores photos in a private Amazon S3 bucket. The bucket has
    versioning enabled, so every replacement photo becomes a new object
    version and earlier versions can be listed and restored.

Both backends keep the same object key per plant: <prefix>/<plant_id>/photo.
Overwriting that key is what creates a new version in S3. LocalStorage mirrors
the behaviour by writing every upload into a timestamped "versions" folder.
"""
import re
import shutil
import time
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path

import boto3
from botocore.config import Config as BotoConfig
from botocore.exceptions import BotoCoreError, ClientError

from .images import EXTENSION_BY_CONTENT_TYPE, sniff_image

_VERSION_ID_RE = re.compile(r"^\d+$")


def _default_s3_config() -> BotoConfig:
    """Explicit client settings.

    * signature_version="s3v4": botocore would otherwise fall back to the
      legacy SigV2 presigned URL format in us-east-1. SigV4 is the current
      AWS signing standard.
    * short timeouts and limited retries so a slow S3 call cannot hang a
      web worker for long.
    """
    return BotoConfig(
        signature_version="s3v4",
        connect_timeout=5,
        read_timeout=15,
        retries={"max_attempts": 3, "mode": "standard"},
    )


class StorageError(RuntimeError):
    """Raised when a photo cannot be stored, read, listed or removed."""


@dataclass
class PhotoVersion:
    """One stored version of a plant's photo."""

    version_id: str
    saved_at: datetime | None
    size: int | None
    is_current: bool


class LocalStorage:
    """Filesystem-backed photo storage with a simple version history."""

    backend_name = "local"

    def __init__(self, root):
        self.root = Path(root)
        self.root.mkdir(parents=True, exist_ok=True)

    def _versions_dir(self, plant_id: int) -> Path:
        return self.root / "plants" / str(int(plant_id)) / "versions"

    def key_for(self, plant_id: int) -> str:
        return f"plants/{int(plant_id)}/photo"

    def save_photo(self, plant_id: int, data: bytes, content_type: str) -> str:
        extension = EXTENSION_BY_CONTENT_TYPE.get(content_type)
        if extension is None:
            raise StorageError(f"Unsupported photo type: {content_type}")
        versions_dir = self._versions_dir(plant_id)
        versions_dir.mkdir(parents=True, exist_ok=True)

        # Nanosecond timestamps give each version a unique, sortable ID.
        stamp = time.time_ns()
        while (versions_dir / f"{stamp}.{extension}").exists():
            stamp += 1
        target = versions_dir / f"{stamp}.{extension}"
        temp = target.with_suffix(".tmp")
        try:
            temp.write_bytes(data)
            temp.replace(target)  # atomic rename on the same filesystem
        except OSError as exc:
            raise StorageError("Could not write the photo to disk.") from exc
        return self.key_for(plant_id)

    def _version_files(self, plant_id: int):
        versions_dir = self._versions_dir(plant_id)
        if not versions_dir.is_dir():
            return []
        files = [
            path
            for path in versions_dir.iterdir()
            if path.is_file()
            and path.suffix.lower() in {".jpg", ".jpeg", ".png", ".webp"}
            and _VERSION_ID_RE.match(path.stem)
        ]
        files.sort(key=lambda path: int(path.stem), reverse=True)
        return files

    def list_versions(self, plant_id: int):
        versions = []
        for index, path in enumerate(self._version_files(plant_id)):
            saved_at = datetime.fromtimestamp(int(path.stem) / 1_000_000_000, tz=timezone.utc)
            versions.append(
                PhotoVersion(
                    version_id=path.stem,
                    saved_at=saved_at,
                    size=path.stat().st_size,
                    is_current=(index == 0),
                )
            )
        return versions

    def read_current(self, plant_id: int):
        """Return (bytes, content_type) for the newest version, or None."""
        files = self._version_files(plant_id)
        if not files:
            return None
        data = files[0].read_bytes()
        content_type = sniff_image(data) or "application/octet-stream"
        return data, content_type

    def restore_version(self, plant_id: int, version_id: str) -> str:
        """Make an older version current again by saving it as a new version."""
        if not _VERSION_ID_RE.match(str(version_id)):
            raise StorageError("Invalid photo version identifier.")
        versions_dir = self._versions_dir(plant_id)
        matches = (
            [p for p in versions_dir.glob(f"{version_id}.*") if p.is_file()]
            if versions_dir.is_dir()
            else []
        )
        if not matches:
            raise StorageError("That photo version no longer exists.")
        data = matches[0].read_bytes()
        content_type = sniff_image(data)
        if content_type is None:
            raise StorageError("That photo version is not a readable image.")
        self.save_photo(plant_id, data, content_type)
        return content_type

    def delete_plant_photos(self, plant_id: int) -> None:
        plant_dir = self.root / "plants" / str(int(plant_id))
        if plant_dir.is_dir():
            try:
                shutil.rmtree(plant_dir)
            except OSError as exc:
                raise StorageError("Could not delete the plant's photos from disk.") from exc


def _s3_error_code(exc: ClientError) -> str:
    return exc.response.get("Error", {}).get("Code", "S3Error")


class S3Storage:
    """Amazon S3-backed photo storage using bucket versioning.

    Credentials are NOT configured here: boto3 uses its default credential
    chain. On EC2 that is the attached instance profile (LabInstanceProfile in
    the Learner Lab), so no access keys are ever stored in the app.
    """

    backend_name = "s3"

    def __init__(
        self,
        bucket: str,
        region: str = "us-east-1",
        prefix: str = "plants",
        presign_expiry: int = 300,
        endpoint_url: str | None = None,
        client=None,
    ):
        if not bucket:
            raise StorageError("STORAGE_BACKEND=s3 requires S3_BUCKET to be set.")
        self.bucket = bucket
        self.region = region
        self.prefix = (prefix or "plants").strip("/") or "plants"
        self.presign_expiry = int(presign_expiry)
        self.client = client or boto3.client(
            "s3",
            region_name=region,
            endpoint_url=endpoint_url,
            config=_default_s3_config(),
        )

    def key_for(self, plant_id: int) -> str:
        return f"{self.prefix}/{int(plant_id)}/photo"

    def save_photo(self, plant_id: int, data: bytes, content_type: str) -> str:
        key = self.key_for(plant_id)
        try:
            # AES256 = server-side encryption with S3-managed keys (SSE-S3).
            self.client.put_object(
                Bucket=self.bucket,
                Key=key,
                Body=data,
                ContentType=content_type,
                ServerSideEncryption="AES256",
            )
        except (ClientError, BotoCoreError) as exc:
            raise StorageError(f"Could not upload the photo to S3 ({_s3_error_code(exc) if isinstance(exc, ClientError) else 'connection error'}).") from exc
        return key

    def presigned_url(self, plant_id: int) -> str:
        """Create a short-lived signed URL that lets a browser read the photo."""
        key = self.key_for(plant_id)
        try:
            return self.client.generate_presigned_url(
                "get_object",
                Params={"Bucket": self.bucket, "Key": key},
                ExpiresIn=self.presign_expiry,
            )
        except (ClientError, BotoCoreError) as exc:
            raise StorageError("Could not create a download link for the photo.") from exc

    def list_versions(self, plant_id: int):
        key = self.key_for(plant_id)
        versions = []
        try:
            paginator = self.client.get_paginator("list_object_versions")
            for page in paginator.paginate(Bucket=self.bucket, Prefix=key):
                for item in page.get("Versions", []):
                    if item.get("Key") != key:
                        continue
                    versions.append(
                        PhotoVersion(
                            version_id=item["VersionId"],
                            saved_at=item.get("LastModified"),
                            size=item.get("Size"),
                            is_current=bool(item.get("IsLatest")),
                        )
                    )
        except (ClientError, BotoCoreError) as exc:
            raise StorageError(f"Could not list photo versions ({_s3_error_code(exc) if isinstance(exc, ClientError) else 'connection error'}).") from exc
        versions.sort(
            key=lambda version: version.saved_at or datetime.min.replace(tzinfo=timezone.utc),
            reverse=True,
        )
        return versions

    def restore_version(self, plant_id: int, version_id: str) -> str:
        """Restore an older S3 object version as a NEW current version.

        S3 CopyObject can copy a specific source version onto the same key,
        which leaves all existing versions untouched and adds the restored
        content as the newest version.
        """
        key = self.key_for(plant_id)
        version_id = (version_id or "").strip()
        if not version_id or version_id == "null":
            raise StorageError("Invalid photo version identifier.")
        try:
            self.client.copy_object(
                Bucket=self.bucket,
                Key=key,
                CopySource={"Bucket": self.bucket, "Key": key, "VersionId": version_id},
                MetadataDirective="COPY",
            )
            head = self.client.head_object(Bucket=self.bucket, Key=key)
        except (ClientError, BotoCoreError) as exc:
            raise StorageError(f"Could not restore the photo version ({_s3_error_code(exc) if isinstance(exc, ClientError) else 'connection error'}).") from exc
        return head.get("ContentType") or "application/octet-stream"

    def delete_plant_photos(self, plant_id: int) -> None:
        """Permanently delete every version and delete marker of the photo."""
        key = self.key_for(plant_id)
        try:
            paginator = self.client.get_paginator("list_object_versions")
            for page in paginator.paginate(Bucket=self.bucket, Prefix=key):
                for item in list(page.get("Versions", [])) + list(page.get("DeleteMarkers", [])):
                    if item.get("Key") == key:
                        self.client.delete_object(
                            Bucket=self.bucket, Key=key, VersionId=item["VersionId"]
                        )
        except (ClientError, BotoCoreError) as exc:
            raise StorageError(f"Could not delete photos from S3 ({_s3_error_code(exc) if isinstance(exc, ClientError) else 'connection error'}).") from exc


def build_storage(config):
    """Create the storage backend selected by STORAGE_BACKEND."""
    backend = str(config.get("STORAGE_BACKEND", "local")).strip().lower()
    if backend == "s3":
        return S3Storage(
            bucket=config.get("S3_BUCKET", ""),
            region=config.get("AWS_REGION", "us-east-1"),
            prefix=config.get("S3_PREFIX", "plants"),
            presign_expiry=config.get("S3_PRESIGN_EXPIRY", 300),
            endpoint_url=config.get("S3_ENDPOINT_URL"),
        )
    if backend == "local":
        return LocalStorage(config.get("UPLOAD_DIR"))
    raise StorageError(f"Unknown STORAGE_BACKEND '{backend}'. Use 'local' or 's3'.")


def get_storage():
    """Return the storage backend attached to the current Flask app."""
    from flask import current_app

    return current_app.extensions["storage"]
