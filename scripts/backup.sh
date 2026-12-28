#!/usr/bin/env bash
# Backup of one clinic database, verified readable, old copies rotated.  Usage: backup.sh DB_NAME OUT_DIR [KEEP=14]
# Restore on a new server: init_clinic.sh (creates roles and an empty database), then
#   pg_restore --clean --if-exists --no-owner -d DB_NAME file.dump
set -euo pipefail
DB="${1:?database name}"; OUT="${2:?folder}"; KEEP="${3:-14}"
mkdir -p "$OUT"; umask 077
F="$OUT/$DB-$(date +%Y%m%d-%H%M%S-%N).dump"
pg_dump -Fc --no-owner -d "$DB" -f "$F"
pg_restore -l "$F" >/dev/null
ls -1t "$OUT/$DB"-*.dump | tail -n +$((KEEP + 1)) | xargs -r rm --
echo "$F"
