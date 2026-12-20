"""WSGI entry point used by Gunicorn (see Dockerfile CMD)."""
from app import create_app

app = create_app()
