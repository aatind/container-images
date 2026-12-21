# syntax=docker/dockerfile:1
FROM python:3.12.16-alpine3.25

# model-watch.py parses the Hermes provider config with PyYAML. Keep the
# dependency in the image rather than installing it into a read-only pod.
RUN pip install --no-cache-dir PyYAML==6.0.5

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

USER 1000:1000
