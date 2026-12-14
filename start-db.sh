#!/usr/bin/env bash
# Local PostgreSQL + pgvector for development, with the chunks table from schema.sql.
# ingest.py writes to it; the API repo (ai-assistant) reads from it.
# Both use DATABASE_URL=postgresql://app:<password>@localhost:$PORT/ai_assistant
set -euo pipefail
export MSYS_NO_PATHCONV=1  # Git Bash on Windows: don't rewrite /paths in the docker arguments

PORT="${PORT:-5432}"
PASSWORD="${DB_PASSWORD:-app}"   # fine locally; use a real secret anywhere else
IMAGE="${IMAGE:-pgvector/pgvector:pg17}"

docker rm -f db >/dev/null 2>&1 || true
docker run -d --name db --restart unless-stopped -p "$PORT:5432" \
  -e POSTGRES_USER=app -e POSTGRES_PASSWORD="$PASSWORD" -e POSTGRES_DB=ai_assistant \
  -v pgdata:/var/lib/postgresql/data \
  "$IMAGE"

# Wait for the real server (TCP, not the temporary one used during first-time setup)
until docker exec db pg_isready -h localhost -U app -d ai_assistant >/dev/null 2>&1; do sleep 1; done
docker exec -i db psql -U app -d ai_assistant -v ON_ERROR_STOP=1 < "$(dirname "$0")/schema.sql"
echo "Database ready on port $PORT"
