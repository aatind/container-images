# syntax=docker/dockerfile:1
FROM python:3.12.16-alpine3.25

# Refresh Alpine packages before installing Python dependencies: the base
# image's BusyBox/SQLite packages can carry unfixed high-severity CVEs.
RUN apk upgrade --no-cache && \
    pip install --no-cache-dir PyYAML==6.0.5

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

USER 1000:1000
