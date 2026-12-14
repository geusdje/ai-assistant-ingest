"""Load documents into the chunks table: read files -> split -> embed -> write.

Usage: python ingest.py <folder>
Each file's chunks are replaced on every run; chunks of files that are gone are removed.
"""
import os
import sys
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


def main():
    if len(sys.argv) != 2:
        sys.exit("Usage: python ingest.py <folder>")
    root = Path(sys.argv[1])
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
