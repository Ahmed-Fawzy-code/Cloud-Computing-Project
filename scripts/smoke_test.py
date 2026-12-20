#!/usr/bin/env python3
"""PlantRelay end-to-end smoke test (Python standard library only).

Drives a RUNNING PlantRelay instance through both main workflows:
  1. register a plant with a photo, record care, edit the plant, replace the photo
  2. view care history, list photo versions, restore an older photo version

Usage:
    python scripts/smoke_test.py                         # default http://localhost:8000
    python scripts/smoke_test.py --base-url http://<EC2-public-ip>
    python scripts/smoke_test.py --cleanup               # delete the test plant afterwards

Exit code 0 = every check passed.
"""
import argparse
import http.cookiejar
import json
import re
import struct
import sys
import urllib.error
import urllib.parse
import urllib.request
import uuid
import zlib


def make_png(rgb, width=8, height=8) -> bytes:
    """Create a small valid PNG image with the given colour."""
    def chunk(tag: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    raw = (b"\x00" + bytes(rgb) * width) * height
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(raw))
        + chunk(b"IEND", b"")
    )


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None  # return 3xx responses to the caller instead of following them


class Client:
    def __init__(self, base_url: str):
        self.base_url = base_url.rstrip("/")
        self.jar = http.cookiejar.CookieJar()
        self.opener = urllib.request.build_opener(
            urllib.request.HTTPCookieProcessor(self.jar), NoRedirect()
        )

    def request(self, method: str, path: str, data=None, headers=None):
        req = urllib.request.Request(self.base_url + path, data=data, method=method, headers=headers or {})
        try:
            with self.opener.open(req, timeout=20) as resp:
                return resp.status, dict(resp.headers), resp.read()
        except urllib.error.HTTPError as err:
            return err.code, dict(err.headers), err.read()

    def get(self, path):
        return self.request("GET", path)

    def get_follow(self, path, max_redirects=5):
        """GET a resource, following cross-origin redirects (S3 presigned URLs).

        The S3 backend answers /plants/<id>/photo with a 302 to a short-lived
        presigned S3 URL, so the bytes are fetched from that URL without the
        application's cookies. Local storage returns 200 directly.
        """
        status, headers, body = self.get(path)
        for _ in range(max_redirects):
            if status not in (301, 302, 303, 307, 308):
                break
            location = headers.get("Location") or headers.get("location")
            if not location:
                break
            target = urllib.parse.urljoin(self.base_url + path, location)
            try:
                with urllib.request.urlopen(urllib.request.Request(target, method="GET"), timeout=20) as resp:
                    return resp.status, dict(resp.headers), resp.read()
            except urllib.error.HTTPError as err:
                return err.code, dict(err.headers), err.read()
        return status, headers, body

    def post_form(self, path, fields: dict):
        body = urllib.parse.urlencode(fields).encode()
        return self.request("POST", path, data=body, headers={"Content-Type": "application/x-www-form-urlencoded"})

    def post_multipart(self, path, fields: dict, files: dict):
        boundary = "----plantrelay" + uuid.uuid4().hex
        parts = []
        for name, value in fields.items():
            parts.append(
                f'--{boundary}\r\nContent-Disposition: form-data; name="{name}"\r\n\r\n{value}\r\n'.encode()
            )
        for name, (filename, content_type, content) in files.items():
            parts.append(
                f'--{boundary}\r\nContent-Disposition: form-data; name="{name}"; filename="{filename}"\r\n'
                f"Content-Type: {content_type}\r\n\r\n".encode()
                + content
                + b"\r\n"
            )
        parts.append(f"--{boundary}--\r\n".encode())
        return self.request(
            "POST", path, data=b"".join(parts), headers={"Content-Type": f"multipart/form-data; boundary={boundary}"}
        )


def csrf_token(html: str) -> str:
    match = re.search(r'name="csrf_token" value="([^"]+)"', html)
    if not match:
        raise AssertionError("CSRF token not found in page")
    return match.group(1)


def main() -> int:
    parser = argparse.ArgumentParser(description="PlantRelay end-to-end smoke test")
    parser.add_argument("--base-url", default="http://localhost:8000")
    parser.add_argument("--cleanup", action="store_true", help="delete the smoke-test plant at the end")
    args = parser.parse_args()

    client = Client(args.base_url)
    results = []

    def check(name: str, condition: bool, detail: str = "") -> None:
        results.append((name, bool(condition), detail))
        mark = "PASS" if condition else "FAIL"
        print(f"[{mark}] {name}" + (f" - {detail}" if detail else ""), flush=True)

    print(f"PlantRelay smoke test against {args.base_url}\n")

    # 1. Health endpoint -----------------------------------------------------
    status, _headers, body = client.get("/health")
    health = json.loads(body) if status == 200 else {}
    check("GET /health returns 200", status == 200, f"status={status}")
    check("health reports database ok", health.get("database") == "ok", f"payload={health}")

    # 2. Dashboard + CSRF token ---------------------------------------------
    status, _headers, body = client.get("/")
    check("GET / dashboard loads", status == 200, f"status={status}")

    # 2. Registration form + CSRF token -------------------------------------
    status, _headers, body = client.get("/plants/new")
    check("GET /plants/new registration form loads", status == 200, f"status={status}")
    token = csrf_token(body.decode("utf-8", "replace"))

    # 3. Register a plant with a photo (workflow 1) -------------------------
    photo_v1 = make_png((40, 140, 70))
    photo_v2 = make_png((190, 60, 40))
    status, headers, body = client.post_multipart(
        "/plants/new",
        {
            "csrf_token": token,
            "name": "Smoke Test Basil",
            "species": "Ocimum basilicum",
            "location": "Automated test shelf",
            "light_needs": "bright",
            "watering_interval_days": "4",
            "acquired_on": "2026-12-01",
            "notes": "Created by scripts/smoke_test.py",
        },
        {"photo": ("smoke-v1.png", "image/png", photo_v1)},
    )
    location = headers.get("Location", "")
    match = re.search(r"/plants/(\d+)$", location)
    check("POST /plants/new redirects to the new plant", status == 302 and match is not None, f"status={status} location={location}")
    if not match:
        print("Cannot continue without a plant id.")
        return 1
    plant_id = int(match.group(1))
    print(f"       -> created plant id {plant_id}")

    status, _headers, body = client.get(f"/plants/{plant_id}")
    detail = body.decode("utf-8", "replace")
    check("plant detail shows the registered name", status == 200 and "Smoke Test Basil" in detail)
    check("new plant starts with no watering logged", "No watering logged yet" in detail)

    status, headers, body = client.get_follow(f"/plants/{plant_id}/photo")
    check(
        "photo is served from storage",
        status == 200 and headers.get("Content-Type", "").startswith("image/png") and body == photo_v1,
        f"status={status} bytes={len(body)}",
    )

    # 4. Record a care activity ---------------------------------------------
    token = csrf_token(detail)
    status, headers, _body = client.post_form(
        f"/plants/{plant_id}/care-logs",
        {
            "csrf_token": token,
            "care_type": "watering",
            "performed_by": "Smoke Tester",
            "notes": "250 ml, automated check",
        },
    )
    check("POST care log redirects to care history", status == 302 and headers.get("Location", "").endswith("#care-history"), f"status={status}")

    status, _headers, body = client.get(f"/plants/{plant_id}")
    detail = body.decode("utf-8", "replace")
    check("care history lists the new record", "Smoke Tester" in detail and "250 ml, automated check" in detail)
    check("watering status updates after logging", "Next watering in 4 days" in detail)

    # 5. Edit the plant and replace the photo (workflow 2) ------------------
    token = csrf_token(detail)
    status, headers, _body = client.post_multipart(
        f"/plants/{plant_id}/edit",
        {
            "csrf_token": token,
            "name": "Smoke Test Basil (edited)",
            "species": "Ocimum basilicum",
            "location": "Automated test shelf",
            "light_needs": "bright",
            "watering_interval_days": "4",
            "acquired_on": "2026-12-01",
            "notes": "Updated by scripts/smoke_test.py",
        },
        {"photo": ("smoke-v2.png", "image/png", photo_v2)},
    )
    check("POST edit redirects to the plant", status == 302 and headers.get("Location", "").endswith(f"/plants/{plant_id}"), f"status={status}")

    status, _headers, body = client.get(f"/plants/{plant_id}")
    check("edited name is shown", "Smoke Test Basil (edited)" in body.decode("utf-8", "replace"))

    status, _headers, body = client.get_follow(f"/plants/{plant_id}/photo")
    check("current photo is the replacement", status == 200 and body == photo_v2, f"status={status} bytes={len(body)}")

    # 6. Photo version history + restore ------------------------------------
    status, _headers, body = client.get(f"/plants/{plant_id}/photo/history")
    history = body.decode("utf-8", "replace")
    version_ids = re.findall(r'name="version_id" value="([^"]+)"', history)
    check(
        "photo history lists current + previous version",
        status == 200 and "Current" in history and "Previous" in history and len(version_ids) >= 1,
        f"restorable_versions={len(version_ids)}",
    )
    if version_ids:
        token = csrf_token(history)
        status, headers, _body = client.post_form(
            f"/plants/{plant_id}/photo/restore", {"csrf_token": token, "version_id": version_ids[0]}
        )
        check("restore version redirects back to history", status == 302, f"status={status}")
        status, _headers, body = client.get_follow(f"/plants/{plant_id}/photo")
        check("restored photo matches the original upload", status == 200 and body == photo_v1, f"status={status} bytes={len(body)}")
        status, _headers, body = client.get(f"/plants/{plant_id}/photo/history")
        restored_history = body.decode("utf-8", "replace")
        remaining_previous = len(re.findall(r'name="version_id" value="([^"]+)"', restored_history))
        check("restore keeps all earlier versions", remaining_previous >= 2, f"previous_versions={remaining_previous}")

    # 7. Dashboard shows the plant ------------------------------------------
    status, _headers, body = client.get("/")
    check("dashboard lists the plant", status == 200 and "Smoke Test Basil (edited)" in body.decode("utf-8", "replace"))

    # 8. Optional cleanup ----------------------------------------------------
    if args.cleanup:
        status, _headers, body = client.get(f"/plants/{plant_id}")
        token = csrf_token(body.decode("utf-8", "replace"))
        status, _headers, _body = client.post_form(f"/plants/{plant_id}/delete", {"csrf_token": token})
        check("cleanup deletes the smoke-test plant", status == 302, f"status={status}")
        status, _headers, _body = client.get(f"/plants/{plant_id}")
        check("deleted plant returns 404", status == 404, f"status={status}")

    passed = sum(1 for _name, ok, _detail in results if ok)
    failed = len(results) - passed
    print(f"\n{passed} checks passed, {failed} failed")
    if not args.cleanup:
        print(f"Smoke-test plant id {plant_id} was kept for manual inspection at {args.base_url}/plants/{plant_id}")
    return 0 if failed == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
