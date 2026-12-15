# syntax=docker/dockerfile:1
ARG ALPINE_VERSION=3.24.1

# --- TrueNAS API client ------------------------------------------------------
# The client is not on PyPI; upstream says to install the git tag matching the
# server release. Everything here is pure Python, so this stage runs once on
# the build host's own architecture and is copied into every target platform.
FROM --platform=$BUILDPLATFORM alpine:${ALPINE_VERSION} AS client
ARG TRUENAS_VERSION=27.0.1
RUN apk add --no-cache py3-pip
ADD https://github.com/truenas/api_client.git#TS-${TRUENAS_VERSION} /src
COPY requirements.txt /
RUN set -eux; \
    pip install --no-cache-dir --no-compile --target /opt/site -r /requirements.txt; \
    pip install --no-cache-dir --no-compile --no-deps --target /opt/site /src; \
    rm -rf /opt/site/bin

# --- runtime, fully non-root, uid/gid 10001 ----------------------------------
FROM alpine:${ALPINE_VERSION}
RUN set -eux; \
    apk upgrade --no-cache; \
    apk add --no-cache ca-certificates python3 supercronic tzdata; \
    addgroup -g 10001 unlock; \
    adduser -D -H -u 10001 -G unlock -s /sbin/nologin unlock

COPY --from=client /opt/site /opt/site
COPY LICENSE /usr/share/licenses/truenas-zfs-unlock/LICENSE
COPY --chmod=755 entry.sh /entry.sh
COPY --chmod=755 unlock.py /usr/local/bin/unlock

ENV TZ=UTC \
    PYTHONPATH=/opt/site \
    PYTHONDONTWRITEBYTECODE=1

USER 10001:10001

CMD ["/entry.sh"]
