"""Gunicorn configuration.

Gunicorn is the production web server that runs the Flask app inside the web
container. Values can be tuned with environment variables.
"""
import os

# Inside the container the app always listens on 8000. The Compose "ports"
# mapping decides which host port is published (8000 locally, 80 on EC2).
bind = "0.0.0.0:8000"
workers = int(os.environ.get("GUNICORN_WORKERS", "2"))
threads = int(os.environ.get("GUNICORN_THREADS", "2"))
timeout = int(os.environ.get("GUNICORN_TIMEOUT", "30"))
graceful_timeout = 30

# Send access and error logs to the container's stdout/stderr so that
# "docker compose logs web" shows them.
accesslog = "-"
errorlog = "-"
capture_output = True
