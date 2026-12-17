# syntax=docker/dockerfile:1

# ---------- Base: dependencias de la aplicación ----------
FROM python:3.12-slim AS base
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1
WORKDIR /app
COPY requirements.txt .
RUN pip install -r requirements.txt

# ---------- Pruebas: docker build --target test . ----------
FROM base AS test
COPY requirements-dev.txt .
RUN pip install -r requirements-dev.txt
COPY . .
RUN python -m pytest -q

# ---------- Ejecución ----------
FROM base AS runtime
# Usuario sin privilegios; uid 1000 coincide con el primer usuario habitual en Linux.
ARG APP_UID=1000
RUN useradd --uid ${APP_UID} --create-home --shell /usr/sbin/nologin tfgboost
COPY app ./app
COPY scripts ./scripts
COPY docs ./docs
COPY README.md .
RUN mkdir -p /app/data /app/uploads && chown -R tfgboost:tfgboost /app/data /app/uploads
USER tfgboost
ENV TFGBOOST_DATA_DIR=/app/data \
    TFGBOOST_UPLOAD_DIR=/app/uploads
VOLUME ["/app/data", "/app/uploads"]
EXPOSE 8000
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
    CMD python -c "import urllib.request,sys; sys.exit(0 if urllib.request.urlopen('http://127.0.0.1:8000/health', timeout=4).status == 200 else 1)"
# --proxy-headers: detrás de un proxy inverso (HTTPS de la universidad) respeta X-Forwarded-*.
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000", "--proxy-headers", "--forwarded-allow-ips", "*"]
