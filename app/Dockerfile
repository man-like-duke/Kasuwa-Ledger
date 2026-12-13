# syntax=docker/dockerfile:1
#
# Digest pinning (do this before any shared/production build):
#   docker buildx imagetools inspect python:3.12-slim --format '{{json .Manifest}}'
# Replace the tag below with python:3.12-slim@sha256:<digest>. Both stages must use the same
# digest so the venv's interpreter matches the runtime interpreter exactly.
ARG PYTHON_IMAGE=python:3.12-slim

# ---------------------------------------------------------------------------- builder
# Dependencies are installed into a throwaway venv. All runtime dependencies ship manylinux
# wheels (psycopg[binary]), so no compiler or apt packages are needed here.
FROM ${PYTHON_IMAGE} AS builder

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

WORKDIR /build
COPY requirements.txt ./
RUN python -m venv /opt/venv \
    && /opt/venv/bin/pip install --no-cache-dir -r requirements.txt

# ---------------------------------------------------------------------------- runtime
# No build tools, pip cache or source tree from the builder survive into this stage.
FROM ${PYTHON_IMAGE} AS runtime

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PATH="/opt/venv/bin:${PATH}"

WORKDIR /app

# Debian ships security updates between base-image rebuilds. A stale python:3.12-slim
# carried fixable HIGH CVEs (glibc, OpenSSL, zstd) that the Trivy gate correctly rejected.
# Upgrade only the affected packages to their current security candidate. Deliberately
# unpinned: the candidate *is* the fix, and pinning a point release breaks the build the
# moment Debian supersedes it. DL3008 is scoped to this single instruction.
# hadolint ignore=DL3008
RUN apt-get update \
    && apt-get install -y --no-install-recommends --only-upgrade \
        libc-bin \
        libssl3t64 \
        libzstd1 \
        openssl \
        openssl-provider-legacy \
    && rm -rf /var/lib/apt/lists/*

RUN groupadd --system --gid 10001 kasuwa \
    && useradd --system --uid 10001 --gid kasuwa \
        --no-create-home --home-dir /app --shell /usr/sbin/nologin kasuwa

COPY --from=builder /opt/venv /opt/venv
COPY --chown=kasuwa:kasuwa alembic.ini ./
COPY --chown=kasuwa:kasuwa app ./app

# Numeric UID keeps the runtime identity stable even if /etc/passwd is replaced.
USER 10001:10001

EXPOSE 8000

# python is guaranteed present; curl is not installed in the slim image.
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
    CMD ["python", "-c", "import sys,urllib.request; sys.exit(0 if urllib.request.urlopen('http://127.0.0.1:8000/health', timeout=3).status == 200 else 1)"]

# One worker deliberately: 2 workers plus the parent process exceed the 160 MB container
# limit (see docs/known-limitations.md). "At most 2" is satisfied with one.
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000", "--workers", "1", "--no-access-log"]
