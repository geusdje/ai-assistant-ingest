# ai-assistant-ingest

Loads documents into the vector database that the
[ai-assistant](https://github.com/geusdje/ai-assistant) API searches:
read files → split into chunks → embed with `BAAI/bge-m3` → write to PostgreSQL + pgvector.

This repo owns the `chunks` table (`schema.sql`) and writes the rows; the API only reads them.

## How it works

`python ingest.py <folder>` reads every `.md` and `.txt` file in the folder (and its subfolders):

- each file is split into chunks of 800 characters, with 100 characters shared between neighbours
- each chunk is turned into a 1024-dimension vector with bge-m3
- a file's chunks are replaced in one transaction, so a re-run never leaves half a file
- chunks of files that are no longer in the folder are deleted
- `schema.sql` is applied first, so an empty database gets the `vector` extension and the table

The model, its pinned version and the library versions must match the API repo
(`app/config.py` there), otherwise questions and documents get vectors that can't be compared.

## Local development

```bash
python -m venv .venv
.venv/Scripts/pip install -r requirements.txt   # Linux/macOS: .venv/bin/pip

bash start-db.sh                                 # PostgreSQL + pgvector in Docker, port 5432
.venv/Scripts/python ingest.py docs              # put test documents in docs/ (git-ignored)
```

`DATABASE_URL` defaults to the local database (`postgresql://app:app@localhost:5432/ai_assistant`).

## Documents

`docs/` is git-ignored: documents never go into this repo. The plan is to keep them in S3 and run
the ingestion in AWS against the API's database (RDS); that part is not built yet.
