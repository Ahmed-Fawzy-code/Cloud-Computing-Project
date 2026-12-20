"""Small helpers shared by the tests (synthetic images, form data)."""
import struct
import zlib


def make_png(rgb=(46, 125, 50), width=2, height=2) -> bytes:
    """Build a real, tiny RGB PNG image. Different colours give different bytes."""
    def chunk(tag: bytes, data: bytes) -> bytes:
        return (
            struct.pack(">I", len(data))
            + tag
            + data
            + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
        )

    row = b"\x00" + bytes(rgb) * width  # filter byte 0 + RGB pixels
    raw = row * height
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(raw))
        + chunk(b"IEND", b"")
    )


# Bytes that only need the correct file signature to pass image validation.
JPEG_BYTES = b"\xff\xd8\xff\xe0\x00\x10JFIF\x00" + b"\x00" * 32 + b"\xff\xd9"
WEBP_BYTES = b"RIFF" + struct.pack("<I", 20) + b"WEBP" + b"VP8 " + b"\x00" * 12
GIF_BYTES = b"GIF89a" + b"\x00" * 20
SVG_BYTES = b'<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>'


def plant_form(**overrides) -> dict:
    data = {
        "name": "Basil",
        "species": "Ocimum basilicum",
        "location": "Club room window",
        "light_needs": "bright",
        "watering_interval_days": "5",
        "acquired_on": "2026-01-10",
        "notes": "Keep soil slightly moist.",
    }
    data.update(overrides)
    return data
