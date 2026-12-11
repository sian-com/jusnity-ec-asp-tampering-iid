FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

RUN groupadd -r appuser && useradd -r -g appuser -s /sbin/nologin appuser

WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY main.py .
COPY tenants/ /opt/lab_tenants_src/
# Layer 2: checkout scripts are baked into the image, owned by root and read-only.
#          Only each tenant's content/ (notices) is writable by the app user.
# Layer 3: the trusted SHA-384 manifest is computed at build time (root-owned, read-only).
RUN set -eu; \
    install -d -o root -g root -m 0555 /app/checkout_static; \
    install -d -o root -g root -m 0755 /srv/tenants; \
    for d in /opt/lab_tenants_src/*/; do \
      s="$(basename "$d")"; \
      install -d -o root -g root -m 0555 "/app/checkout_static/$s"; \
      install -o root -g root -m 0444 "$d/checkout.js" "/app/checkout_static/$s/checkout.js"; \
      install -d -o root -g root -m 0755 "/srv/tenants/$s"; \
      install -d -o appuser -g appuser -m 0755 "/srv/tenants/$s/content"; \
      install -o appuser -g appuser -m 0644 "$d"content/* "/srv/tenants/$s/content/"; \
    done; \
    rm -rf /opt/lab_tenants_src; \
    python3 -c "import base64,hashlib,json,pathlib; d=pathlib.Path('/app/checkout_static'); print(json.dumps({p.name: base64.b64encode(hashlib.sha384((p/'checkout.js').read_bytes()).digest()).decode() for p in sorted(d.iterdir()) if p.is_dir()}))" > /app/checkout.manifest.json; \
    chown root:root /app /app/main.py /app/checkout.manifest.json; \
    chmod 0555 /app; \
    chmod 0444 /app/main.py /app/checkout.manifest.json

USER appuser
EXPOSE 8000
CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8000"]
