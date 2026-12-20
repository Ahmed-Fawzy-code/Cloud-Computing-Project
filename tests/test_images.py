"""Unit tests for image validation (magic-byte sniffing)."""
import pytest

from app.images import sniff_image, validate_upload
from tests.helpers import GIF_BYTES, JPEG_BYTES, SVG_BYTES, WEBP_BYTES, make_png

PNG_BYTES = make_png((10, 20, 30))


@pytest.mark.parametrize(
    "filename, data, expected_type",
    [
        ("plant.png", PNG_BYTES, "image/png"),
        ("plant.jpg", JPEG_BYTES, "image/jpeg"),
        ("plant.jpeg", JPEG_BYTES, "image/jpeg"),
        ("plant.webp", WEBP_BYTES, "image/webp"),
        ("PLANT.PNG", PNG_BYTES, "image/png"),
    ],
)
def test_valid_images_are_accepted(filename, data, expected_type):
    content_type, extension = validate_upload(filename, data)
    assert content_type == expected_type
    assert extension in {"jpg", "png", "webp"}


@pytest.mark.parametrize(
    "filename, data, message",
    [
        ("notes.txt", b"hello", "Photo must be a JPG, PNG or WebP image."),
        ("noextension", PNG_BYTES, "Photo must be a JPG, PNG or WebP image."),
        ("logo.svg", SVG_BYTES, "Photo must be a JPG, PNG or WebP image."),
        ("anim.gif", GIF_BYTES, "Photo must be a JPG, PNG or WebP image."),
        ("empty.png", b"", "The selected photo file is empty."),
        ("fake.png", b"<html>not an image</html>", "The selected file is not a valid JPG, PNG or WebP image."),
        ("picture.jpg", PNG_BYTES, "The file extension does not match the actual image format."),
        ("picture.png", JPEG_BYTES, "The file extension does not match the actual image format."),
    ],
)
def test_invalid_images_are_rejected(filename, data, message):
    with pytest.raises(ValueError) as error:
        validate_upload(filename, data)
    assert str(error.value) == message


def test_sniff_image_detects_signatures():
    assert sniff_image(PNG_BYTES) == "image/png"
    assert sniff_image(JPEG_BYTES) == "image/jpeg"
    assert sniff_image(WEBP_BYTES) == "image/webp"
    assert sniff_image(SVG_BYTES) is None
    assert sniff_image(b"") is None
