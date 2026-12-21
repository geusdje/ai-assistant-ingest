# ai-assistant-ingest

Loads documents into the vector database that the
[ai-assistant](https://github.com/geusdje/ai-assistant) API searches:
read files → split into chunks → embed with `BAAI/bge-m3` → write to PostgreSQL + pgvector.

This repo owns the `chunks` table (`schema.sql`) and writes the rows; the API only reads them.

## How it works

`python ingest.py <folder or s3://bucket[/prefix]>` (default: `DOCS_URI`) reads every `.md` and
`.txt` file there, subfolders included; from S3 they are first copied to a temporary folder:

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

`docs/` is git-ignored: documents never go into this repo.

## On AWS (`infra/`)

```
documents: S3 bucket ai-assistant-docs-665651551684 (upload in the S3 console; a folder = a domain)
once a day, 03:00 Pacific (EventBridge Scheduler)
  -> ECS Fargate task (2 vCPU, 6 GB) with the image from ECR, model inside
       DOCS_URI     = s3://ai-assistant-docs-665651551684
       DATABASE_URL = read by ECS from SSM /ai-assistant/DATABASE_URL (ai-assistant writes it)
  -> python ingest.py -> RDS -> the task stops; its log: CloudWatch /ecs/ai-assistant-ingest
push to main -> CodePipeline -> CodeBuild (buildspec.yml) -> image "latest" in ECR
```

- **Run it now**: CodeBuild → `ai-assistant-ingest-run` → **Start build**. It starts the task, waits,
  prints the output of `ingest.py`, and fails if the ingestion failed.
- The task runs in ai-assistant's public subnets with the `ai-assistant-ingest` security group (no
  inbound; the database lets it in), found by name in `infra/platform.tf`. After ai-assistant is
  destroyed and applied again, run `terraform apply` here too, then **Run it now** to refill the
  (new, empty) database.
- `terraform destroy` here stops if documents are still in the bucket, so they can't be lost by accident.

```bash
cd infra
terraform init      # first time only
terraform plan
terraform apply
```

Terraform reads its credentials from the git-ignored `.secrets/aws-credentials` (profile `ai-assistant`).
