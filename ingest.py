"""Load documents into the chunks table: read files -> split -> embed -> write.

Usage: python ingest.py <folder or s3://bucket[/prefix]>   (default: the DOCS_URI environment variable)
Each file's chunks are replaced on every run; chunks of files that are gone are removed.
"""
import os
import sys
import tempfile
from pathlib import Path

import psycopg
from langchain_text_splitters import RecursiveCharacterTextSplitter
from pgvector.psycopg import register_vector
from sentence_transformers import SentenceTransformer

# Must match the API repo (ai-assistant, app/config.py): questions and documents need the same model
MODEL = "BAAI/bge-m3"
MODEL_REVISION = "5617a9f61b028005a4858fdac845db406aefb181"  # pinned, so a model update can't split the two
DIM = 1024

CHUNK_SIZE = 800     # characters per chunk
CHUNK_OVERLAP = 100  # characters shared by neighbouring chunks, so a sentence cut in two isn't lost
EXTENSIONS = {".md", ".txt"}
DATABASE_URL = os.getenv("DATABASE_URL", "postgresql://app:app@localhost:5432/ai_assistant")
SCHEMA = Path(__file__).with_name("schema.sql")


def load_model() -> SentenceTransformer:
    return SentenceTransformer(MODEL, revision=MODEL_REVISION)


def embed(model: SentenceTransformer, texts: list[str]):
    # Normalized (length 1) like the API side, so cosine similarity scores line up
    vectors = model.encode(texts, normalize_embeddings=True)
    if vectors.shape[1] != DIM:
        raise ValueError(f"{MODEL} gave {vectors.shape[1]} dimensions, the table expects {DIM}")
    return vectors


def download_s3(uri: str) -> Path:
    """Copy every .md/.txt object under s3://bucket/prefix into a temporary folder, keeping their paths."""
    import boto3  # only needed in S3 mode

    bucket, _, prefix = uri.removeprefix("s3://").partition("/")
    root = Path(tempfile.mkdtemp(prefix="docs-"))
    s3 = boto3.client("s3")
    count = 0
    for page in s3.get_paginator("list_objects_v2").paginate(Bucket=bucket, Prefix=prefix):
        for obj in page.get("Contents", []):
            key = obj["Key"]
            if Path(key).suffix.lower() not in EXTENSIONS:
                continue  # other file types and "folder" placeholders
            target = (root / key[len(prefix):].lstrip("/")).resolve()
            if not target.is_relative_to(root.resolve()):
                raise ValueError(f"Unsafe object key: {key}")  # e.g. a key with ../ in it
            target.parent.mkdir(parents=True, exist_ok=True)
            s3.download_file(bucket, key, str(target))
            count += 1
    print(f"Downloaded {count} files from {uri}")
    return root


def main():
    source = sys.argv[1] if len(sys.argv) > 1 else os.getenv("DOCS_URI")
    if not source:
        sys.exit("Usage: python ingest.py <folder or s3://bucket[/prefix]>, or set DOCS_URI")
    root = download_s3(source) if source.startswith("s3://") else Path(source)
    files = sorted(p for p in root.rglob("*") if p.is_file() and p.suffix.lower() in EXTENSIONS)
    if not files:
        # Stop: carrying on would delete every chunk in the table
        sys.exit(f"No {'/'.join(sorted(EXTENSIONS))} files in {root}")

    splitter = RecursiveCharacterTextSplitter(chunk_size=CHUNK_SIZE, chunk_overlap=CHUNK_OVERLAP)
    model = load_model()

    with psycopg.connect(DATABASE_URL, autocommit=True) as conn:
        conn.execute(SCHEMA.read_text(encoding="utf-8"))  # this repo owns the table: create it if missing
        register_vector(conn)

        sources = []
        for path in files:
            source = path.relative_to(root).as_posix()               # e.g. hr/leave.md
            domain = source.split("/")[0] if "/" in source else None  # top folder, e.g. hr
            chunks = splitter.split_text(path.read_text(encoding="utf-8-sig"))
            vectors = embed(model, chunks) if chunks else []

            with conn.transaction():  # replace this file's chunks in one step
                conn.execute("DELETE FROM chunks WHERE source = %s", (source,))
                with conn.cursor() as cur:
                    cur.executemany(
                        "INSERT INTO chunks (source, domain, content, embedding) VALUES (%s, %s, %s, %s)",
                        [(source, domain, text, vector) for text, vector in zip(chunks, vectors)],
                    )
            sources.append(source)
            print(f"{source}: {len(chunks)} chunks")

        removed = conn.execute("DELETE FROM chunks WHERE source <> ALL(%s)", (sources,)).rowcount
        print(f"Done: {len(files)} files, removed {removed} chunks of deleted files")


if __name__ == "__main__":
    main()
