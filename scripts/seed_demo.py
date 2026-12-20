#!/usr/bin/env python3
"""Seed PlantRelay with realistic SYNTHETIC demo data.

Registers four example plants (with generated illustration "photos" and care
history) through the normal web forms, so the data goes through all validation
and storage code exactly like a real user's input. No real personal data is used.

Usage:
    python scripts/seed_demo.py                       # default http://localhost:8000
    python scripts/seed_demo.py --base-url http://<EC2-public-ip>

The script is idempotent: plants that already exist (matched by name) are skipped.
"""
import argparse
import math
import struct
import sys
import zlib
from datetime import datetime, timedelta, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from smoke_test import Client, csrf_token  # noqa: E402  (reuse the stdlib HTTP client)


def make_illustration(bg_top, bg_bottom, pot_color, leaf_colors, leaf_offsets, width=480, height=360) -> bytes:
    """Draw a simple potted-plant illustration and return it as PNG bytes."""
    pixels = []
    for y in range(height):
        t = y / (height - 1)
        color = tuple(int(bg_top[i] * (1 - t) + bg_bottom[i] * t) for i in range(3))
        pixels.append([color] * width)

    def rotated_ellipse(cx, cy, rx, ry, angle_deg, color):
        angle = math.radians(angle_deg)
        cos_a, sin_a = math.cos(angle), math.sin(angle)
        bound = int(max(rx, ry)) + 2
        for y in range(max(0, int(cy) - bound), min(height, int(cy) + bound + 1)):
            for x in range(max(0, int(cx) - bound), min(width, int(cx) + bound + 1)):
                dx, dy = x - cx, y - cy
                u = dx * cos_a + dy * sin_a
                v = -dx * sin_a + dy * cos_a
                if (u / rx) ** 2 + (v / ry) ** 2 <= 1.0:
                    pixels[y][x] = color

    def fill_rect(x0, y0, x1, y1, color):
        for y in range(max(0, y0), min(height, y1)):
            row = pixels[y]
            for x in range(max(0, x0), min(width, x1)):
                row[x] = color

    cx = width // 2
    pot_top, pot_bottom = 262, 338
    # Leaves and stems (drawn back to front).
    for index, (dx, dy, rx, ry, angle) in enumerate(leaf_offsets):
        color = leaf_colors[index % len(leaf_colors)]
        lx, ly = cx + dx, pot_top - 30 + dy
        # stem
        for step in range(0, 21):
            t = step / 20
            sx = int(cx + (lx - cx) * t)
            sy = int(pot_top - 8 + (ly - (pot_top - 8)) * t)
            fill_rect(sx - 1, sy - 1, sx + 2, sy + 2, (60, 110, 70))
        rotated_ellipse(lx, ly, rx, ry, angle, color)
        # lighter midrib
        rotated_ellipse(lx, ly, max(2, rx * 0.12), ry * 0.8, angle, tuple(min(255, c + 28) for c in color))

    # Pot body (slightly tapered) with a rim and soil.
    for y in range(pot_top, pot_bottom):
        t = (y - pot_top) / (pot_bottom - pot_top)
        half = int(64 - 16 * t)
        for x in range(cx - half, cx + half):
            shade = 1.0 - 0.18 * ((x - (cx - half)) / (2 * half))
            pixels[y][x] = tuple(int(c * shade) for c in pot_color)
    fill_rect(cx - 72, pot_top - 12, cx + 72, pot_top + 6, tuple(min(255, int(c * 1.1)) for c in pot_color))
    rotated_ellipse(cx, pot_top - 12, 62, 11, 0, (92, 64, 45))

    raw = b"".join(b"\x00" + b"".join(bytes(px) for px in row) for row in pixels)

    def chunk(tag: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(raw, 9))
        + chunk(b"IEND", b"")
    )


BASIL_LEAVES = [
    (-34, -62, 26, 46, -28), (34, -62, 26, 46, 28),
    (-58, -30, 24, 44, -52), (58, -30, 24, 44, 52),
    (0, -92, 28, 54, 0), (-18, -24, 24, 42, -16), (18, -24, 24, 42, 16),
]
SNAKE_LEAVES = [
    (-30, -96, 15, 88, -8), (0, -118, 16, 104, 0), (30, -96, 15, 88, 8),
    (-52, -70, 13, 72, -18), (52, -70, 13, 72, 18),
]
POTHOS_LEAVES = [
    (-46, -70, 30, 40, -38), (46, -70, 30, 40, 38),
    (-24, -108, 28, 40, -14), (24, -108, 28, 40, 14),
    (0, -64, 30, 42, 0), (-64, -34, 26, 36, -62), (64, -34, 26, 36, 62),
]
LILY_LEAVES = [
    (-40, -86, 22, 70, -22), (40, -86, 22, 70, 22),
    (-14, -112, 20, 72, -8), (14, -112, 20, 72, 8),
    (-58, -52, 22, 56, -48), (58, -52, 22, 56, 48),
]


def days_ago(days: int, hour: int = 9) -> str:
    moment = datetime.now(timezone.utc) - timedelta(days=days)
    return moment.replace(hour=hour, minute=0, second=0, microsecond=0).strftime("%Y-%m-%dT%H:%M")


DEMO_PLANTS = [
    {
        "name": "Basil",
        "species": "Ocimum basilicum",
        "location": "Club room window",
        "light_needs": "bright",
        "watering_interval_days": "3",
        "acquired_on": (datetime.now(timezone.utc) - timedelta(days=95)).strftime("%Y-%m-%d"),
        "notes": "Loves the sunny window. Water when the top of the soil feels dry. Pinch off flowers to keep the leaves sweet.",
        "image": dict(
            bg_top=(226, 242, 230), bg_bottom=(196, 226, 204), pot_color=(190, 104, 72),
            leaf_colors=[(52, 142, 82), (70, 160, 92), (44, 126, 74)], leaf_offsets=BASIL_LEAVES,
        ),
        "logs": [
            ("watering", "Belal", days_ago(5), "250 ml, soil was dry."),
            ("watering", "Ahmed", days_ago(8), "200 ml."),
            ("pruning", "Mahmoud", days_ago(12), "Trimmed the top leaves for the club dinner."),
            ("watering", "Belal", days_ago(11), "250 ml."),
        ],
    },
    {
        "name": "Snake Plant",
        "species": "Dracaena trifasciata",
        "location": "Library reception desk",
        "light_needs": "low",
        "watering_interval_days": "21",
        "acquired_on": (datetime.now(timezone.utc) - timedelta(days=240)).strftime("%Y-%m-%d"),
        "notes": "Very forgiving. Let the soil dry out completely between waterings — overwatering is the main risk.",
        "image": dict(
            bg_top=(232, 240, 236), bg_bottom=(206, 224, 214), pot_color=(232, 230, 224),
            leaf_colors=[(46, 110, 78), (62, 132, 92), (38, 96, 68)], leaf_offsets=SNAKE_LEAVES,
        ),
        "logs": [
            ("watering", "Abdelrahman", days_ago(0), "300 ml. Soil was completely dry."),
            ("fertilizing", "Abdelrahman", days_ago(35), "Diluted cactus fertilizer, half strength."),
            ("watering", "Mahmoud", days_ago(21), "300 ml."),
        ],
    },
    {
        "name": "Golden Pothos",
        "species": "Epipremnum aureum",
        "location": "CS lab shelf",
        "light_needs": "medium",
        "watering_interval_days": "7",
        "acquired_on": (datetime.now(timezone.utc) - timedelta(days=150)).strftime("%Y-%m-%d"),
        "notes": "Trailing vine near the whiteboard. Keep away from the radiator in winter.",
        "image": dict(
            bg_top=(238, 244, 226), bg_bottom=(214, 230, 196), pot_color=(96, 122, 138),
            leaf_colors=[(92, 158, 74), (126, 176, 84), (74, 138, 66)], leaf_offsets=POTHOS_LEAVES,
        ),
        "logs": [
            ("watering", "Ahmed", days_ago(5), "Watered until it drained through."),
            ("misting", "Belal", days_ago(7), "Misted the leaves."),
            ("fertilizing", "Mahmoud", days_ago(18), "Liquid fertilizer, half dose."),
            ("watering", "Mahmoud", days_ago(12), "250 ml."),
        ],
    },
    {
        "name": "Peace Lily",
        "species": "Spathiphyllum wallisii",
        "location": "Student lounge",
        "light_needs": "medium",
        "watering_interval_days": "5",
        "acquired_on": (datetime.now(timezone.utc) - timedelta(days=2)).strftime("%Y-%m-%d"),
        "notes": "New plant — nobody has watered it yet. It droops slightly when thirsty.",
        "image": dict(
            bg_top=(230, 238, 244), bg_bottom=(204, 220, 232), pot_color=(214, 208, 198),
            leaf_colors=[(48, 120, 86), (64, 140, 98), (40, 104, 76)], leaf_offsets=LILY_LEAVES,
        ),
        "logs": [],
    },
]


def main() -> int:
    parser = argparse.ArgumentParser(description="Seed PlantRelay with synthetic demo data")
    parser.add_argument("--base-url", default="http://localhost:8000")
    args = parser.parse_args()

    client = Client(args.base_url)
    status, _headers, body = client.get("/health")
    if status != 200:
        print(f"PlantRelay is not healthy at {args.base_url} (status {status}). Start it first.")
        return 1

    created = 0
    skipped = 0
    for plant in DEMO_PLANTS:
        status, _headers, body = client.get("/")
        page = body.decode("utf-8", "replace")
        if f">{plant['name']}</a>" in page or f'"{plant["name"]}"' in page:
            print(f"skip   {plant['name']} (already exists)")
            skipped += 1
            continue

        status, _headers, body = client.get("/plants/new")
        token = csrf_token(body.decode("utf-8", "replace"))
        image = make_illustration(**plant["image"])
        status, headers, body = client.post_multipart(
            "/plants/new",
            {
                "csrf_token": token,
                "name": plant["name"],
                "species": plant["species"],
                "location": plant["location"],
                "light_needs": plant["light_needs"],
                "watering_interval_days": plant["watering_interval_days"],
                "acquired_on": plant["acquired_on"],
                "notes": plant["notes"],
            },
            {"photo": (f"{plant['name'].lower().replace(' ', '-')}.png", "image/png", image)},
        )
        if status != 302:
            print(f"ERROR  could not create {plant['name']} (status {status})")
            return 1
        plant_id = int(headers["Location"].rstrip("/").split("/")[-1])

        # Add the oldest care log first so the history reads naturally.
        for care_type, performed_by, performed_at, notes in reversed(plant["logs"]):
            status, _headers, body = client.get(f"/plants/{plant_id}")
            token = csrf_token(body.decode("utf-8", "replace"))
            status, _headers, _body = client.post_form(
                f"/plants/{plant_id}/care-logs",
                {
                    "csrf_token": token,
                    "care_type": care_type,
                    "performed_by": performed_by,
                    "performed_at": performed_at,
                    "notes": notes,
                },
            )
            if status != 302:
                print(f"ERROR  could not add care log for {plant['name']} (status {status})")
                return 1
        print(f"create {plant['name']} (id {plant_id}, {len(plant['logs'])} care records, photo attached)")
        created += 1

    print(f"\nDone: {created} created, {skipped} skipped. Open {args.base_url} to view the dashboard.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
