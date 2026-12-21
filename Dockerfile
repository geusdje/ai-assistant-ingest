FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    HF_HOME=/opt/hf

WORKDIR /srv

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY ingest.py schema.sql ./

# Put the pinned bge-m3 into the image (same model and version as ingest.py loads), so a run
# never downloads it; importing ingest here also fails the build if the code can't even load
RUN python -c "import ingest; ingest.load_model()"
ENV HF_HUB_OFFLINE=1

# Reads the documents from DOCS_URI (s3://...) and writes to DATABASE_URL, both set by ECS
CMD ["python", "ingest.py"]
