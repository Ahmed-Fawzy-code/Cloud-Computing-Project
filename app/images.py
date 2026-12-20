"""Image validation helpers.

Only raster formats that browsers display safely are accepted (JPEG, PNG,
WebP). SVG is deliberately rejected because SVG files can contain scripts.

Validation happens on the raw bytes (magic numbers), not just the filename
extension, so renaming an executable or HTML file to ".jpg" is rejected.
"""
ALLOWED_EXTENSIONS = {"jpg", "jpeg", "png", "webp"}

CONTENT_TYPE_BY_EXTENSION = {
    "jpg": "image/jpeg",
    "jpeg": "image/jpeg",
    "png": "image/png",
    "webp": "image/webp",
}

EXTENSION_BY_CONTENT_TYPE = {
    "image/jpeg": "jpg",
    "image/png": "png",
    "image/webp": "webp",
}

ALLOWED_CONTENT_TYPES = tuple(EXTENSION_BY_CONTENT_TYPE.keys())


def sniff_image(data: bytes):
    """Return the image MIME type detected from the file's first bytes, or None."""
    if len(data) >= 3 and data[:3] == b"\xff\xd8\xff":
        return "image/jpeg"
    if len(data) >= 8 and data[:8] == b"\x89PNG\r\n\x1a\n":
        return "image/png"
    if len(data) >= 12 and data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "image/webp"
    return None


def validate_upload(filename: str, data: bytes):
    """Validate an uploaded photo.

    Returns (content_type, extension) on success. Raises ValueError with a
    message that is safe to show to the user on failure.
    """
    filename = (filename or "").strip()
    extension = filename.rsplit(".", 1)[-1].lower() if "." in filename else ""
    if extension not in ALLOWED_EXTENSIONS:
        raise ValueError("Photo must be a JPG, PNG or WebP image.")
    if not data:
        raise ValueError("The selected photo file is empty.")
    content_type = sniff_image(data)
    if content_type is None:
        raise ValueError("The selected file is not a valid JPG, PNG or WebP image.")
    if CONTENT_TYPE_BY_EXTENSION[extension] != content_type:
        raise ValueError("The file extension does not match the actual image format.")
    return content_type, EXTENSION_BY_CONTENT_TYPE[content_type]
