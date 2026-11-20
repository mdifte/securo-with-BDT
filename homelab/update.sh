#!/usr/bin/env bash
# Safe update of the homelab Securo stack (Portainer stack, project "securo").
#
#   1. back up the database, volumes and the Portainer stack file
#   2. pull the new images from GHCR (built by .github/workflows/homelab-images.yml)
#   3. dry-run the database migrations on a throwaway copy of the backup
#   4. recreate the backend (runs migrations), check nothing was lost,
#      then recreate the worker, beat, MCP server and frontend
#
# Any failure before step 4 leaves the running stack untouched.
#
# Usage:  ./update.sh            (on the server)
# Rollback: restore with ./restore.sh <backup dir>, or pin an older
#           ghcr.io/<owner>/securo-*:homelab-<sha> tag in the Portainer stack.
set -euo pipefail

STACK_ID=${STACK_ID:-9}
PROJECT=${PROJECT:-securo}
PORTAINER=${PORTAINER:-portainer}
DB_CONTAINER=${DB_CONTAINER:-securo-db}
BACKUP_ROOT=${BACKUP_ROOT:-$HOME/securo-backups}
KEEP=${KEEP:-10}
HEALTH_URL=${HEALTH_URL:-http://localhost:8187/api/health}

log() { printf '\n==> %s\n' "$*"; }
psql_live() { docker exec "$DB_CONTAINER" psql -U postgres -d securo -Atc "$1"; }
fingerprint() { # row counts + money total; must not change across the update
  "$@" "select (select count(*) from accounts) || ' accounts, ' ||
               (select count(*) from transactions) || ' transactions, total ' ||
               (select coalesce(sum(amount), 0) from transactions);"
}

TS=$(date +%Y%m%d-%H%M%S)
B="$BACKUP_ROOT/$TS"
mkdir -p "$B"

log "Backing up to $B"
docker cp "$PORTAINER:/data/compose/$STACK_ID/docker-compose.yml" "$B/stack.yml"
docker exec "$DB_CONTAINER" pg_dump -U postgres -d securo -Fc > "$B/securo.dump"
docker exec "$DB_CONTAINER" pg_dumpall -U postgres --globals-only > "$B/globals.sql"
for v in $(docker volume ls -q | grep -E "^${PROJECT}_${PROJECT}_(attachments|agent_knowledge)$"); do
  docker run --rm -v "$v:/v:ro" -v "$B:/b" alpine tar czf "/b/$v.tgz" -C /v .
done
BEFORE=$(fingerprint psql_live)
REV_BEFORE=$(psql_live "select version_num from alembic_version;")
echo "live: rev $REV_BEFORE, $BEFORE"

C="docker compose -p $PROJECT -f $B/stack.yml"
BACKEND_IMAGE=$($C config --images | grep -m1 securo-backend)

log "Tagging current images for rollback"
for img in $($C config --images | grep securo-); do
  docker image inspect "$img" >/dev/null 2>&1 && docker tag "$img" "${img%%:*}:rollback-$TS" || true
done

log "Pulling new images"
$C pull backend frontend

log "Dry-running migrations on a copy of the backup"
NET="securo-dryrun-$TS"
docker network create "$NET" >/dev/null
cleanup() { docker rm -f "securo-dryrun-db-$TS" >/dev/null 2>&1 || true; docker network rm "$NET" >/dev/null 2>&1 || true; }
trap cleanup EXIT
docker run -d --name "securo-dryrun-db-$TS" --network "$NET" \
  -e POSTGRES_PASSWORD=dryrun -e POSTGRES_DB=securo pgvector/pgvector:pg16 >/dev/null
until docker exec "securo-dryrun-db-$TS" pg_isready -U postgres -q; do sleep 1; done; sleep 2
docker cp "$B/securo.dump" "securo-dryrun-db-$TS:/tmp/securo.dump"
docker exec "securo-dryrun-db-$TS" pg_restore -U postgres -d securo --no-owner /tmp/securo.dump
docker run --rm --network "$NET" \
  -e DATABASE_URL="postgresql+asyncpg://postgres:dryrun@securo-dryrun-db-$TS:5432/securo" \
  -e SECRET_KEY=dryrun-only-0123456789abcdef0123456789abcdef \
  "$BACKEND_IMAGE" alembic upgrade head
psql_dry() { docker exec "securo-dryrun-db-$TS" psql -U postgres -d securo -Atc "$1"; }
DRY=$(fingerprint psql_dry)
echo "dry run: rev $(psql_dry 'select version_num from alembic_version;'), $DRY"
if [ "$DRY" != "$BEFORE" ]; then
  echo "Dry run changed the data fingerprint; aborting. Live stack untouched." >&2
  exit 1
fi
cleanup; trap - EXIT

log "Recreating backend (runs migrations)"
$C stop celery-worker celery-beat
$C up -d --no-deps --force-recreate backend
for _ in $(seq 1 120); do curl -fs -o /dev/null "$HEALTH_URL" && break; sleep 2; done
curl -fs -o /dev/null "$HEALTH_URL" || { echo "Backend did not become healthy; check: docker logs securo-backend" >&2; exit 1; }
AFTER=$(fingerprint psql_live)
echo "live: rev $(psql_live 'select version_num from alembic_version;'), $AFTER"
if [ "$AFTER" != "$BEFORE" ]; then
  echo "Data fingerprint changed after migration! Backup: $B" >&2
  exit 1
fi

log "Recreating the other services"
$C up -d --no-deps --force-recreate mcp-server celery-worker celery-beat frontend
sleep 5
docker ps --filter "label=com.docker.compose.project=$PROJECT" --format '{{.Names}}\t{{.Image}}\t{{.Status}}'

log "Pruning old backups (keeping $KEEP)"
ls -1dt "$BACKUP_ROOT"/*/ 2>/dev/null | tail -n +$((KEEP + 1)) | xargs -r rm -rf

log "Done. Backup: $B"
