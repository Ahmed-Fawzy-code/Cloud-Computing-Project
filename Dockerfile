# syntax=docker/dockerfile:1
#
# PlantRelay multi-stage Dockerfile
#   builder -> installs Python dependencies into /opt/venv (cached unless requirements.txt changes)
#   test    -> runtime tools + pytest + moto, used only by compose.test.yaml
#   runtime -> minimal production image, runs as the non-root user "app"
#
# Build the production image:  docker build -t plantrelay-web:local .

# ---------- Stage 1: builder (dependencies only) ----------
FROM python:3.12-slim AS builder

ENV PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PIP_NO_CACHE_DIR=1 \
    PYTHONDONTWRITEBYTECODE=1

RUN python -m venv /opt/venv
ENV PATH="/opt/venv/bin:$PATH"

WORKDIR /app
COPY requirements.txt ./
RUN pip install --no-cache-dir -r requirements.txt

# ---------- Stage 2: test (adds pytest + moto) ----------
FROM python:3.12-slim AS test

ENV PATH="/opt/venv/bin:$PATH" \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

RUN groupadd --gid 1001 app \
    && useradd --uid 1001 --gid app --create-home --home-dir /home/app --shell /usr/sbin/nologin app \
    && mkdir -p /app && chown app:app /app

COPY --from=builder /opt/venv /opt/venv
WORKDIR /app
COPY requirements.txt requirements-dev.txt ./
RUN pip install --no-cache-dir -r requirements-dev.txt
COPY --chown=app:app . .

USER app
CMD ["pytest", "-q"]

# ---------- Stage 3: runtime (production) ----------
FROM python:3.12-slim AS runtime

ENV PATH="/opt/venv/bin:$PATH" \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    UPLOAD_DIR=/app/uploads

# Non-root user (uid/gid 1001). The uploads directory is created with the
# same ownership so the app can write photos when the local backend is used.
RUN groupadd --gid 1001 app \
    && useradd --uid 1001 --gid app --create-home --home-dir /home/app --shell /usr/sbin/nologin app \
    && mkdir -p /app/uploads \
    && chown -R app:app /app

COPY --from=builder /opt/venv /opt/venv

WORKDIR /app
COPY --chown=app:app . .

USER app
EXPOSE 8000

# Docker health check: the /health endpoint checks the database connection.
HEALTHCHECK --interval=15s --timeout=5s --start-period=20s --retries=5 \
    CMD ["python", "-c", "import sys, urllib.request; sys.exit(0 if urllib.request.urlopen('http://127.0.0.1:8000/health', timeout=4).status == 200 else 1)"]

# Create/verify tables, then hand over to Gunicorn.
CMD ["sh", "-c", "python -m app.init_db && exec gunicorn --config gunicorn.conf.py wsgi:app"]
