#!/usr/bin/env bash
# Roll the homelab Securo stack back to a backup made by update.sh.
#
#   ./restore.sh ~/securo-backups/<timestamp>
#
# Replaces the live database (and attachment / knowledge volumes) with the
# backup. Afterwards, point the Portainer stack at images that match the
# backup's schema (the rollback-<timestamp> tags update.sh created, or an
# older ghcr.io/<owner>/securo-*:homelab-<sha>) before starting the app again.
set -euo pipefail

B=${1:?usage: restore.sh <backup dir>}
PROJECT=${PROJECT:-securo}
DB_CONTAINER=${DB_CONTAINER:-securo-db}
[ -f "$B/securo.dump" ] || { echo "no securo.dump in $B" >&2; exit 1; }

read -r -p "This REPLACES the live Securo database with $B. Type 'restore' to continue: " ok
[ "$ok" = restore ] || { echo "aborted"; exit 1; }

C="docker compose -p $PROJECT -f $B/stack.yml"
$C stop backend celery-worker celery-beat mcp-server frontend

docker exec "$DB_CONTAINER" psql -U postgres -d postgres -c "DROP DATABASE IF EXISTS securo WITH (FORCE);"
docker exec "$DB_CONTAINER" psql -U postgres -d postgres -c "CREATE DATABASE securo;"
docker cp "$B/securo.dump" "$DB_CONTAINER:/tmp/securo.dump"
docker exec "$DB_CONTAINER" pg_restore -U postgres -d securo --no-owner /tmp/securo.dump
docker exec "$DB_CONTAINER" rm -f /tmp/securo.dump

for tgz in "$B"/*.tgz; do
  [ -e "$tgz" ] || continue
  v=$(basename "$tgz" .tgz)
  docker run --rm -v "$v:/v" -v "$B:/b:ro" alpine sh -c "rm -rf /v/* /v/..?* /v/.[!.]* 2>/dev/null; tar xzf /b/$v.tgz -C /v"
done

echo "Restored. Now set the stack's images to match this backup and redeploy it in Portainer."
