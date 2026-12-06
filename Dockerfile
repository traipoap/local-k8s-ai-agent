# Build context = repo root (GitHub Actions docker/build-push-action default)
#
# TODO(security): pin the base image by digest for reproducible builds:
#   docker pull python:3.12-slim
#   docker image inspect --format '{{index .RepoDigests 0}}' python:3.12-slim
#   then change the FROM line to: python:3.12-slim@sha256:<digest>
FROM python:3.11.16-trixie

WORKDIR /app

# Install dependencies first to leverage Docker layer caching
COPY app/requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt \
    && apt-get update && apt-get upgrade -y --no-install-recommends \
    && rm -rf /var/lib/apt/lists/*

# Copy application code (main.py + static/)
COPY app/ .

# Run as non-root. UID 10001 must match runAsUser/runAsGroup in k8s/api.yaml.
# Numeric USER (instead of useradd) avoids depending on the passwd package
# being present in the slim base image.
RUN chown -R 10001:10001 /app
USER 10001

EXPOSE 8000

HEALTHCHECK --interval=30s --timeout=3s --start-period=10s --retries=3 \
  CMD python -c "import urllib.request, sys; sys.exit(0 if urllib.request.urlopen('http://127.0.0.1:8000/health', timeout=2).status == 200 else 1)"

CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8000"]
