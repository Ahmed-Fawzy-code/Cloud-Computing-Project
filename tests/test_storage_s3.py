"""Tests for the Amazon S3 photo storage backend.

moto is used to simulate S3 locally (including bucket versioning), so the S3
code path is verified without touching a real AWS account. The real bucket is
tested separately during the AWS deployment.
"""
import io

import boto3
import pytest
from botocore.stub import Stubber
from moto import mock_aws

from app.storage import S3Storage, StorageError, build_storage
from tests.helpers import make_png, plant_form

BUCKET = "plantrelay-test-bucket"


def assert_signed_url(url: str, key: str) -> None:
    """Check that a presigned URL points at the private object and is signed.

    moto returns a SigV2-style mock URL, while real AWS returns a SigV4 URL
    (checked separately in test_presigned_url_is_sigv4_with_short_expiry).
    """
    assert BUCKET in url
    assert key in url
    assert "Signature=" in url
    assert "Expires=" in url


@pytest.fixture()
def s3_client():
    with mock_aws():
        client = boto3.client("s3", region_name="us-east-1")
        client.create_bucket(Bucket=BUCKET)
        client.put_bucket_versioning(
            Bucket=BUCKET, VersioningConfiguration={"Status": "Enabled"}
        )
        yield client


def make_storage(s3_client, presign_expiry=120):
    return S3Storage(
        bucket=BUCKET,
        region="us-east-1",
        prefix="plants",
        presign_expiry=presign_expiry,
        client=s3_client,
    )


def test_storage_factory_validation(tmp_path):
    with pytest.raises(StorageError):
        S3Storage(bucket="")
    with pytest.raises(StorageError):
        build_storage({"STORAGE_BACKEND": "dropbox"})
    local = build_storage({"STORAGE_BACKEND": "local", "UPLOAD_DIR": str(tmp_path / "uploads")})
    assert local.backend_name == "local"


def test_s3_storage_versions_presign_restore_and_delete(s3_client, tmp_path):
    storage = make_storage(s3_client)
    first = make_png((1, 2, 3))
    second = make_png((250, 200, 10))

    key = storage.save_photo(7, first, "image/png")
    assert key == "plants/7/photo"
    storage.save_photo(7, second, "image/png")

    versions = storage.list_versions(7)
    assert len(versions) == 2
    assert versions[0].is_current and not versions[1].is_current
    assert versions[0].size == len(second)
    assert versions[1].size == len(first)

    url = storage.presigned_url(7)
    assert_signed_url(url, "plants/7/photo")

    # Objects are uploaded with server-side encryption.
    head = s3_client.head_object(Bucket=BUCKET, Key=key)
    assert head["ServerSideEncryption"] == "AES256"
    assert head["ContentType"] == "image/png"

    # Restoring the older version creates a NEW current version with the old bytes.
    old_version_id = versions[1].version_id
    content_type = storage.restore_version(7, old_version_id)
    assert content_type == "image/png"

    versions = storage.list_versions(7)
    assert len(versions) == 3
    assert versions[0].is_current
    assert versions[0].version_id != old_version_id

    current = s3_client.get_object(Bucket=BUCKET, Key=key)
    assert current["Body"].read() == first
    assert current["ContentType"] == "image/png"

    # The old version is still retrievable by its version id.
    archived = s3_client.get_object(Bucket=BUCKET, Key=key, VersionId=old_version_id)
    assert archived["Body"].read() == first

    # Deleting the plant removes every version (no orphaned objects).
    storage.delete_plant_photos(7)
    remaining = s3_client.list_object_versions(Bucket=BUCKET, Prefix="plants/7/photo")
    assert remaining.get("Versions", []) == []
    assert storage.list_versions(7) == []


def test_s3_restore_rejects_invalid_version(s3_client):
    storage = make_storage(s3_client)
    storage.save_photo(3, make_png(), "image/png")
    for bad in ["", "null", "does-not-exist"]:
        with pytest.raises(StorageError):
            storage.restore_version(3, bad)


def test_presigned_url_is_sigv4_with_short_expiry(monkeypatch):
    # generate_presigned_url is a local signing operation: no network call is
    # made, so example credentials are enough to inspect the real AWS URL format.
    monkeypatch.setenv("AWS_ACCESS_KEY_ID", "AKIAIOSFODNN7EXAMPLE")
    monkeypatch.setenv("AWS_SECRET_ACCESS_KEY", "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY")
    monkeypatch.setenv("AWS_DEFAULT_REGION", "us-east-1")
    monkeypatch.delenv("AWS_SESSION_TOKEN", raising=False)
    monkeypatch.delenv("AWS_PROFILE", raising=False)
    storage = S3Storage(bucket="example-bucket", region="us-east-1", presign_expiry=300)
    url = storage.presigned_url(42)
    assert url.startswith("https://example-bucket.s3.amazonaws.com/plants/42/photo?")
    assert "X-Amz-Algorithm=AWS4-HMAC-SHA256" in url
    assert "X-Amz-Expires=300" in url
    assert "X-Amz-Signature=" in url


def test_s3_errors_are_wrapped_in_storage_error(s3_client):
    storage = make_storage(s3_client)
    stubber = Stubber(s3_client)
    stubber.add_client_error(
        "put_object",
        service_error_code="AccessDenied",
        service_message="Access Denied",
        http_status_code=403,
    )
    with stubber:
        with pytest.raises(StorageError) as error:
            storage.save_photo(5, make_png(), "image/png")
    assert "AccessDenied" in str(error.value)
    assert "Access Denied" not in str(error.value)  # only the error code is exposed


def test_app_serves_s3_photos_via_presigned_redirect(app, client, s3_client, make_plant):
    storage = make_storage(s3_client, presign_expiry=300)
    app.extensions["storage"] = storage
    plant_id = make_plant()

    first = make_png((5, 90, 20))
    second = make_png((200, 20, 20))
    for image, filename in [(first, "first.png"), (second, "second.png")]:
        response = client.post(
            f"/plants/{plant_id}/edit",
            data={**plant_form(), "photo": (io.BytesIO(image), filename)},
            content_type="multipart/form-data",
        )
        assert response.status_code == 302

    photo = client.get(f"/plants/{plant_id}/photo")
    assert photo.status_code == 302
    location = photo.headers["Location"]
    assert_signed_url(location, f"plants/{plant_id}/photo")
    assert photo.headers["Cache-Control"] == "no-store"

    history = client.get(f"/plants/{plant_id}/photo/history").get_data(as_text=True)
    assert "Amazon S3" in history
    assert "Previous" in history
    assert "Restore" in history

    versions = storage.list_versions(plant_id)
    assert len(versions) == 2
    restore = client.post(
        f"/plants/{plant_id}/photo/restore", data={"version_id": versions[1].version_id}
    )
    assert restore.status_code == 302
    assert len(storage.list_versions(plant_id)) == 3

    current = s3_client.get_object(Bucket=BUCKET, Key=f"plants/{plant_id}/photo")["Body"].read()
    assert current == first

    delete = client.post(f"/plants/{plant_id}/delete")
    assert delete.status_code == 302
    remaining = s3_client.list_object_versions(Bucket=BUCKET, Prefix=f"plants/{plant_id}/")
    assert remaining.get("Versions", []) == []
