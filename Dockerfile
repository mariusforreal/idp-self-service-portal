# syntax=docker/dockerfile:1
# ---- build stage: resolve wheels into a venv ----
FROM python:3.13-slim AS build
ENV PIP_NO_CACHE_DIR=1 PIP_DISABLE_PIP_VERSION_CHECK=1
WORKDIR /build
RUN python -m venv /opt/venv
COPY requirements.txt .
RUN /opt/venv/bin/pip install -r requirements.txt \
 # Ship no package manager: pip's vendored libs (urllib3, msgpack) otherwise
 # show up as CVEs in image scans and pip is useless at runtime anyway.
 && /opt/venv/bin/pip uninstall -y pip setuptools wheel 2>/dev/null; \
    rm -rf /opt/venv/lib/python3.13/site-packages/pip* /opt/venv/bin/pip* /root/.cache

# ---- runtime stage: minimal, non-root, read-only-fs friendly ----
FROM python:3.13-slim
ENV PATH="/opt/venv/bin:$PATH" PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
RUN groupadd --gid 10001 app && useradd --uid 10001 --gid 10001 --no-create-home --shell /usr/sbin/nologin app
# The base image's system pip vendors old urllib3/msgpack (scanner CVEs) and the
# app never uses it (it runs from /opt/venv). Remove the whole package manager.
RUN rm -rf /usr/local/lib/python3.13/site-packages/pip \
           /usr/local/lib/python3.13/site-packages/pip-*.dist-info \
           /usr/local/lib/python3.13/ensurepip \
           /usr/local/bin/pip /usr/local/bin/pip3 /usr/local/bin/pip3.13
COPY --from=build /opt/venv /opt/venv
WORKDIR /srv
COPY --chown=root:root app ./app
COPY --chown=root:root templates ./templates
USER 10001:10001
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=3s CMD ["python", "-c", "import urllib.request as u; u.urlopen('http://127.0.0.1:8080/healthz', timeout=2)"]
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8080", "--no-server-header"]
