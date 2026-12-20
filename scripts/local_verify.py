#!/usr/bin/env python3
"""Local verification run for PlantRelay (rehearsal for tests T2, T3, T6 and T8).

Runs against the local Docker Compose stack and writes real command outputs to
evidence/local/. It mutates the local stack on purpose (recreates the web
container, stops the db container briefly), so use it on a development machine
only - never on the EC2 instance.

Prerequisites:
    docker compose up -d --build        # stack is running
    python scripts/local_verify.py      # Python 3.10+, standard library only

Evidence files written to evidence/local/:
    01-container-status.txt
    02-network-isolation.txt
    03-persistence.txt
    04-failure-recovery.txt
    05-logs.txt
"""
import argparse
import hashlib
import json
import socket
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from smoke_test import Client, csrf_token, make_png  # noqa: E402


class Evidence:
    def __init__(self, directory: Path):
        self.directory = directory
        self.directory.mkdir(parents=True, exist_ok=True)
        self.checks = []

    def write(self, filename: str, lines: list[str]) -> None:
        header = [
            f"Generated: {datetime.now(timezone.utc).isoformat(timespec='seconds')} (UTC)",
            "",
        ]
        (self.directory / filename).write_text("\n".join(header + lines) + "\n", encoding="utf-8")
        print(f"       -> wrote evidence/local/{filename}")

    def check(self, lines: list[str], name: str, condition: bool, detail: str = "") -> bool:
        ok = bool(condition)
        self.checks.append((name, ok))
        lines.append(f"[{'PASS' if ok else 'FAIL'}] {name}" + (f" - {detail}" if detail else ""))
        print(f"[{'PASS' if ok else 'FAIL'}] {name}" + (f" - {detail}" if detail else ""))
        return ok


def run(command: list[str], timeout: int = 180) -> tuple[int, str]:
    try:
        proc = subprocess.run(command, capture_output=True, text=True, timeout=timeout)
        return proc.returncode, (proc.stdout + proc.stderr).strip()
    except FileNotFoundError:
        return 127, f"command not found: {command[0]}"
    except subprocess.TimeoutExpired:
        return 124, f"timed out after {timeout}s: {' '.join(command)}"


def section(lines: list[str], title: str, command: str, output: str) -> None:
    lines.append("")
    lines.append(f"===== {title} =====")
    lines.append(f"$ {command}")
    lines.append(output if output else "(no output)")


def wait_for_health(client: Client, expected_status: int, timeout: float = 90.0):
    """Poll GET /health until it returns expected_status. Returns (ok, seconds, last_result)."""
    started = time.monotonic()
    last = None
    while time.monotonic() - started < timeout:
        try:
            status, _headers, body = client.get("/health")
            last = (status, body.decode("utf-8", "replace").strip())
            if status == expected_status:
                return True, time.monotonic() - started, last
        except Exception as exc:  # connection refused while the container restarts
            last = ("no response", str(exc))
        time.sleep(1.0)
    return False, time.monotonic() - started, last


def main() -> int:
    parser = argparse.ArgumentParser(description="PlantRelay local verification and evidence capture")
    parser.add_argument("--base-url", default="http://localhost:8000")
    parser.add_argument("--evidence-dir", default="evidence/local")
    args = parser.parse_args()

    evidence = Evidence(Path(args.evidence_dir))
    client = Client(args.base_url)
    compose = ["docker", "compose"]

    rc, identity = run(["docker", "info", "--format", "{{.ServerVersion}} ({{.OSType}})"])
    if rc != 0:
        print("Docker is not available:", identity)
        return 1
    ok, seconds, last = wait_for_health(client, 200, timeout=15)
    if not ok:
        print(f"PlantRelay is not healthy at {args.base_url}: {last}. Run 'docker compose up -d --build' first.")
        return 1

    # ------------------------------------------------------------------ T2
    lines: list[str] = []
    rc, ps_output = run(compose + ["ps"])
    section(lines, "Compose services and health status", "docker compose ps", ps_output)
    rc, ps_all = run(compose + ["ps", "-a", "--format", "table {{.Name}}\t{{.Service}}\t{{.Status}}"])
    section(lines, "All containers", "docker compose ps -a", ps_all)
    status, headers, body = client.get("/health")
    section(lines, "Application health endpoint", f"GET {args.base_url}/health", f"HTTP {status}\n{body.decode()}")
    evidence.check(lines, "web and db containers are both running and healthy",
                   "plantrelay-web-1" in ps_output and "plantrelay-db-1" in ps_output
                   and ps_output.count("(healthy)") >= 2)
    evidence.check(lines, "GET /health reports database ok", status == 200 and json.loads(body).get("database") == "ok")
    web_id = run(compose + ["ps", "-q", "web"])[1].strip()
    db_id = run(compose + ["ps", "-q", "db"])[1].strip()
    rc, stats = run(["docker", "stats", "--no-stream", "--format",
                     "table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.MemPerc}}\t{{.PIDs}}", web_id, db_id])
    section(lines, "One-shot resource snapshot", "docker stats --no-stream <web> <db>", stats)
    evidence.write("01-container-status.txt", lines)

    # ------------------------------------------------------------------ T6 (local part)
    lines = []
    rc, port_output = run(compose + ["port", "db", "5432"])
    section(lines, "Is the database port published to the host?", "docker compose port db 5432",
            f"exit code: {rc}\n{port_output!r}  (Compose prints ':0' when no host port is published)")
    # Compose v5 prints ":0" (and exits 0) when the service publishes no host port.
    published = port_output.strip()
    evidence.check(lines, "docker compose port db 5432 reports no published port",
                   rc != 0 or published in ("", ":0") or published.endswith(":0"))

    rc, ports_json = run(["docker", "inspect", db_id, "--format", "{{json .NetworkSettings.Ports}}"])
    section(lines, "Database container port bindings", f"docker inspect {db_id} --format '{{{{json .NetworkSettings.Ports}}}}'", ports_json)
    evidence.check(lines, "db container has no host port binding for 5432/tcp",
                   json.loads(ports_json or "{}").get("5432/tcp") is None)

    try:
        socket.create_connection(("127.0.0.1", 5432), timeout=2).close()
        host_db_reachable = True
    except OSError as exc:
        host_db_reachable = False
        host_db_detail = f"{type(exc).__name__}: {exc}"
    section(lines, "Blocked path 1: connect from the host to 127.0.0.1:5432", "python: socket.create_connection(('127.0.0.1', 5432), timeout=2)",
            "UNEXPECTED: connection succeeded" if host_db_reachable else f"Connection refused/blocked as expected ({host_db_detail})")
    evidence.check(lines, "host cannot reach PostgreSQL on 127.0.0.1:5432", not host_db_reachable, host_db_detail)

    web_port = args.base_url.split("//", 1)[-1]
    web_host = web_port.split(":")[0]
    try:
        socket.create_connection((web_host, 5432), timeout=2).close()
        web_db_reachable = True
        web_db_detail = "connection succeeded"
    except OSError as exc:
        web_db_reachable = False
        web_db_detail = f"{type(exc).__name__}: {exc}"
    section(lines, "Blocked path 2: connect to port 5432 on the web host address", f"python: socket.create_connection(('{web_host}', 5432), timeout=2)",
            "UNEXPECTED: connection succeeded" if web_db_reachable else f"Connection refused/blocked as expected ({web_db_detail})")
    evidence.check(lines, f"no database port is exposed on {web_host}:5432", not web_db_reachable, web_db_detail)

    allowed_cmd = ["exec", "-T", "web", "python", "-c",
                   "import socket; s=socket.create_connection(('db', 5432), 3); "
                   "print('connected to db:5432 from web container, peer =', s.getpeername()); s.close()"]
    rc, allowed_output = run(compose + allowed_cmd)
    section(lines, "Allowed path: web container connects to db:5432 over the Compose network",
            "docker compose exec -T web python -c \"socket.create_connection(('db', 5432))\"",
            f"exit code: {rc}\n{allowed_output}")
    evidence.check(lines, "web container can reach db:5432 over the internal Compose network",
                   rc == 0 and "connected to db:5432" in allowed_output)
    evidence.write("02-network-isolation.txt", lines)

    # ------------------------------------------------------------------ T3
    lines = []
    stamp = datetime.now(timezone.utc).strftime("%Y%m%d%H%M%S")
    plant_name = f"Persistence Check {stamp}"
    photo = make_png((30, 110, 170))
    photo_sha = hashlib.sha256(photo).hexdigest()
    status, _headers, body = client.get("/plants/new")
    token = csrf_token(body.decode("utf-8", "replace"))
    status, headers, body = client.post_multipart(
        "/plants/new",
        {"csrf_token": token, "name": plant_name, "species": "Synthetic test plant",
         "location": "Persistence test", "light_needs": "medium",
         "watering_interval_days": "7", "notes": "Created by scripts/local_verify.py"},
        {"photo": ("persistence.png", "image/png", photo)},
    )
    location = headers.get("Location", "")
    plant_id = int(location.rstrip("/").split("/")[-1]) if status == 302 else None
    section(lines, "Step 1: register a plant with a photo", "POST /plants/new (multipart)", f"HTTP {status}, Location: {location}")
    evidence.check(lines, "test plant registered with photo", status == 302 and plant_id is not None, f"plant id {plant_id}")
    if plant_id is None:
        evidence.write("03-persistence.txt", lines)
        return 1

    status, _h, body = client.get(f"/plants/{plant_id}/photo")
    section(lines, "Step 2: read the photo before recreation", f"GET /plants/{plant_id}/photo",
            f"HTTP {status}, bytes={len(body)}, sha256={hashlib.sha256(body).hexdigest()}")
    evidence.check(lines, "photo readable before recreation", status == 200 and hashlib.sha256(body).hexdigest() == photo_sha)

    rc, recreate_output = run(compose + ["up", "-d", "--force-recreate", "--no-deps", "web"])
    section(lines, "Step 3: recreate the web container", "docker compose up -d --force-recreate --no-deps web",
            f"exit code: {rc}\n{recreate_output}")
    ok, seconds, last = wait_for_health(client, 200, timeout=90)
    evidence.check(lines, "web becomes healthy again after container recreation", ok, f"{seconds:.1f}s, last={last}")

    status, _h, detail = client.get(f"/plants/{plant_id}")
    detail_text = detail.decode("utf-8", "replace")
    status_photo, _h, photo_after = client.get(f"/plants/{plant_id}/photo")
    section(lines, "Step 4: verify data after web container recreation",
            f"GET /plants/{plant_id} and GET /plants/{plant_id}/photo",
            f"detail HTTP {status}, name present: {plant_name in detail_text}\n"
            f"photo HTTP {status_photo}, bytes={len(photo_after)}, sha256={hashlib.sha256(photo_after).hexdigest()}")
    evidence.check(lines, "plant record survives web container recreation", status == 200 and plant_name in detail_text)
    evidence.check(lines, "photo file survives web container recreation",
                   status_photo == 200 and hashlib.sha256(photo_after).hexdigest() == photo_sha)

    rc, down_output = run(compose + ["down"])
    section(lines, "Step 5: stop and remove containers and the Compose network (volumes kept)",
            "docker compose down", f"exit code: {rc}\n{down_output}")
    rc, up_output = run(compose + ["up", "-d"])
    section(lines, "Step 6: start the stack again from scratch", "docker compose up -d", f"exit code: {rc}\n{up_output}")
    ok, seconds, last = wait_for_health(client, 200, timeout=120)
    evidence.check(lines, "stack becomes healthy after 'docker compose down' + 'up -d'", ok, f"{seconds:.1f}s, last={last}")

    status, _h, detail = client.get(f"/plants/{plant_id}")
    detail_text = detail.decode("utf-8", "replace")
    status_photo, _h, photo_after = client.get(f"/plants/{plant_id}/photo")
    section(lines, "Step 7: verify data after full stack restart",
            f"GET /plants/{plant_id} and GET /plants/{plant_id}/photo",
            f"detail HTTP {status}, name present: {plant_name in detail_text}\n"
            f"photo HTTP {status_photo}, bytes={len(photo_after)}, sha256={hashlib.sha256(photo_after).hexdigest()}")
    evidence.check(lines, "plant record survives full stack restart (named volumes)", status == 200 and plant_name in detail_text)
    evidence.check(lines, "photo file survives full stack restart (named volumes)",
                   status_photo == 200 and hashlib.sha256(photo_after).hexdigest() == photo_sha)

    # Clean up the test plant so the local demo data stays tidy.
    token = csrf_token(detail_text)
    status, _h, _b = client.post_form(f"/plants/{plant_id}/delete", {"csrf_token": token})
    status_after, _h, _b = client.get(f"/plants/{plant_id}")
    section(lines, "Step 8: delete the persistence-test plant", f"POST /plants/{plant_id}/delete then GET /plants/{plant_id}",
            f"delete HTTP {status}, follow-up GET HTTP {status_after}")
    evidence.check(lines, "test plant deleted cleanly", status == 302 and status_after == 404)
    evidence.write("03-persistence.txt", lines)

    # ------------------------------------------------------------------ T8
    lines = []
    restarts_before = run(["docker", "inspect", "plantrelay-web-1", "--format", "{{.RestartCount}}"])[1].strip()
    # A real crash = the application process dies inside the running container.
    # (Note: 'docker compose kill web' is an explicit stop request, so Docker's
    # restart policy deliberately does NOT restart a container stopped that way.)
    crash_cmd = [
        "exec", "-T", "web", "python", "-c",
        "import os, signal, pathlib\n"
        "for p in pathlib.Path('/proc').iterdir():\n"
        "    if not p.name.isdigit(): continue\n"
        "    try:\n"
        "        cmd = (p / 'cmdline').read_bytes().replace(b'\\x00', b' ').decode()\n"
        "        ppid = (p / 'stat').read_text().split(') ', 1)[1].split()[1]\n"
        "    except Exception:\n"
        "        continue\n"
        "    if 'gunicorn' in cmd and ppid == '1':\n"
        "        print('sending SIGKILL to gunicorn master pid', p.name, flush=True)\n"
        "        os.kill(int(p.name), signal.SIGKILL)\n",
    ]
    rc, kill_output = run(compose + crash_cmd)
    section(lines, "Failure 1: crash the application process inside the web container",
            "docker compose exec -T web python -c \"... os.kill(gunicorn_master_pid, SIGKILL)\"",
            f"exit code: {rc}\n{kill_output}")
    ok, seconds, last = wait_for_health(client, 200, timeout=90)
    restarts_after = run(["docker", "inspect", "plantrelay-web-1", "--format", "{{.RestartCount}}"])[1].strip()
    section(lines, "Recovery 1: restart policy brings the web container back",
            "poll GET /health until HTTP 200",
            f"recovered: {ok}\nrecovery time: {seconds:.1f}s\nlast response: {last}\n"
            f"RestartCount before={restarts_before} after={restarts_after}")
    evidence.check(lines, "web container recovers automatically after the app process crashes (restart: unless-stopped)",
                   ok and restarts_after != restarts_before, f"recovery time {seconds:.1f}s, RestartCount {restarts_before} -> {restarts_after}")
    rc, ps_output = run(compose + ["ps"])
    section(lines, "Status after recovery 1", "docker compose ps", ps_output)
    rc, logs_after_kill = run(compose + ["logs", "--tail", "6", "web"])
    section(lines, "Web logs after the crash/restart", "docker compose logs --tail 6 web", logs_after_kill)

    rc, stop_output = run(compose + ["stop", "db"])
    section(lines, "Failure 2: stop the database container", "docker compose stop db", f"exit code: {rc}\n{stop_output}")
    ok_db_down, seconds_down, last_down = wait_for_health(client, 503, timeout=45)
    section(lines, "Diagnosis: /health reports the database failure",
            "poll GET /health until HTTP 503", f"observed 503: {ok_db_down}\nafter: {seconds_down:.1f}s\nlast response: {last_down}")
    evidence.check(lines, "/health returns 503 while the database is stopped", ok_db_down, f"{last_down}")
    rc, web_logs = run(compose + ["logs", "--tail", "12", "web"])
    section(lines, "Web logs during the database outage", "docker compose logs --tail 12 web", web_logs)

    rc, start_output = run(compose + ["start", "db"])
    section(lines, "Recovery 2: start the database container again", "docker compose start db", f"exit code: {rc}\n{start_output}")
    ok_recovered, seconds_up, last_up = wait_for_health(client, 200, timeout=120)
    section(lines, "Recovery 2: /health returns to 200 without restarting the web container",
            "poll GET /health until HTTP 200", f"recovered: {ok_recovered}\nafter: {seconds_up:.1f}s\nlast response: {last_up}")
    evidence.check(lines, "web recovers after the database restarts (pool_pre_ping reconnects)", ok_recovered, f"{seconds_up:.1f}s")
    ok, seconds, _last = wait_for_health(client, 200, timeout=5)
    # The db healthcheck runs every 10s, so give it a moment to report healthy again.
    ps_output = ""
    ps_deadline = time.monotonic() + 45
    while time.monotonic() < ps_deadline:
        rc, ps_output = run(compose + ["ps"])
        if ps_output.count("(healthy)") >= 2:
            break
        time.sleep(2)
    section(lines, "Final status", "docker compose ps", ps_output)
    evidence.check(lines, "both containers report healthy at the end",
                   ps_output.count("(healthy)") >= 2 and "plantrelay-web-1" in ps_output and "plantrelay-db-1" in ps_output)
    evidence.write("04-failure-recovery.txt", lines)

    # ------------------------------------------------------------------ logs
    lines = []
    rc, logs = run(compose + ["logs", "--tail", "20", "web"])
    section(lines, "Recent web container logs", "docker compose logs --tail 20 web", logs)
    rc, logs = run(compose + ["logs", "--tail", "20", "db"])
    section(lines, "Recent db container logs", "docker compose logs --tail 20 db", logs)
    evidence.write("05-logs.txt", lines)

    passed = sum(1 for _n, ok in evidence.checks if ok)
    failed = len(evidence.checks) - passed
    print(f"\nLocal verification: {passed} checks passed, {failed} failed")
    return 0 if failed == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
