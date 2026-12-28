#!/usr/bin/env bash
# New EMPTY clinic database (no demo data, no working hours).
# Usage: init_clinic.sh DB_NAME "Clinic name" ADMIN_EMAIL     (PG* variables point at the server)
# Optional: ADMIN_PASSWORD, TIMEZONE, CURRENCY, COUNTRY_CODE, N8N_DB_PASSWORD, DASHBOARD_DB_PASSWORD, INIT_IF_MISSING=1
set -euo pipefail
cd "$(dirname "$0")/.."
DB="${1:?database name}"; NAME="${2:?clinic name}"; EMAIL="${3:?admin email}"
export PGOPTIONS='-c client_min_messages=warning'
if psql -Atc "SELECT 1 FROM pg_database WHERE datname='$DB'" postgres | grep -q 1; then
  [ "${INIT_IF_MISSING:-}" = 1 ] && { echo "database $DB already exists: nothing to do"; exit 0; }
  echo "database $DB already exists" >&2; exit 1
fi
ADMIN_PASSWORD="${ADMIN_PASSWORD:-$(openssl rand -base64 18 | tr -dc 'A-Za-z0-9' | head -c 14)}"
createdb "$DB"
for f in db/0*.sql; do psql -q -v ON_ERROR_STOP=1 -d "$DB" -f "$f" >/dev/null; done
psql -q -v ON_ERROR_STOP=1 -d "$DB" -v name="$NAME" -v tz="${TIMEZONE:-Asia/Dubai}" -v cur="${CURRENCY:-AED}" -v cc="${COUNTRY_CODE:-971}" -v email="$EMAIL" -v pw="$ADMIN_PASSWORD" <<'SQL'
CREATE EXTENSION IF NOT EXISTS pgcrypto;
INSERT INTO settings(key, value) VALUES ('clinic', jsonb_build_object('name', :'name', 'timezone', :'tz', 'currency', :'cur', 'country_code', :'cc', 'color', '#0f766e'))
  ON CONFLICT (key) DO UPDATE SET value = settings.value || excluded.value;
INSERT INTO users(email, name, role, password_hash) VALUES (lower(:'email'), 'مدير النظام', 'admin', crypt(:'pw', gen_salt('bf', 10)));
SQL
[ -n "${N8N_DB_PASSWORD:-}" ] && psql -q -d "$DB" -v pw="$N8N_DB_PASSWORD" -c "ALTER ROLE n8n_user PASSWORD :'pw'" 
[ -n "${DASHBOARD_DB_PASSWORD:-}" ] && psql -q -d "$DB" -v pw="$DASHBOARD_DB_PASSWORD" -c "ALTER ROLE dashboard_login PASSWORD :'pw'"
echo "clinic ready: database=$DB admin=$EMAIL password=$ADMIN_PASSWORD   (change it after the first login)"
exit 0
