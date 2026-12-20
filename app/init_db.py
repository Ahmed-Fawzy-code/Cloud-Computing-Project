"""Create the database tables at container startup.

Run as:  python -m app.init_db

The web container waits for PostgreSQL to accept connections (Compose health
check), but on a cold start the database can still take a moment to finish
initialising. This module retries for a while and exits non-zero with a clear
message if the database never becomes reachable.
"""
import sys
import time

from sqlalchemy.exc import InterfaceError, OperationalError

from app import create_app
from app.extensions import db


def init_db(attempts: int = 30, delay_seconds: float = 2.0) -> None:
    app = create_app()
    with app.app_context():
        last_error = None
        for attempt in range(1, attempts + 1):
            try:
                db.create_all()
                print("[init_db] database tables are ready.", flush=True)
                return
            except (OperationalError, InterfaceError) as exc:
                last_error = exc
                print(
                    f"[init_db] database not ready (attempt {attempt}/{attempts}); retrying in {delay_seconds:.0f}s",
                    flush=True,
                )
                db.session.remove()
                db.engine.dispose()
                time.sleep(delay_seconds)
        print(f"[init_db] could not connect to the database: {last_error}", file=sys.stderr, flush=True)
        sys.exit(1)


if __name__ == "__main__":
    init_db()
